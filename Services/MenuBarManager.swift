import AppKit
import ApplicationServices
import Darwin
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
        /// Status items sort by their preferred position value, larger values further left.
        /// A spacer only a hair to the left of the toggle takes the slot right next to it, so
        /// every icon that sorts further left gets pushed out first. A large offset (0.1) leaves
        /// a whole band for foreign items to slip into — that slot is exactly the icon that
        /// stayed visible right beside the arrow.
        static let spacerPositionOffset: Double = 0.03
        static let minSpacerPositionOffset: Double = 0.008
        static let maxSpacerPositionOffset: Double = 0.12
        static let trailingSpacerPositionOffset: Double = 0.004
        static let minTrailingSpacerPositionOffset: Double = 0.0005
        static let spacerTuneAttempts = 4
        static let maxGenerationBumpsPerHide = 2
        static let spacerOffsetDefaultsKey = "BarTuckSpacerOffset"
        static let trailingSpacerOffsetDefaultsKey = "BarTuckTrailingSpacerOffset"
        static let generationDefaultsKey = "BarTuckItemGeneration"
        static let spacerGenerationDefaultsKey = "BarTuckSpacerGeneration"
        /// Stable copy of the arrow's slot. The autosave-name generation suffix changes which
        /// key macOS archives the slot under, so the value itself is kept here and replayed.
        static let togglePositionDefaultsKey = "BarTuckArrowPosition"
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
    private(set) var isCapturing = false

    var isFloatingBarVisible: Bool { panelController.isVisible || captureTask != nil }
    var isExpanded: Bool { !isHidden || isFloatingBarVisible }
    var lastFloatingBarDismissAt: Date { panelController.lastDismissAt }

    var onOpenSettings: (() -> Void)?

    private var autoHideTimer: Timer?
    private var startupTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var resyncSpacerTask: Task<Void, Never>?
    private var dynamicRefreshTask: Task<Void, Never>?
    private var appLaunchRefreshTask: Task<Void, Never>?
    private let audioMonitor = AudioPlaybackMonitor()
    private let veilController = MenuBarVeilController()
    private var veilDismissTask: Task<Void, Never>?
    private var emptyStripCacheTask: Task<Void, Never>?
    private var activeVeilCoverRange: ClosedRange<CGFloat>?
    private var activeVeilStrip: MenuBarVeilController.CapturedStrip?
    private var needsDynamicRefresh = false
    private var hasAttemptedNowPlayingRefreshThisPlaySession = false
    private var hasCheckedStopRemoval = false
    private var lastAppliedTogglePosition: Double?
    private var appliedSpacerOffset: Double = Constants.spacerPositionOffset
    private var appliedTrailingSpacerOffset: Double = Constants.trailingSpacerPositionOffset
    private var spacerTuneTask: Task<Void, Never>?
    private var spacerOffsetOverride: Double?
    private var hasResolvedSpacerOffset = false
    private var itemGeneration = UserDefaults.standard.integer(forKey: Constants.generationDefaultsKey)
    private var spacerGeneration = UserDefaults.standard.integer(forKey: Constants.spacerGenerationDefaultsKey)
    private var generationBumpsThisHide = 0
    private var hasCompletedInitialScan = false
    private var isStartupRunning = false
    /// Pids are added only from an actual termination notification. A cached menu-bar snapshot
    /// must not be dropped merely because NSRunningApplication no longer returns a live record
    /// for a helper/XPC process; macOS can keep the status item alive independently.
    private var terminatedPIDs = Set<pid_t>()
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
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
        dynamicRefreshTask?.cancel()
        appLaunchRefreshTask?.cancel()
        veilDismissTask?.cancel()
        emptyStripCacheTask?.cancel()
        veilController.hide()
        audioMonitor.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        distributedObservers.forEach(DistributedNotificationCenter.default().removeObserver)
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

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
            Task { @MainActor in self?.handleEnvironmentChanged(relayout: true) }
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
                      !self.isStartupRunning,
                      !self.isCapturing,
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
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in self?.handleApplicationLaunched(app) }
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
                if self.isHidden && self.hasCachedNowPlayingItem() && !self.audioMonitor.isPlaying {
                    self.dynamicRefreshTask?.cancel()
                    self.dynamicRefreshTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(1200))
                        guard let self,
                              !Task.isCancelled,
                              self.isHidden,
                              !self.audioMonitor.isPlaying,
                              self.hasCachedNowPlayingItem() else { return }
                        await self.runDynamicRefreshIfSafe(retryForNowPlaying: false)
                    }
                }
            }
        })

        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleEnvironmentChanged(relayout: false) }
        })
        distributedObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleEnvironmentChanged(relayout: false) }
        })

        audioMonitor.onPlaybackStateChanged = { [weak self] isPlaying in
            self?.handleAudioPlaybackChanged(isPlaying)
        }
        audioMonitor.start()

        isStartupRunning = true
        startupTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isStartupRunning = false }
            self.trace("startup-begin")
            self.createStatusItems()
            _ = await self.waitForToggleBoundary()
            if PermissionManager.current.accessibility {
                _ = await self.scanAndCaptureItems(preHideCapture: true)
                self.trace("startup-scan-done items=\(self.lastCapturedItems.count)")
                await self.captureFoldedPixels()
                self.trace("folded-capture-done")
            }
            if self.preferences.hideOnLaunch {
                self.hideIcons(refreshBeforeHide: false)
            } else {
                NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
            }
        }
    }

    private func waitForToggleBoundary() async -> CGRect? {
        var boundary: CGRect?
        for _ in 0..<10 {
            if Task.isCancelled { return nil }
            if let current = toggleBoundaryTopLeft() {
                boundary = current
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard var settled = boundary else { return nil }
        try? await Task.sleep(for: .milliseconds(200))
        if let updated = toggleBoundaryTopLeft(), abs(updated.minX - settled.minX) > 2 {
            settled = updated
            try? await Task.sleep(for: .milliseconds(200))
            if let final = toggleBoundaryTopLeft() {
                settled = final
            }
        }
        return settled
    }

    func ensureToggleVisible() {
        guard let toggleItem else { return }
        toggleItem.length = Constants.toggleLength
        toggleItem.button?.imagePosition = .imageOnly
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
            let veiled = beginVeiledHideIfPossible()
            isHidden = true
            applyLayout()
            NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
            if veiled {
                scheduleVeilDismissAfterSpacersSettle()
            } else {
                scheduleEmptyStripCache(delayMs: 900)
            }
            return
        }

        if !isHidden && refreshBeforeHide && PermissionManager.current.accessibility && !isCapturing {
            if hideTask != nil { return }
            hideTask = Task { [weak self] in
                guard let self else { return }
                _ = await self.scanAndCaptureItems(preHideCapture: true)
                self.hideTask = nil
                guard !Task.isCancelled else { return }
                let veiled = self.beginVeiledHideIfPossible()
                self.isHidden = true
                self.applyLayout()
                NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
                if veiled {
                    self.scheduleVeilDismissAfterSpacersSettle()
                } else {
                    self.scheduleEmptyStripCache(delayMs: 900)
                }
            }
            return
        }

        hideTask?.cancel()
        hideTask = nil
        let veiled = beginVeiledHideIfPossible()
        isHidden = true
        applyLayout()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
        if veiled {
            scheduleVeilDismissAfterSpacersSettle()
        } else {
            scheduleEmptyStripCache(delayMs: 900)
        }
    }

    func expandIcons() {
        panelController.close()
        hideTask?.cancel()
        hideTask = nil
        resyncSpacerTask?.cancel()
        resyncSpacerTask = nil
        clearVeilState()

        isHidden = false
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

        let shouldRefreshNow = needsDynamicRefresh
            || (audioMonitor.isPlaying
                && !hasCachedNowPlayingItem()
                && !isNowPlayingVisibleRightOfToggle()
                && !hasAttemptedNowPlayingRefreshThisPlaySession)

        // Cached items are captured before hiding, so they are already the correct set for
        // this open cycle. Do not launch a screen-capture scan on the main actor here unless a
        // dynamic status item (such as Now Playing) still needs to be picked up.
        if !lastCapturedItems.isEmpty && !shouldRefreshNow {
            presentFloatingPanel(permissions: permissions)
            return
        }

        dynamicRefreshTask?.cancel()
        needsDynamicRefresh = false
        if audioMonitor.isPlaying {
            hasAttemptedNowPlayingRefreshThisPlaySession = true
        }
        let shouldUseRefresh = isHidden && shouldRefreshNow

        captureTask = Task { [weak self] in
            guard let self else { return }
            if shouldUseRefresh {
                await self.refreshCapturedItems()
            } else {
                _ = await self.scanAndCaptureItems()
            }
            guard !Task.isCancelled, self.floatingBarGeneration == generation else { return }
            self.captureTask = nil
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
        guard !isCapturing else { return }
        if isHidden {
            // While hidden, spacers push tucked items off-screen and macOS 27 removes their
            // AX nodes; temporarily lift spacers so the refresh scans and captures them live.
            var veiledForRefresh = false
            if PermissionManager.current.screenRecording,
               let screen = toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first,
               let boundary = toggleBoundaryTopLeft() {
                let metrics = menuBarMetrics(for: screen)
                let leftX = stripCaptureMinX(for: screen, metrics: metrics, extraMargin: 6)
                if boundary.minX - leftX >= 8,
                   let strip = await veilController.captureEmptyStrip(
                       on: screen,
                       leftX: leftX,
                       rightX: boundary.minX,
                       menuBarHeight: metrics.menuBarHeight
                   ) {
                    veilController.showFull(
                        coverMinX: leftX,
                        coverMaxX: boundary.minX,
                        using: strip,
                        ignoresMouseEvents: true,
                        onClick: nil
                    )
                    activeVeilStrip = strip
                    activeVeilCoverRange = leftX...boundary.minX
                    veiledForRefresh = true
                }
            }
            removeSpacerItem()
            try? await Task.sleep(for: .milliseconds(380))
            _ = await scanAndCaptureItems(preHideCapture: true)
            if isHidden {
                applyLayout()
                if veiledForRefresh {
                    scheduleVeilDismissAfterSpacersSettle()
                } else {
                    scheduleEmptyStripCache(delayMs: 900)
                }
            } else if veiledForRefresh {
                veilController.hide()
                activeVeilStrip = nil
                activeVeilCoverRange = nil
            }
        } else {
            _ = await scanAndCaptureItems(preHideCapture: true)
        }
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    private func hasCachedNowPlayingItem() -> Bool {
        lastCapturedItems.contains(where: \.isNowPlaying)
    }

    private func isNowPlayingVisibleRightOfToggle() -> Bool {
        guard let boundary = toggleBoundaryTopLeft(),
              let screen = toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return false
        }
        let screenBounds = MenuBarItemService.appKitToTopLeft(screen.frame)
        return itemService.hasVisibleNowPlayingItem(rightOf: boundary.minX, screenBounds: screenBounds)
    }

    private func handleAudioPlaybackChanged(_ isPlaying: Bool) {
        if isPlaying {
            hasAttemptedNowPlayingRefreshThisPlaySession = false
            hasCheckedStopRemoval = false
            dynamicRefreshTask?.cancel()
            guard isHidden,
                  PermissionManager.current.accessibility,
                  !hasCachedNowPlayingItem(),
                  !isNowPlayingVisibleRightOfToggle() else {
                return
            }
            needsDynamicRefresh = true
            dynamicRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1600))
                guard let self,
                      !Task.isCancelled,
                      self.isHidden,
                      self.audioMonitor.isPlaying,
                      !self.hasCachedNowPlayingItem(),
                      !self.isNowPlayingVisibleRightOfToggle() else {
                    return
                }
                await self.runDynamicRefreshIfSafe(retryForNowPlaying: true)
            }
        } else {
            dynamicRefreshTask?.cancel()
            if !hasCachedNowPlayingItem() {
                needsDynamicRefresh = false
                return
            }
            guard isHidden,
                  PermissionManager.current.accessibility,
                  !hasCheckedStopRemoval else {
                return
            }
            dynamicRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(4000))
                guard let self,
                      !Task.isCancelled,
                      self.isHidden,
                      !self.audioMonitor.isPlaying,
                      self.hasCachedNowPlayingItem() else {
                    return
                }
                self.hasCheckedStopRemoval = true
                await self.runDynamicRefreshIfSafe(retryForNowPlaying: false)
            }
        }
    }

    private func handleApplicationLaunched(_ app: NSRunningApplication?) {
        verifySpacerGeometry()
        guard let app,
              app.activationPolicy != .prohibited,
              app.bundleIdentifier != Bundle.main.bundleIdentifier,
              isHidden,
              PermissionManager.current.accessibility else {
            return
        }
        appLaunchRefreshTask?.cancel()
        appLaunchRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self,
                  !Task.isCancelled,
                  self.isHidden,
                  !app.isTerminated,
                  !self.lastCapturedItems.contains(where: { $0.pid == app.processIdentifier }),
                  self.itemService.hasExtrasMenuBar(pid: app.processIdentifier) else {
                return
            }
            if let boundary = self.toggleBoundaryTopLeft(),
               let screen = self.toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first {
                let screenBounds = MenuBarItemService.appKitToTopLeft(screen.frame)
                if self.itemService.isAppVisibleRightOfToggle(
                    pid: app.processIdentifier,
                    toggleMinX: boundary.minX,
                    screenBounds: screenBounds
                ) {
                    return
                }
            }
            self.needsDynamicRefresh = true
            await self.runDynamicRefreshIfSafe(retryForNowPlaying: false)
        }
    }

    private func runDynamicRefreshIfSafe(retryForNowPlaying: Bool) async {
        guard !isCapturing,
              !panelController.isVisible,
              !NSEvent.modifierFlags.contains(.command) else {
            needsDynamicRefresh = true
            return
        }
        needsDynamicRefresh = false
        if retryForNowPlaying {
            hasAttemptedNowPlayingRefreshThisPlaySession = true
        }
        await refreshCapturedItems()

        if retryForNowPlaying,
           !hasCachedNowPlayingItem(),
           audioMonitor.isPlaying,
           !isNowPlayingVisibleRightOfToggle(),
           isHidden {
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled,
                  isHidden,
                  audioMonitor.isPlaying,
                  !hasCachedNowPlayingItem(),
                  !isNowPlayingVisibleRightOfToggle(),
                  !isCapturing,
                  !panelController.isVisible,
                  !NSEvent.modifierFlags.contains(.command) else {
                return
            }
            await refreshCapturedItems()
        }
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

    // MARK: - Veil & Strip Cache Helpers

    private func menuBarMetrics(for screen: NSScreen) -> (screenTopLeft: CGRect, menuBarHeight: CGFloat, displayID: UInt32, isDark: Bool) {
        let screenTopLeft = MenuBarItemService.appKitToTopLeft(screen.frame)
        let rawHeight = screen.frame.maxY - screen.visibleFrame.maxY
        let boundaryHeight = toggleBoundaryTopLeft().map { ($0.maxY - screenTopLeft.minY) + 3 } ?? 0
        let menuBarHeight = rawHeight >= 20 ? rawHeight : max(24, boundaryHeight)
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let isDark = (NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing())
            .bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return (screenTopLeft, menuBarHeight, displayID, isDark)
    }

    private func stripCaptureMinX(
        for screen: NSScreen,
        metrics: (screenTopLeft: CGRect, menuBarHeight: CGFloat, displayID: UInt32, isDark: Bool),
        extraMargin: CGFloat
    ) -> CGFloat {
        let notchRight = notchBand(for: screen)?.upperBound ?? metrics.screenTopLeft.minX
        let menuEnd = (itemService.frontMenuEndX() ?? 0) + extraMargin
        return max(metrics.screenTopLeft.minX, notchRight, menuEnd)
    }

    private func handleEnvironmentChanged(relayout: Bool) {
        veilController.invalidateCache()
        guard isHidden else { return }
        if relayout {
            applyLayout()
        }
        scheduleEmptyStripCache(delayMs: 350)
    }

    private func clearVeilState() {
        veilDismissTask?.cancel()
        veilDismissTask = nil
        activeVeilStrip = nil
        activeVeilCoverRange = nil
        veilController.hide()
    }

    private func beginVeiledHideIfPossible() -> Bool {
        guard PermissionManager.current.screenRecording,
              let screen = toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first,
              let boundary = toggleBoundaryTopLeft() else {
            return false
        }
        let metrics = menuBarMetrics(for: screen)
        let candidateStrip: MenuBarVeilController.CapturedStrip? = {
            if let active = activeVeilStrip,
               active.displayID == metrics.displayID,
               active.isDarkAppearance == metrics.isDark {
                return active
            }
            if let cached = veilController.cachedEmptyStrip,
               cached.displayID == metrics.displayID,
               cached.isDarkAppearance == metrics.isDark {
                return cached
            }
            return nil
        }()
        guard let strip = candidateStrip else { return false }

        let coverMinX = max(strip.topLeftFrame.minX, stripCaptureMinX(for: screen, metrics: metrics, extraMargin: 6))
        let coverMaxX = min(strip.topLeftFrame.maxX, boundary.minX)
        guard coverMaxX - coverMinX >= 8 else { return false }

        veilController.showFull(
            coverMinX: coverMinX,
            coverMaxX: coverMaxX,
            using: strip,
            ignoresMouseEvents: true,
            onClick: nil
        )
        activeVeilStrip = strip
        activeVeilCoverRange = coverMinX...coverMaxX
        return true
    }

    private func scheduleVeilDismissAfterSpacersSettle() {
        veilDismissTask?.cancel()
        veilDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled else { return }

            for _ in 0..<10 {
                guard !Task.isCancelled, self.isHidden else { break }
                if let spacerFrame = self.spacerItem?.button?.window?.frame,
                   let toggleFrame = self.toggleItem?.button?.window?.frame,
                   spacerFrame.width > 1, spacerFrame.minY >= 0,
                   toggleFrame.width > 1, toggleFrame.minX - spacerFrame.maxX <= 10,
                   let screen = self.toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first {
                    let screenTopLeft = MenuBarItemService.appKitToTopLeft(screen.frame)
                    if !self.itemService.hasVisibleStatusItemLeftOf(spacerLeftX: spacerFrame.minX, screenBounds: screenTopLeft) {
                        try? await Task.sleep(for: .milliseconds(80))
                        break
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }

            guard !Task.isCancelled else { return }
            self.veilController.hide()
            self.activeVeilStrip = nil
            self.activeVeilCoverRange = nil
            self.scheduleEmptyStripCache(delayMs: 250)
        }
    }

    private func scheduleEmptyStripCache(delayMs: Int = 550) {
        emptyStripCacheTask?.cancel()
        guard isHidden, PermissionManager.current.screenRecording else { return }
        emptyStripCacheTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self,
                  !Task.isCancelled,
                  self.isHidden,
                  !self.isCapturing,
                  !self.veilController.isActive,
                  !self.panelController.isVisible,
                  PermissionManager.current.screenRecording,
                  let screen = self.toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first,
                  let boundary = self.toggleBoundaryTopLeft() else {
                return
            }
            let metrics = self.menuBarMetrics(for: screen)
            let leftX = self.stripCaptureMinX(for: screen, metrics: metrics, extraMargin: 6)
            let rightX = boundary.minX
            guard rightX - leftX >= 8 else { return }
            _ = await self.veilController.captureEmptyStrip(
                on: screen,
                leftX: leftX,
                rightX: rightX,
                menuBarHeight: metrics.menuBarHeight
            )
        }
    }

    func resetStatusItemPositions() {
        panelController.close()
        stopAutoHideTimer()
        hideTask?.cancel()
        hideTask = nil
        resyncSpacerTask?.cancel()
        resyncSpacerTask = nil
        emptyStripCacheTask?.cancel()
        emptyStripCacheTask = nil
        clearVeilState()
        veilController.invalidateCache()

        removeStatusItems()
        let defaults = UserDefaults.standard
        let allNames = [
            Constants.toggleAutosaveName,
            Constants.spacerAutosaveName,
            Constants.trailingSpacerAutosaveName
        ] + Constants.legacyAutosaveNames
        for name in allNames {
            defaults.removeObject(forKey: preferredPositionKey(for: name))
            defaults.removeObject(forKey: preferredPositionKey(for: saltedName(name)))
            defaults.removeObject(forKey: preferredPositionKey(for: saltedSpacerName(name)))
        }
        // Hand the next install clean, unarchived slots and re-measure from the default offset.
        defaults.removeObject(forKey: Constants.togglePositionDefaultsKey)
        defaults.removeObject(forKey: Constants.spacerOffsetDefaultsKey)
        defaults.removeObject(forKey: Constants.trailingSpacerOffsetDefaultsKey)
        bumpItemGeneration()
        bumpSpacerGeneration()
        appliedSpacerOffset = Constants.spacerPositionOffset
        appliedTrailingSpacerOffset = Constants.trailingSpacerPositionOffset
        hasResolvedSpacerOffset = false

        hasCompletedInitialScan = false
        isHidden = false
        createStatusItems()
        applyLayout()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    private func isProcessTerminated(_ pid: pid_t) -> Bool {
        if terminatedPIDs.contains(pid) { return true }
        guard pid > 0 else { return false }
        return kill(pid, 0) != 0 && errno == ESRCH
    }

    private func pruneTerminatedItems() {
        // Preserve the snapshot unless the process actually terminated (either observed via
        // notification or no longer exists per ESRCH).
        let filtered = lastCapturedItems.filter { item in
            guard !isBarTuckItem(item) else { return false }
            guard item.bundleIdentifier != "com.apple.MenuBarAgent" else { return false }
            return !isProcessTerminated(item.pid)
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

    /// macOS archives each status item's slot against its autosave name: writing a new
    /// preferred position under a name the system already knows is silently ignored, which is
    /// why the spacer kept landing a whole icon away from the toggle. A fresh generation suffix
    /// makes MenuBarAgent read the position we just wrote.
    private func saltedName(_ base: String) -> String {
        "\(base)G\(itemGeneration)"
    }

    /// Bumping the generation hands the next install a clean, unarchived autosave name. Used when
    /// the measured layout proves the current names no longer move the way we ask them to.
    private func bumpItemGeneration() {
        itemGeneration += 1
        UserDefaults.standard.set(itemGeneration, forKey: Constants.generationDefaultsKey)
    }

    private func saltedSpacerName(_ base: String) -> String {
        "\(base)S\(spacerGeneration)"
    }

    private func bumpSpacerGeneration() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: preferredPositionKey(for: saltedSpacerName(Constants.spacerAutosaveName)))
        defaults.removeObject(forKey: preferredPositionKey(for: saltedSpacerName(Constants.trailingSpacerAutosaveName)))
        spacerGeneration += 1
        defaults.set(spacerGeneration, forKey: Constants.spacerGenerationDefaultsKey)
    }

    private func preferredPositionKey(for autosaveName: String) -> String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }

    private func ensureTogglePreferredPosition() -> Double {
        let defaults = UserDefaults.standard
        let toggleName = toggleItem?.autosaveName ?? saltedName(Constants.toggleAutosaveName)
        let key = preferredPositionKey(for: toggleName)
        var value = defaults.double(forKey: Constants.togglePositionDefaultsKey)
        if value <= 0 {
            // First launch after a rename, or an upgrade from a build without the stable key:
            // adopt whatever the archived slot says before falling back to the default.
            value = defaults.object(forKey: key) != nil
                ? defaults.double(forKey: key)
                : Constants.defaultTogglePreferredPosition
            defaults.set(value, forKey: Constants.togglePositionDefaultsKey)
        }
        if defaults.object(forKey: key) == nil || abs(defaults.double(forKey: key) - value) > 0.001 {
            defaults.set(value, forKey: key)
        }
        return value
    }

    /// Called when the user moves the arrow with ⌘-drag, so the new slot survives renames.
    private func rememberTogglePreferredPosition(_ value: Double) {
        UserDefaults.standard.set(value, forKey: Constants.togglePositionDefaultsKey)
    }

    private func cleanupLegacyPositionDefaults() {
        let defaults = UserDefaults.standard
        for name in Constants.legacyAutosaveNames {
            defaults.removeObject(forKey: preferredPositionKey(for: name))
        }
    }

    /// A single status item longer than half the screen is dropped by MenuBarAgent, so hiding a
    /// wide display needs two spacers. Both use the half-screen-safe cap and sit tightly stacked
    /// immediately left of the toggle, leaving no preferred-position band for foreign items to slip
    /// between them and forcing everything left of the toggle to overflow off-screen.
    private func installSpacers(
        at togglePosition: Double,
        offset: Double? = nil,
        trailingOffset: Double? = nil,
        bumpNames: Bool = false,
        attempt: Int = 0
    ) {
        spacerTuneTask?.cancel()
        removeSpacerItem(resetGenerationBudget: attempt == 0 && !bumpNames)
        if bumpNames {
            bumpSpacerGeneration()
        }
        let screen = toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let cap = hiddenSeparatorLength(for: screen)
        let appliedOffset = offset ?? resolveSpacerOffset()
        let appliedTailOffset = trailingOffset ?? appliedTrailingSpacerOffset
        appliedSpacerOffset = appliedOffset
        appliedTrailingSpacerOffset = appliedTailOffset
        let rightEdge = togglePosition + appliedOffset

        UserDefaults.standard.set(
            rightEdge,
            forKey: preferredPositionKey(for: saltedSpacerName(Constants.spacerAutosaveName))
        )
        let leading = NSStatusBar.system.statusItem(withLength: cap)
        leading.autosaveName = saltedSpacerName(Constants.spacerAutosaveName)
        neutralizeSpacer(leading)
        spacerItem = leading

        UserDefaults.standard.set(
            rightEdge + appliedTailOffset,
            forKey: preferredPositionKey(for: saltedSpacerName(Constants.trailingSpacerAutosaveName))
        )
        let tail = NSStatusBar.system.statusItem(withLength: cap)
        tail.autosaveName = saltedSpacerName(Constants.trailingSpacerAutosaveName)
        neutralizeSpacer(tail)
        trailingSpacerItem = tail
        lastAppliedTogglePosition = togglePosition

        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            let menuEnd = itemService.frontMenuEndX() ?? 340
            lastMenuEndX = menuEnd
            MenuBarItemService.debugDump("spacer-plan", [
                "offset=\(appliedOffset) tailOffset=\(appliedTailOffset) spacerGen=\(spacerGeneration) leading=\(cap) tail=\(cap) menuEnd=\(menuEnd)"
            ])
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(420))
                guard self != nil else { return }
                let leadFrame = leading.button?.window?.frame ?? .zero
                let tailFrame = tail.button?.window?.frame ?? .zero
                MenuBarItemService.debugDump("spacer-tail", [
                    "lead=\(Int(leadFrame.minX)),\(Int(leadFrame.minY)) \(Int(leadFrame.width))x\(Int(leadFrame.height))",
                    "tail=\(Int(tailFrame.minX)),\(Int(tailFrame.minY)) \(Int(tailFrame.width))x\(Int(tailFrame.height))"
                ])
            }
        }
        scheduleSpacerVerification(togglePosition: togglePosition, attempt: attempt)
    }

    /// The offset that keeps the spacer flush against the toggle depends on the preferred
    /// positions the other apps happen to use, so the converged value is remembered between
    /// launches instead of re-measured from scratch.
    private func resolveSpacerOffset() -> Double {
        if !hasResolvedSpacerOffset {
            hasResolvedSpacerOffset = true
            if let raw = ProcessInfo.processInfo.environment["BARTUCK_SPACER_OFFSET"],
               let value = Double(raw) {
                spacerOffsetOverride = value
            } else {
                let stored = UserDefaults.standard.double(forKey: Constants.spacerOffsetDefaultsKey)
                if stored > 0 { appliedSpacerOffset = stored }
                let storedTail = UserDefaults.standard.double(forKey: Constants.trailingSpacerOffsetDefaultsKey)
                if storedTail > 0 && storedTail <= 0.05 { appliedTrailingSpacerOffset = storedTail }
            }
        }
        return spacerOffsetOverride ?? appliedSpacerOffset
    }

    /// The number one report is "the icon right beside the arrow still shows" or an icon slips
    /// between the two spacers and stays visible in the top-left. Measure the real geometry and
    /// tighten the offsets with fresh autosave names until neither gap nor left leak remains.
    private func scheduleSpacerVerification(togglePosition: Double, attempt: Int) {
        spacerTuneTask?.cancel()
        spacerTuneTask = Task { @MainActor [weak self] in
            // MenuBarAgent slides every status item into place over a few hundred milliseconds;
            // sampling earlier reads a half-moved spacer and drives the tuning loop into noise.
            try? await Task.sleep(for: .milliseconds(1100))
            guard let self, !Task.isCancelled, self.isHidden else { return }
            self.tuneSpacerPlacement(togglePosition: togglePosition, attempt: attempt)
        }
    }

    private func tuneSpacerPlacement(togglePosition: Double, attempt: Int) {
        guard ProcessInfo.processInfo.environment["BARTUCK_SPACER_TUNE"] != "0",
              attempt < Constants.spacerTuneAttempts,
              let spacerFrame = spacerItem?.button?.window?.frame,
              let toggleFrame = toggleItem?.button?.window?.frame,
              spacerFrame.width > 1, spacerFrame.minY >= 0,
              toggleFrame.width > 1, toggleFrame.minX > 1 else { return }

        let gap = toggleFrame.minX - spacerFrame.maxX
        let flipped = spacerFrame.maxX > toggleFrame.minX + 4
        let screenTopLeft = (toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first)
            .map { MenuBarItemService.appKitToTopLeft($0.frame) }
        let leakedLeft = screenTopLeft.map {
            itemService.hasVisibleStatusItemLeftOf(spacerLeftX: spacerFrame.minX, screenBounds: $0)
        } ?? false
        MenuBarItemService.debugDump("spacer-tune", [
            "attempt=\(attempt) offset=\(appliedSpacerOffset) tailOffset=\(appliedTrailingSpacerOffset) gap=\(Int(gap)) flipped=\(flipped) leakedLeft=\(leakedLeft) spacer=\(Int(spacerFrame.minX))-\(Int(spacerFrame.maxX)) toggle=\(Int(toggleFrame.minX))"
        ])

        guard flipped || gap > 10 || leakedLeft else {
            if spacerOffsetOverride == nil {
                UserDefaults.standard.set(appliedSpacerOffset, forKey: Constants.spacerOffsetDefaultsKey)
                UserDefaults.standard.set(appliedTrailingSpacerOffset, forKey: Constants.trailingSpacerOffsetDefaultsKey)
            }
            return
        }

        if flipped || gap > 10 {
            let next = flipped
                ? min(max(appliedSpacerOffset * 1.8, 0.04), Constants.maxSpacerPositionOffset)
                : max(appliedSpacerOffset - 0.006, Constants.minSpacerPositionOffset)
            let moved = flipped ? next > appliedSpacerOffset : next < appliedSpacerOffset
            if moved {
                installSpacers(
                    at: togglePosition,
                    offset: next,
                    trailingOffset: appliedTrailingSpacerOffset,
                    bumpNames: true,
                    attempt: attempt + 1
                )
                return
            }
        } else if leakedLeft {
            let nextTail = max(appliedTrailingSpacerOffset * 0.4, Constants.minTrailingSpacerPositionOffset)
            if nextTail < appliedTrailingSpacerOffset - 0.0001 {
                installSpacers(
                    at: togglePosition,
                    offset: appliedSpacerOffset,
                    trailingOffset: nextTail,
                    bumpNames: true,
                    attempt: attempt + 1
                )
                return
            }
            let nextLead = max(appliedSpacerOffset * 0.5, Constants.minSpacerPositionOffset)
            if nextLead < appliedSpacerOffset - 0.0005 {
                installSpacers(
                    at: togglePosition,
                    offset: nextLead,
                    trailingOffset: Constants.minTrailingSpacerPositionOffset,
                    bumpNames: true,
                    attempt: attempt + 1
                )
                return
            }
        }

        // Every offset still leaves the spacer misaligned: the archived slot for the
        // current autosave names is stale, so hand the next install fresh names.
        guard generationBumpsThisHide < Constants.maxGenerationBumpsPerHide else { return }
        generationBumpsThisHide += 1
        installSpacers(
            at: togglePosition,
            offset: Constants.spacerPositionOffset,
            trailingOffset: Constants.trailingSpacerPositionOffset,
            bumpNames: true,
            attempt: 0
        )
    }

    /// A newly launched app adds a status item that can land in the slot right beside the arrow
    /// or between the spacers. Re-measure a moment later and re-fit if so.
    private func verifySpacerGeometry() {
        guard isHidden, spacerItem != nil, !isCapturing else { return }
        spacerTuneTask?.cancel()
        spacerTuneTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled, self.isHidden,
                  let spacerFrame = self.spacerItem?.button?.window?.frame,
                  let toggleFrame = self.toggleItem?.button?.window?.frame,
                  spacerFrame.width > 1, spacerFrame.minY >= 0,
                  toggleFrame.width > 1 else { return }
            let gap = toggleFrame.minX - spacerFrame.maxX
            let flipped = spacerFrame.maxX > toggleFrame.minX + 4
            let screenTopLeft = (self.toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first)
                .map { MenuBarItemService.appKitToTopLeft($0.frame) }
            let leakedLeft = screenTopLeft.map {
                self.itemService.hasVisibleStatusItemLeftOf(spacerLeftX: spacerFrame.minX, screenBounds: $0)
            } ?? false
            guard flipped || gap > 10 || leakedLeft else { return }
            MenuBarItemService.debugDump("spacer-recheck", [
                "gap=\(Int(gap)) flipped=\(flipped) leakedLeft=\(leakedLeft) offset=\(self.appliedSpacerOffset) tailOffset=\(self.appliedTrailingSpacerOffset)"
            ])
            self.tuneSpacerPlacement(togglePosition: self.ensureTogglePreferredPosition(), attempt: 0)
        }
    }

    private func neutralizeSpacer(_ item: NSStatusItem) {
        guard let button = item.button else { return }
        button.image = nil
        button.title = ""
        button.isEnabled = false
        button.focusRingType = .none
    }

    /// When the frontmost app's menus change width or spacers go missing, verify that no tucked
    /// icons leaked into view without needlessly rebuilding spacers and flashing the bar.
    private func resyncSpacerForActiveApp() {
        guard isHidden else { return }
        spacerResyncTask?.cancel()
        spacerResyncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(240))
            guard let self, !Task.isCancelled, self.isHidden else { return }
            let menuEnd = self.itemService.frontMenuEndX() ?? 340
            guard self.spacerItem == nil || self.trailingSpacerItem == nil
                    || abs(menuEnd - self.lastMenuEndX) > 10 else { return }
            self.lastMenuEndX = menuEnd
            if self.spacerItem == nil || self.trailingSpacerItem == nil {
                self.installSpacers(at: self.ensureTogglePreferredPosition())
            } else {
                self.verifySpacerGeometry()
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
        toggle.autosaveName = saltedName(Constants.toggleAutosaveName)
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

    private func removeSpacerItem(resetGenerationBudget: Bool = true) {
        spacerTuneTask?.cancel()
        spacerTuneTask = nil
        if resetGenerationBudget {
            generationBumpsThisHide = 0
        }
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
        let defaults = UserDefaults.standard
        let toggleName = toggleItem?.autosaveName ?? saltedName(Constants.toggleAutosaveName)
        let key = preferredPositionKey(for: toggleName)
        guard defaults.object(forKey: key) != nil else { return }
        let current = defaults.double(forKey: key)
        guard abs(current - applied) > 0.05 else { return }
        // The user ⌘-dragged the arrow: keep the new slot for the next launch too.
        if abs(defaults.double(forKey: Constants.togglePositionDefaultsKey) - current) > 0.05 {
            rememberTogglePreferredPosition(current)
        }
        clearVeilState()
        veilController.invalidateCache()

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
        guard let spacerFrame = spacerItem?.button?.window?.frame, spacerFrame.width > 1 else {
            return items
        }
        // Right edge of everything we cover is the spacer itself; whatever sits to the right of
        // it — including the arrow — is on screen by definition.
        var coveredEnd = spacerFrame.maxX
        if let arrowEdge = toggleBoundaryTopLeft()?.minX, arrowEdge > spacerFrame.maxX {
            coveredEnd = arrowEdge
        }
        guard coveredEnd > 24 else { return items }
        let coveredStart = spacerFrame.minX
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
            let screenMenuBarHeight = max(0, targetScreen.frame.maxY - targetScreen.visibleFrame.maxY)
            let menuBarHeight = max(38, screenMenuBarHeight, boundary.maxY - screenTopLeft.minY + 4)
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

        scanned = deduplicateItems(scanned, allowDistinctNonOverlapping: true).filter { !isBarTuckItem($0) }
        scanned = reconcileWithSpacerCoverage(scanned)
        scanned = reuseCapturedImages(from: lastCapturedItems, on: scanned)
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
            !isBarTuckItem(item) && !isProcessTerminated(item.pid)
        }

        if scanned.isEmpty {
            // The spacer can make macOS drop tucked nodes from AX entirely. Keep only the
            // fresh launch/pre-hide snapshot for this hide cycle, never an arbitrary old cache.
            lastCapturedItems = cachedItems
            return cachedItems
        }

        var merged = cachedItems
        merged.append(contentsOf: scanned)
        merged = deduplicateItems(merged)
        lastCapturedItems = merged
        return merged
    }

    private func deduplicateItems(
        _ items: [TuckedMenuBarItem],
        allowDistinctNonOverlapping: Bool = false
    ) -> [TuckedMenuBarItem] {
        var result: [TuckedMenuBarItem] = []
        for item in items {
            guard let index = result.firstIndex(where: {
                isSameLogicalItem($0, item, allowDistinctNonOverlapping: allowDistinctNonOverlapping)
            }) else {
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

    private func isSameLogicalItem(
        _ lhs: TuckedMenuBarItem,
        _ rhs: TuckedMenuBarItem,
        allowDistinctNonOverlapping: Bool
    ) -> Bool {
        if lhs.isNowPlaying && rhs.isNowPlaying {
            return true
        }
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

        if allowDistinctNonOverlapping,
           !lhs.isSystemFolded, !rhs.isSystemFolded,
           lhs.frame.width > 1, rhs.frame.width > 1,
           !framesOverlap(lhs.frame, rhs.frame) {
            return false
        }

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
        DispatchQueue.main.async { [weak self] in
            self?.onOpenSettings?()
        }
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
        } else {
            scheduleEmptyStripCache(delayMs: 550)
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
        let screen = toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let mouseInMenuBar: Bool = {
            let loc = NSEvent.mouseLocation
            if let screen {
                return loc.y >= screen.frame.maxY - 44
            }
            return false
        }()
        let menuBarHeight = screen.map { menuBarMetrics(for: $0).menuBarHeight } ?? 30
        let menuOrPopoverOpen = itemService.hasOpenMenuOrPopover(
            excludingPID: ProcessInfo.processInfo.processIdentifier,
            isolatedItemPID: nil,
            menuBarHeight: menuBarHeight
        )

        if holdingCommand || mouseInMenuBar || panelController.isVisible || menuOrPopoverOpen {
            autoHideTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.attemptAutoHide()
                }
            }
            return
        }

        hideIcons(refreshBeforeHide: true)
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
                toggleItem.button?.imagePosition = .imageOnly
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

        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1", isHidden, spacerItem != nil {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard let self, self.isHidden else { return }
                let spacer = self.spacerItem?.button?.window?.frame ?? .zero
                let toggle = self.toggleItem?.button?.window?.frame ?? .zero
                let tail = self.trailingSpacerItem?.button?.window?.frame ?? .zero
                MenuBarItemService.debugDump("layout-frames", [
                    "toggle=\(Int(toggle.minX))-\(Int(toggle.maxX))",
                    "spacer=\(Int(spacer.minX))-\(Int(spacer.maxX))",
                    "tail=\(Int(tail.minX))-\(Int(tail.maxX))"
                ])
                _ = await self.scanAndCaptureItems(preHideCapture: false)
            }
        }
    }
}
