import AppKit
import ApplicationServices
import Foundation

@MainActor
final class MenuBarManager: NSObject {
    static let shared = MenuBarManager()

    private enum Constants {
        static let toggleLength: CGFloat = 24
        static let toggleAutosaveName = "BarTuckToggle"
        static let spacerAutosaveName = "BarTuckSpacer"
        static let trailingSpacerAutosaveName = "BarTuckSpacerTail"
        static let legacyAutosaveNames = ["BarTuckSeparator", "BarTuckAlwaysHidden"]
        static let defaultTogglePreferredPosition: Double = 420.0
        static let spacerPositionOffset: Double = 0.1
    }

    private let preferences = PreferencesStore.shared
    private let itemService = MenuBarItemService.shared
    private let panelController = TuckBarPanelController()
    /// Bumped whenever the floating bar is opened or dismissed; a scan that finishes after a
    /// dismissal must not bring the panel back.
    private var floatingBarGeneration = 0

    private var toggleItem: NSStatusItem?
    private var spacerItem: NSStatusItem?
    private var trailingSpacerItem: NSStatusItem?
    private var spacerResyncTask: Task<Void, Never>?
    private var lastMenuEndX: CGFloat = 0

    private(set) var isHidden = false
    private(set) var lastCapturedItems: [TuckedMenuBarItem] = []
    private var pendingLaunchItems: [TuckedMenuBarItem] = []
    private(set) var isCapturing = false

    var isFloatingBarVisible: Bool { panelController.isVisible || captureTask != nil }

    var onOpenSettings: (() -> Void)?

    private var autoHideTimer: Timer?
    private var startupTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var resyncSpacerTask: Task<Void, Never>?
    private var lastAppliedTogglePosition: Double?
    private var hasCompletedInitialScan = false
    /// Pids are added only from an actual termination notification. A cached menu-bar snapshot
    /// must not be dropped merely because NSRunningApplication no longer returns a live record
    /// for a helper/XPC process; macOS can keep the status item alive independently.
    private var terminatedPIDs = Set<pid_t>()
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var hasStarted = false

    private override init() {
        super.init()
        wirePanelCallbacks()
    }

    isolated deinit {
        autoHideTimer?.invalidate()
        startupTask?.cancel()
        captureTask?.cancel()
        hideTask?.cancel()
        resyncSpacerTask?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        ensureToggleVisible()
        installSpacers(at: ensureTogglePreferredPosition())

        GlobalHotKeyManager.shared.onTrigger = { [weak self] in
            self?.handleHotKeyTriggered()
        }
        GlobalHotKeyManager.shared.apply(preferences.hotKeyPreset)

        observers.append(NotificationCenter.default.addObserver(
            forName: .preferencesDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handlePreferencesChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .toggleBarTuck,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.togglePrimaryAction() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .openBarTuckSettings,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.openSettings() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isHidden else { return }
                self.applyLayout()
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleDefaultsDidChange() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .permissionsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      PermissionManager.current.accessibility,
                      !self.hasCompletedInitialScan,
                      !self.isHidden else { return }
                await self.refreshCapturedItems()
            }
        })
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resyncSpacerForActiveApp() }
        })
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in
                guard let self else { return }
                self.terminatedPIDs.insert(app.processIdentifier)
                self.pruneTerminatedItems()
            }
        })

        if preferences.hideOnLaunch {
            startupTask = Task { [weak self] in
                guard let self else { return }
                self.trace("snapshot-begin")
                await self.captureLaunchSnapshot()
                self.trace("snapshot-done pending=\(self.pendingLaunchItems.count)")
                self.createStatusItems()
                self.applyLayout()
                try? await Task.sleep(for: .milliseconds(350))
                self.applyLaunchSnapshot()
                self.trace("snapshot-applied items=\(self.lastCapturedItems.count)")
                await self.captureFoldedPixels()
                self.trace("folded-capture-done")
                self.hideIcons(refreshBeforeHide: false)
            }
        } else {
            startupTask = Task { [weak self] in
                guard let self else { return }
                self.trace("snapshot-begin")
                await self.captureLaunchSnapshot()
                self.trace("snapshot-done pending=\(self.pendingLaunchItems.count)")
                self.createStatusItems()
                self.applyLayout()
                try? await Task.sleep(for: .milliseconds(350))
                self.applyLaunchSnapshot()
                self.trace("snapshot-applied items=\(self.lastCapturedItems.count)")
                if PermissionManager.current.accessibility {
                    await self.refreshCapturedItems()
                    self.trace("refreshed items=\(self.lastCapturedItems.count)")
                }
                await self.captureFoldedPixels()
                self.trace("folded-capture-done")
            }
        }
    }

    private func captureLaunchSnapshot() async {
        guard PermissionManager.current.accessibility else {
            pendingLaunchItems = []
            return
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let screenBounds = MenuBarItemService.appKitToTopLeft(screen.frame)
        let scan = itemService.scanTuckedItems(
            boundaryTopLeftX: screenBounds.maxX,
            screenBounds: screenBounds,
            notchBand: notchBand(for: screen),
            scope: .allInBand,
            preHideCapture: true
        )
        pendingLaunchItems = await itemService.attachCapturedImages(
            to: scan.items,
            on: screen,
            menuBarHeight: max(24, screenBounds.height)
        )
    }

    private func applyLaunchSnapshot() {
        guard !pendingLaunchItems.isEmpty else { return }
        let boundary = toggleBoundaryTopLeft()
        let screenBounds = (NSScreen.main ?? NSScreen.screens.first).map {
            MenuBarItemService.appKitToTopLeft($0.frame)
        }
        let cutoff = boundary?.minX ?? (screenBounds.map { $0.maxX - 260 } ?? .greatestFiniteMagnitude)
        // Folded items park right on top of the toggle, so their x can land on either side of
        // the boundary; being folded already means tucked, never cut them by position.
        // Everything left of the toggle is about to be pushed off the bar by the spacers, so it
        // is tucked from the user's point of view even when macOS still painted it a moment ago.
        lastCapturedItems = pendingLaunchItems
            .filter { ($0.isSystemFolded || $0.frame.midX < cutoff) && !isBarTuckItem($0) }
            .map { item in
                var tucked = item
                tucked.isSystemFolded = true
                return tucked
            }
        pendingLaunchItems = []
    }

    func ensureToggleVisible() {
        guard let toggleItem else { return }
        toggleItem.length = Constants.toggleLength
        toggleItem.button?.isEnabled = true
        toggleItem.button?.image = UITheme.Symbol.image(
            isHidden ? "chevron.left" : "chevron.right",
            pointSize: 12,
            weight: .semibold
        )
    }

    func hideIcons(refreshBeforeHide: Bool = true) {
        panelController.close()
        stopAutoHideTimer()
        captureTask?.cancel()

        if !isHidden && preferences.displayMode == .inlineExpand && !lastCapturedItems.isEmpty {
            isHidden = true
            applyLayout()
            NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
            return
        }

        if !isHidden && refreshBeforeHide && PermissionManager.current.accessibility && !isCapturing {
            if hideTask != nil { return }
            hideTask = Task { [weak self] in
                guard let self else { return }
                _ = await self.scanAndCaptureItems(preHideCapture: true)
                self.hideTask = nil
                guard !Task.isCancelled else { return }
                self.isHidden = true
                self.applyLayout()
                NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
            }
            return
        }

        hideTask?.cancel()
        hideTask = nil
        isHidden = true
        applyLayout()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    func expandIcons() {
        panelController.close()
        hideTask?.cancel()
        hideTask = nil
        resyncSpacerTask?.cancel()
        resyncSpacerTask = nil

        isHidden = false
        pendingLaunchItems = []
        applyLayout()
        scheduleAutoHideIfNeeded()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    func togglePrimaryAction() {
        // The click that dismissed the panel by hitting the toggle must not reopen it.
        guard Date().timeIntervalSince(panelController.lastAnchorDismissAt) > 0.3 else { return }
        if preferences.displayMode == .floatingBar {
            // A fresh launch has no cached items, so the first click starts an async scan and
            // the panel is not on screen yet. Treat that pending open as visible too; otherwise
            // a quick second click starts another scan instead of cancelling the first one.
            if panelController.isVisible || captureTask != nil {
                dismissFloatingBar()
                return
            }
            if !isHidden {
                hideIcons()
                return
            }
            openFloatingBar()
        } else {
            if isHidden {
                expandIcons()
            } else {
                hideIcons()
            }
        }
    }

    /// Cancels any in-flight scan for this open cycle and bumps the generation so a late
    /// scan result can never re-present a panel the user already dismissed.
    func dismissFloatingBar() {
        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            MenuBarItemService.debugDump("floating-bar", ["dismiss gen=\(floatingBarGeneration + 1)"])
        }
        floatingBarGeneration += 1
        captureTask?.cancel()
        captureTask = nil
        panelController.close()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    func openFloatingBar() {
        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            MenuBarItemService.debugDump("floating-bar", ["open gen=\(floatingBarGeneration + 1)"])
        }
        ensureToggleVisible()
        floatingBarGeneration += 1
        let generation = floatingBarGeneration
        captureTask?.cancel()
        pruneTerminatedItems()
        captureTask?.cancel()

        let permissions = PermissionManager.current
        if !permissions.accessibility {
            presentFloatingPanel(permissions: permissions)
            return
        }

        // Cached items are captured before hiding, so they are already the correct set for
        // this open cycle. Do not launch a screen-capture scan on the main actor here: while
        // that scan runs, a quick click on the toggle is queued and the panel appears to
        // refuse to close. Only scan when there is no cache at all.
        if !lastCapturedItems.isEmpty {
            presentFloatingPanel(permissions: permissions)
            return
        }

        captureTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.scanAndCaptureItems()
            guard !Task.isCancelled, self.floatingBarGeneration == generation else { return }
            self.presentFloatingPanel(permissions: PermissionManager.current)
        }
    }

    private func presentFloatingPanel(permissions: PermissionState) {
        ensureToggleVisible()
        guard let button = toggleItem?.button,
              let buttonWindow = button.window else {
            return
        }
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let anchorRect = buttonWindow.convertToScreen(buttonRectInWindow)
        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            MenuBarItemService.debugDump("panel-items", lastCapturedItems.map { item in
                "\(item.appName) | \(item.title) | folded=\(item.isSystemFolded) | img=\(item.capturedImage != nil) | \(Int(item.frame.minX))"
            })
        }
        panelController.show(
            relativeTo: anchorRect,
            anchorWindow: buttonWindow,
            on: buttonWindow.screen,
            items: lastCapturedItems.filter { !isBarTuckItem($0) },
            permissions: permissions
        )
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    /// Folded items are drawn nowhere while the bar is collapsed, so their tiles fall back to
    /// the app icon. Open the overflow list once right after launch, grab the real glyphs, and
    /// close it again; failures leave the app-icon fallback untouched.
    private func trace(_ message: String) {
        guard ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" else { return }
        MenuBarItemService.debugDump("startup-trace", [message])
    }

    private func captureFoldedPixels() async {
        func bail(_ reason: String) {
            if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
                MenuBarItemService.debugDump("folded-capture", ["skipped: \(reason)"])
            }
        }
        // The system overflow chevron on macOS 26/27 flips its AX identifier on press but
        // renders no popup and reveals no item frames, so this path yields nothing. Keep it
        // behind an opt-in flag instead of pressing the chevron on every launch.
        guard UserDefaults.standard.bool(forKey: "BarTuckRealCaptureEnabled") else {
            return bail("real capture disabled")
        }
        let permissions = PermissionManager.current
        guard permissions.accessibility else { return bail("no accessibility") }
        guard permissions.screenRecording else { return bail("no screen recording") }
        guard panelController.isVisible == false else { return bail("panel visible") }
        guard lastCapturedItems.contains(where: { $0.isSystemFolded && $0.capturedImage == nil }) else {
            return bail("nothing pending")
        }
        guard let screen = toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return bail("no screen")
        }

        let screenBounds = MenuBarItemService.appKitToTopLeft(screen.frame)
        let boundary = toggleBoundaryTopLeft()
        let menuBarHeight = max(
            24,
            (boundary?.height ?? 0) + max(0, (boundary?.minY ?? 0) - screenBounds.minY)
        )
        let snapshot = lastCapturedItems
        let updated = await itemService.captureFoldedIcons(
            for: snapshot,
            on: screen,
            menuBarHeight: menuBarHeight
        )
        guard !Task.isCancelled, !panelController.isVisible else { return }
        guard updated.contains(where: { $0.isSystemFolded && $0.capturedImage != nil }) else { return }
        lastCapturedItems = updated
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    func refreshCapturedItems() async {
        guard PermissionManager.current.accessibility else {
            lastCapturedItems = []
            NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
            return
        }
        _ = await scanAndCaptureItems()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    func activateTuckedItem(_ item: TuckedMenuBarItem, rightClick: Bool) {
        panelController.close()
        expandIcons()
        if preferences.autoHideEnabled {
            scheduleAutoHideIfNeeded(minimumDelay: 6)
        }

        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self else { return }
            await self.itemService.proxyClick(item: item, rightClick: rightClick)
        }
    }

    func resetStatusItemPositions() {
        panelController.close()
        stopAutoHideTimer()
        hideTask?.cancel()
        hideTask = nil
        resyncSpacerTask?.cancel()
        resyncSpacerTask = nil

        removeStatusItems()
        let defaults = UserDefaults.standard
        let allNames = [Constants.toggleAutosaveName, Constants.spacerAutosaveName] + Constants.legacyAutosaveNames
        for name in allNames {
            defaults.removeObject(forKey: preferredPositionKey(for: name))
        }

        hasCompletedInitialScan = false
        isHidden = false
        createStatusItems()
        applyLayout()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    private func pruneTerminatedItems() {
        // Preserve the snapshot unless we positively observed that exact process terminate.
        // This is what keeps the floating-bar cache alive during long menu-bar sessions.
        let filtered = lastCapturedItems.filter { item in
            guard !isBarTuckItem(item) else { return false }
            guard item.bundleIdentifier != "com.apple.MenuBarAgent" else { return false }
            return !terminatedPIDs.contains(item.pid)
        }
        terminatedPIDs.removeAll()
        guard filtered.count != lastCapturedItems.count else { return }
        lastCapturedItems = filtered
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    // MARK: - Private Setup & Scanning

    /// Left edge of BarTuck's own toggle in top-left coordinates. Nil while the status
    /// item has not been laid out yet (its window is still at the origin with no size).
    private func toggleBoundaryTopLeft() -> CGRect? {
        guard let frame = toggleItem?.button?.window?.frame,
              frame.width > 1,
              frame.minX > 1 else {
            return nil
        }
        return MenuBarItemService.appKitToTopLeft(frame)
    }

    /// The notch band leaves no room for status items; macOS parks folded icons there.
    private func notchBand(for screen: NSScreen) -> ClosedRange<CGFloat>? {
        guard #available(macOS 12.0, *),
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              left.width > 1, right.width > 1 else { return nil }
        let lower = left.maxX
        let upper = right.minX
        guard upper > lower + 1 else { return nil }
        return lower...upper
    }

    private func cacheKey(for item: TuckedMenuBarItem) -> String {
        MenuBarItemService.cacheKey(
            pid: item.pid,
            bundleIdentifier: item.bundleIdentifier,
            title: item.title
        )
    }

    private func isBarTuckItem(_ item: TuckedMenuBarItem) -> Bool {
        item.pid == ProcessInfo.processInfo.processIdentifier
            || item.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    private func preferredPositionKey(for autosaveName: String) -> String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }

    private func ensureTogglePreferredPosition() -> Double {
        let key = preferredPositionKey(for: Constants.toggleAutosaveName)
        let defaults = UserDefaults.standard
        if defaults.object(forKey: key) == nil {
            defaults.set(Constants.defaultTogglePreferredPosition, forKey: key)
            return Constants.defaultTogglePreferredPosition
        }
        return defaults.double(forKey: key)
    }

    private func cleanupLegacyPositionDefaults() {
        let defaults = UserDefaults.standard
        for name in Constants.legacyAutosaveNames {
            defaults.removeObject(forKey: preferredPositionKey(for: name))
        }
    }

    /// A single status item longer than half the screen is dropped by MenuBarAgent, so hiding a
    /// wide display needs two spacers. The first one is capped at half the screen; the second one
    /// fills whatever gap is left between it and the frontmost app's menus, which leaves tucked
    /// icons no slot to be painted in.
    private func installSpacers(at togglePosition: Double) {
        removeSpacerItem()
        let screen = toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let screenWidth = screen?.frame.width ?? 1440
        let cap = max(300, floor(screenWidth / 2) - 40)
        let rightEdge = togglePosition + Constants.spacerPositionOffset

        UserDefaults.standard.set(
            rightEdge,
            forKey: preferredPositionKey(for: Constants.spacerAutosaveName)
        )
        let leading = NSStatusBar.system.statusItem(withLength: cap)
        leading.autosaveName = Constants.spacerAutosaveName
        neutralizeSpacer(leading)
        spacerItem = leading
        lastAppliedTogglePosition = togglePosition

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard let self, self.spacerItem === leading else { return }
            let spacerStart = leading.button?.window?.frame.minX ?? 0
            guard spacerStart > 0 else { return }
            let menuEnd = self.itemService.frontMenuEndX() ?? 340
            let usable = spacerStart - 100
            guard usable > 24 else { return }
            UserDefaults.standard.set(
                rightEdge + 1,
                forKey: self.preferredPositionKey(for: Constants.trailingSpacerAutosaveName)
            )
            let tail = NSStatusBar.system.statusItem(withLength: usable)
            tail.autosaveName = Constants.trailingSpacerAutosaveName
            self.neutralizeSpacer(tail)
            self.trailingSpacerItem = tail
            self.lastMenuEndX = menuEnd
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self else { return }
                let frame = tail.button?.window?.frame ?? .zero
                MenuBarItemService.debugDump("spacer-tail", [
                    "length=\(tail.length) window=\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
                ])
            }
            if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
                MenuBarItemService.debugDump("spacer-plan", [
                    "leading=\(cap) tail=\(usable) spacerStart=\(spacerStart) menuEnd=\(menuEnd)"
                ])
            }
        }
    }

    private func neutralizeSpacer(_ item: NSStatusItem) {
        guard let button = item.button else { return }
        button.image = nil
        button.title = ""
        button.isEnabled = false
        button.focusRingType = .none
    }

    /// The frontmost app's menus change width, which changes how much room the spacers must
    /// cover for tucked icons to stay invisible. Re-fit the tail spacer instead of rebuilding
    /// both, so the bar does not flash.
    private func resyncSpacerForActiveApp() {
        guard isHidden else { return }
        spacerResyncTask?.cancel()
        spacerResyncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(240))
            guard let self, !Task.isCancelled, self.isHidden else { return }
            let menuEnd = self.itemService.frontMenuEndX() ?? 340
            guard abs(menuEnd - self.lastMenuEndX) > 10 else { return }
            guard let spacerStart = self.spacerItem?.button?.window?.frame.minX, spacerStart > 0 else {
                self.installSpacers(at: self.ensureTogglePreferredPosition())
                return
            }
            let usable = spacerStart - 100
            self.lastMenuEndX = menuEnd
            if let tail = self.trailingSpacerItem {
                if usable > 24 {
                    tail.length = usable
                    UserDefaults.standard.set(
                        self.ensureTogglePreferredPosition() + 1,
                        forKey: self.preferredPositionKey(for: Constants.trailingSpacerAutosaveName)
                    )
                } else {
                    NSStatusBar.system.removeStatusItem(tail)
                    self.trailingSpacerItem = nil
                }
            } else if usable > 24 {
                self.installSpacers(at: self.ensureTogglePreferredPosition())
            }
        }
    }

    private func hiddenSeparatorLength(for screen: NSScreen? = nil) -> CGFloat {
        let targetScreen = screen
            ?? toggleItem?.button?.window?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let screenWidth = targetScreen?.frame.width ?? 1440
        // macOS 27 MenuBarAgent skips any single status item whose window width (length + 16)
        // exceeds screenWidth / 2. Keeping length <= floor(screenWidth / 2) - 40 ensures the
        // spacer is honored and pushes every icon to its left completely out of the menu bar.
        return max(300, floor(screenWidth / 2) - 40)
    }

    private func wirePanelCallbacks() {
        panelController.onActivateItem = { [weak self] item, rightClick in
            self?.activateTuckedItem(item, rightClick: rightClick)
        }
        panelController.onOpenSettings = { [weak self] in
            self?.openSettings()
        }
        panelController.onDismiss = { [weak self] in
            guard let self else { return }
            self.floatingBarGeneration += 1
            self.captureTask?.cancel()
            self.captureTask = nil
            NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
        }
        panelController.onRequestAccessibility = {
            PermissionManager.requestAccessibility()
        }
    }

    private func createStatusItems() {
        cleanupLegacyPositionDefaults()
        _ = ensureTogglePreferredPosition()

        let toggle = NSStatusBar.system.statusItem(withLength: Constants.toggleLength)
        toggle.autosaveName = Constants.toggleAutosaveName
        if let button = toggle.button {
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = "BarTuck（按住 ⌘ 将图标拖至箭头左侧即可收纳）"
            button.target = self
            button.action = #selector(handleToggleClick)
            // Act on mouse-down: waiting for mouse-up made closing the floating bar feel half a
            // beat late, because AppKit runs the status item's tracking loop first.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.focusRingType = .none
        }
        self.toggleItem = toggle
        applyLayout()
    }

    private func removeStatusItems() {
        removeSpacerItem()
        if let toggleItem {
            NSStatusBar.system.removeStatusItem(toggleItem)
            self.toggleItem = nil
        }
    }

    private func removeSpacerItem() {
        for item in [spacerItem, trailingSpacerItem].compactMap({ $0 }) {
            NSStatusBar.system.removeStatusItem(item)
        }
        spacerItem = nil
        trailingSpacerItem = nil
        lastAppliedTogglePosition = nil
    }

    private func installSpacerItem(at togglePosition: Double, length: CGFloat) {
        removeSpacerItem()
        UserDefaults.standard.set(
            togglePosition + Constants.spacerPositionOffset,
            forKey: preferredPositionKey(for: Constants.spacerAutosaveName)
        )
        let spacer = NSStatusBar.system.statusItem(withLength: length)
        spacer.autosaveName = Constants.spacerAutosaveName
        if let button = spacer.button {
            button.image = nil
            button.title = ""
            button.isEnabled = false
            button.focusRingType = .none
        }
        self.spacerItem = spacer
        self.lastAppliedTogglePosition = togglePosition
    }

    private func handleDefaultsDidChange() {
        guard isHidden, !isCapturing, let applied = lastAppliedTogglePosition else { return }
        let current = ensureTogglePreferredPosition()
        guard abs(current - applied) > 0.05 else { return }

        resyncSpacerTask?.cancel()
        resyncSpacerTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            for _ in 0..<20 {
                if Task.isCancelled { return }
                if !NSEvent.modifierFlags.contains(.command) { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard !Task.isCancelled, let self, self.isHidden, !self.isCapturing else { return }
            self.applyLayout()
        }
    }


    /// Coverage by our spacer is the only ground truth for "is this icon really hidden": a
    /// parked item keeps its pre-hide AX frame, so frame-based guessing both listed visible
    /// items (FlClash/Doubao) as tucked and left items out. Anything whose slot sits left of
    /// the spacer's right edge is covered, everything to the right of it is on screen.
    private func reconcileWithSpacerCoverage(_ items: [TuckedMenuBarItem]) -> [TuckedMenuBarItem] {
        let spacerFrame = spacerItem?.button?.window?.frame
        let toggleFrame = toggleItem?.button?.window?.frame
        // Right edge of everything we cover: the spacer, and never past the toggle itself —
        // whatever sits to the right of the arrow is on screen by definition.
        var coveredEnd = spacerFrame?.maxX ?? 0
        if let toggleX = toggleFrame?.minX, toggleX > 1 {
            coveredEnd = coveredEnd > 1 ? min(coveredEnd, toggleX) : toggleX
        }
        guard coveredEnd > 24 else { return items }
        let coveredStart = spacerFrame?.minX ?? 0
        return items.map { item in
            var copy = item
            if copy.frame.midX >= coveredStart - 1 {
                copy.isSystemFolded = copy.frame.midX < coveredEnd
            }
            return copy
        }
    }

    private func scanAndCaptureItems(preHideCapture: Bool = false) async -> [TuckedMenuBarItem] {
        guard !isCapturing else { return lastCapturedItems }
        isCapturing = true
        defer { isCapturing = false }

        // Scan in the current layout. Do not temporarily remove the spacer while
        // hidden: that made the menu bar flash open when showing the floating panel.
        // Before hiding, capture the real pixels of icons that the spacer will push
        // off-screen; after hiding, macOS may remove those AX nodes completely.

        let targetScreen = toggleItem?.button?.window?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        var scanned: [TuckedMenuBarItem] = []

        if let targetScreen {
            let screenTopLeft = MenuBarItemService.appKitToTopLeft(targetScreen.frame)
            var boundaryTopLeft = toggleBoundaryTopLeft()
            // Right after launch the toggle has no laid-out window yet, so the boundary
            // reads 0 and every folded icon looks "visible". Give the bar a few frames.
            var attempts = 0
            while boundaryTopLeft == nil, attempts < 3 {
                try? await Task.sleep(for: .milliseconds(250))
                boundaryTopLeft = toggleBoundaryTopLeft()
                attempts += 1
            }
            let boundary = boundaryTopLeft ?? .zero
            let menuBarHeight = max(24, boundary.height + max(0, boundary.minY - screenTopLeft.minY))
            let notchBand = notchBand(for: targetScreen)

            let scan = itemService.scanTuckedItems(
                boundaryTopLeftX: boundary.minX,
                screenBounds: screenTopLeft,
                notchBand: notchBand,
                scope: preHideCapture ? .allInBand : .hiddenOnly,
                preHideCapture: preHideCapture
            )
            scanned = scan.items.filter { item in
                guard preHideCapture else { return true }
                let cutoff = boundary.minX > 1 ? boundary.minX : (notchBand?.upperBound ?? screenTopLeft.maxX)
                return item.isSystemFolded || item.frame.midX < cutoff
            }
            scanned = await itemService.attachCapturedImages(
                to: scanned,
                on: targetScreen,
                menuBarHeight: menuBarHeight
            )
        }

        if PermissionManager.current.accessibility && !scanned.isEmpty {
            hasCompletedInitialScan = true
        }

        scanned = deduplicateItems(scanned).filter { !isBarTuckItem($0) }
        scanned = reconcileWithSpacerCoverage(scanned)
        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            MenuBarItemService.debugDump("final-items preHide=\(preHideCapture)", scanned.map { item in
                "pid=\(item.pid) bundle=\(item.bundleIdentifier ?? "-") app=\(item.appName) title=\(item.title) folded=\(item.isSystemFolded) img=\(item.capturedImage != nil) frame=\(Int(item.frame.minX)),\(Int(item.frame.minY)) \(Int(item.frame.width))x\(Int(item.frame.height))"
            })
        }

        if preHideCapture {
            // This is a fresh snapshot taken immediately before the spacer is installed, so it
            // may replace the previous hide cycle's cache — but an empty result means macOS
            // dropped the tucked nodes from AX, not that the bar is empty; wiping here would
            // make the next panel open show no icons at all.
            if !scanned.isEmpty || lastCapturedItems.isEmpty {
                lastCapturedItems = scanned
                return scanned
            }
            return lastCapturedItems
        }

        let cachedItems = lastCapturedItems.filter { item in
            !isBarTuckItem(item) && !terminatedPIDs.contains(item.pid)
        }

        if scanned.isEmpty {
            // The spacer can make macOS drop tucked nodes from AX entirely. Keep only the
            // fresh launch/pre-hide snapshot for this hide cycle, never an arbitrary old cache.
            lastCapturedItems = cachedItems
            return cachedItems
        }

        scanned = reuseCapturedImages(from: lastCapturedItems, on: scanned)
        var merged = cachedItems
        merged.append(contentsOf: scanned)
        merged = deduplicateItems(merged)
        lastCapturedItems = merged
        return merged
    }

    private func deduplicateItems(_ items: [TuckedMenuBarItem]) -> [TuckedMenuBarItem] {
        var result: [TuckedMenuBarItem] = []
        for item in items {
            guard let index = result.firstIndex(where: { isSameLogicalItem($0, item) }) else {
                result.append(item)
                continue
            }
            let existing = result[index]
            // Prefer the copy with real captured pixels, then the non-folded/live AX copy.
            if item.capturedImage != nil && existing.capturedImage == nil {
                result[index] = item
            } else if existing.isSystemFolded && !item.isSystemFolded {
                result[index] = item
            }
        }
        return result
    }

    private func isSameLogicalItem(_ lhs: TuckedMenuBarItem, _ rhs: TuckedMenuBarItem) -> Bool {
        if let left = lhs.axElement, let right = rhs.axElement, CFEqual(left, right) {
            return true
        }

        let sameOwner = lhs.pid == rhs.pid
            && lhs.bundleIdentifier == rhs.bundleIdentifier
        let sameTitle = lhs.title == rhs.title
        guard sameOwner, sameTitle else { return false }

        // Ownerless host nodes often share generic descriptions such as "favorite" or
        // "菜单栏图标"; those are not identities and must not collapse distinct icons.
        guard let lhsBundle = lhs.bundleIdentifier, let rhsBundle = rhs.bundleIdentifier else {
            let genericTitles = ["菜单栏图标", "favorite", "star", "status item"]
            guard !genericTitles.contains(lhs.title.lowercased()) else { return false }
            return framesOverlap(lhs.frame, rhs.frame)
        }
        guard lhsBundle == rhsBundle else { return false }

        // The same app item can be reported once through its own AXExtrasMenuBar and once
        // through MenuBarAgent, with different parked frames after folding.
        return true
    }

    private func framesOverlap(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        guard lhs.width > 1, lhs.height > 1, rhs.width > 1, rhs.height > 1 else { return false }
        return abs(lhs.midX - rhs.midX) < 4
            && abs(lhs.midY - rhs.midY) < 4
            && abs(lhs.width - rhs.width) < 5
            && abs(lhs.height - rhs.height) < 5
    }

    private func reuseCapturedImages(from previous: [TuckedMenuBarItem], on items: [TuckedMenuBarItem]) -> [TuckedMenuBarItem] {
        guard !previous.isEmpty else { return items }

        func key(_ item: TuckedMenuBarItem) -> String {
            "\(item.pid)|\(item.bundleIdentifier ?? "")|\(item.title)"
        }

        func framesClose(_ a: CGRect, _ b: CGRect) -> Bool {
            guard a.width > 1, a.height > 1, b.width > 1, b.height > 1 else { return false }
            return abs(a.midX - b.midX) < 8 && abs(a.width - b.width) < 12
        }

        var unused = previous
        return items.map { item in
            // Never reuse a screenshot captured from a folded item's parking frame: that
            // pixels are the overflow chevron/notch, not the original icon.
            if item.isSystemFolded { return item }
            guard item.capturedImage == nil else { return item }
            if let idx = unused.firstIndex(where: { key($0) == key(item) && $0.capturedImage != nil }) {
                var updated = item
                updated.capturedImage = unused.remove(at: idx).capturedImage
                return updated
            }
            // Fallback when title/id changed across scan sources but the painted rect is the same.
            if let idx = unused.firstIndex(where: {
                $0.capturedImage != nil
                    && ($0.pid == item.pid || $0.bundleIdentifier == item.bundleIdentifier)
                    && framesClose($0.frame, item.frame)
            }) {
                var updated = item
                updated.capturedImage = unused.remove(at: idx).capturedImage
                return updated
            }
            return item
        }
    }

    // MARK: - Actions & Events

    @objc
    private func handleToggleClick() {
        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            MenuBarItemService.debugDump("toggle-click", ["panelVisible=\(panelController.isVisible) hidden=\(isHidden)"])
        }
        guard let button = toggleItem?.button else { return }

        if let event = NSApp.currentEvent,
           event.type == .rightMouseDown || event.type == .rightMouseUp
            || event.modifierFlags.contains(.control) {
            showContextMenu(from: button)
            return
        }
        togglePrimaryAction()
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        panelController.close()
        let menu = NSMenu()

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 BarTuck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        menu.addItem(quitItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc
    private func openSettings() {
        panelController.close()
        ensureToggleVisible()
        onOpenSettings?()
    }

    private func handleHotKeyTriggered() {
        if preferences.hideToggleWhenTucked && isHidden {
            expandIcons()
        } else {
            togglePrimaryAction()
        }
    }

    private func handlePreferencesChanged() {
        GlobalHotKeyManager.shared.apply(preferences.hotKeyPreset)
        applyLayout()

        if !isHidden {
            scheduleAutoHideIfNeeded()
        }
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    private func scheduleAutoHideIfNeeded(minimumDelay: Int? = nil) {
        stopAutoHideTimer()
        guard !isHidden, preferences.autoHideEnabled else { return }
        let seconds = TimeInterval(max(preferences.autoHideDelay, minimumDelay ?? 0))
        autoHideTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.attemptAutoHide()
            }
        }
    }

    private func stopAutoHideTimer() {
        autoHideTimer?.invalidate()
        autoHideTimer = nil
    }

    private func attemptAutoHide() {
        guard !isHidden, preferences.autoHideEnabled else { return }

        let holdingCommand = NSEvent.modifierFlags.contains(.command)
        let mouseInMenuBar: Bool = {
            let loc = NSEvent.mouseLocation
            if let screen = toggleItem?.button?.window?.screen ?? NSScreen.main {
                return loc.y >= screen.frame.maxY - 44
            }
            return false
        }()

        if holdingCommand || mouseInMenuBar || panelController.isVisible {
            autoHideTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.attemptAutoHide()
                }
            }
            return
        }

        hideIcons()
    }

    // MARK: - Layout

    private func applyLayout() {
        let hideToggle = isHidden && preferences.hideToggleWhenTucked && preferences.hotKeyPreset != .disabled
        if let toggleItem {
            if hideToggle {
                toggleItem.length = 0
                toggleItem.button?.image = nil
                toggleItem.button?.isEnabled = false
            } else {
                toggleItem.length = Constants.toggleLength
                toggleItem.button?.isEnabled = true
                toggleItem.button?.image = UITheme.Symbol.image(
                    isHidden ? "chevron.left" : "chevron.right",
                    pointSize: 12,
                    weight: .semibold
                )
            }
        }

        if isHidden {
            let togglePos = ensureTogglePreferredPosition()
            let moved = abs(togglePos - (lastAppliedTogglePosition ?? -Double.greatestFiniteMagnitude)) > 0.05
            if spacerItem == nil || moved {
                installSpacers(at: togglePos)
            }
        } else {
            removeSpacerItem()
        }
    }
}
