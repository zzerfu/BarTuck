import AppKit
import Foundation

@MainActor
final class MenuBarManager: NSObject {
    static let shared = MenuBarManager()

    private enum Constants {
        static let toggleLength: CGFloat = 24
        static let maximumStatusItemLength: CGFloat = 10_000
        static let toggleAutosaveName = "BarTuckToggle"
        static let spacerAutosaveName = "BarTuckSpacer"
        static let legacyAutosaveNames = ["BarTuckSeparator", "BarTuckAlwaysHidden", "BarTuckSpacerTail"]
        static let defaultTogglePreferredPosition: Double = 420.0
        static let spacerPositionOffset: Double = 0.03
        static let togglePositionDefaultsKey = "BarTuckArrowPosition"
        static let generationDefaultsKey = "BarTuckItemGeneration"
    }

    private let preferences = PreferencesStore.shared
    private let itemService = MenuBarItemService.shared
    private let panelController = TuckBarPanelController()
    private let nativeVisibility = NativeMenuBarVisibility.shared

    private var toggleItem: NSStatusItem?
    private var legacySpacerItem: NSStatusItem?

    private(set) var isHidden = false
    private(set) var isRefreshing = false
    private(set) var menuBarApps: [MenuBarAppEntry] = []

    var hiddenRunningApps: [MenuBarAppEntry] {
        menuBarApps.filter { $0.isHidden && $0.isRunning }
    }

    var hiddenAppCount: Int {
        menuBarApps.filter(\.isHidden).count
    }

    var isFloatingBarVisible: Bool { panelController.isVisible }
    var isExpanded: Bool { !isHidden || isFloatingBarVisible }
    var lastFloatingBarDismissAt: Date { panelController.lastDismissAt }

    var onOpenOverview: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private var usesNativeMenuBarVisibility: Bool {
        if #available(macOS 27.0, *) {
            return nativeVisibility.isAvailable
        }
        return false
    }

    private var ownBundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "com.bartuck.app"
    }

    private var autoHideTimer: Timer?
    private var startupTask: Task<Void, Never>?
    private var activeRefreshTask: Task<Void, Never>?
    private var nativeHideTask: Task<Void, Never>?
    private var lazyIconCaptureTask: Task<Void, Never>?
    private var pendingAppProbes: [pid_t: Task<Void, Never>] = [:]
    private var lastAppliedAllowedBundles: [String]?
    private var pendingAllowedBundles: [String]?
    private var outsideApplicationsMap: [String: Bool] = [:]
    private var knownRunningPIDs = Set<pid_t>()
    private var itemGeneration = UserDefaults.standard.integer(forKey: Constants.generationDefaultsKey)

    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var hasStarted = false

    private var lastToggleClickEventNumber: Int?
    private var lastToggleClickTimestamp: TimeInterval?

    private override init() {
        super.init()
        wirePanelCallbacks()
    }

    isolated deinit {
        autoHideTimer?.invalidate()
        startupTask?.cancel()
        activeRefreshTask?.cancel()
        nativeHideTask?.cancel()
        lazyIconCaptureTask?.cancel()
        pendingAppProbes.values.forEach { $0.cancel() }
        runningAppsObservation?.invalidate()
        nativeVisibility.show()
        observers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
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
            forName: .hiddenAppsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let isSelfOrigin = (notification.object as? NSObject) === self
            Task { @MainActor in
                guard !isSelfOrigin else { return }
                self?.handleHiddenAppsChangedExternally()
            }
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
            Task { @MainActor in self?.handleScreenParametersChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .permissionsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.startupTask == nil,
                      PermissionManager.current.accessibility else { return }
                let shouldCapture = PermissionManager.current.screenRecording
                    && !self.isHidden
                    && self.menuBarApps.contains { $0.isRunning && $0.capturedIcon == nil }
                await self.refreshMenuBarApps(captureRealIcons: shouldCapture, allowTemporaryReveal: false)
            }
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
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in self?.handleApplicationTerminated(app) }
        })

        // Observe agent (accessory/background) app launches and quits that NSWorkspace
        // notifications omit, matching Hidden Bar's AgentLaunchNotifications pattern.
        knownRunningPIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncRunningApplicationsDiff()
            }
        }

        createStatusItems()
        rebuildMenuBarAppsFromStore()

        startupTask = Task { [weak self] in
            guard let self else { return }
            defer { self.startupTask = nil }
            let missingCachedIcons = PermissionManager.current.screenRecording
                && self.hiddenRunningApps.contains { $0.capturedIcon == nil }

            if self.preferences.hasInitializedHiddenBundles && !missingCachedIcons {
                // Switch choices and real icon cache are ready: hide immediately with zero scan delay.
                if self.preferences.hideOnLaunch {
                    self.hideIcons()
                } else {
                    NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
                }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await self.refreshMenuBarApps(captureRealIcons: false, allowTemporaryReveal: false)
            } else {
                // First run or empty icon cache: wait for MenuBarAgent layout to settle completely
                // while expanded, capture all visible real status icons in one shot, then hide.
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                await self.refreshMenuBarApps(
                    captureRealIcons: PermissionManager.current.screenRecording,
                    allowTemporaryReveal: false
                )
                guard !Task.isCancelled else { return }
                if self.preferences.hideOnLaunch {
                    self.hideIcons()
                } else {
                    NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
                }
            }
        }
    }

    // MARK: - Primary Hide / Expand (Zero-Lag)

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

    /// Instant collapse: never runs an AX crawl or ScreenCaptureKit screenshot.
    func hideIcons() {
        guard !isHidden else { return }
        lazyIconCaptureTask?.cancel()
        lazyIconCaptureTask = nil
        panelController.close()
        stopAutoHideTimer()
        isHidden = true
        applyLayout()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    /// Instant expand: releases native visibility restriction or removes legacy spacer.
    func expandIcons() {
        panelController.close()
        nativeHideTask?.cancel()
        nativeHideTask = nil
        pendingAllowedBundles = nil
        isHidden = false
        applyLayout()
        scheduleAutoHideIfNeeded()
        scheduleLazyMissingIconCaptureIfNeeded()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    func togglePrimaryAction() {
        guard Date().timeIntervalSince(panelController.lastAnchorDismissAt) > 0.3 else { return }
        if preferences.displayMode == .floatingBar {
            if panelController.isVisible {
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

    func dismissFloatingBar() {
        panelController.close()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    func openFloatingBar() {
        ensureToggleVisible()
        presentFloatingPanel()
    }

    // MARK: - Switch-Based Icon Control

    func setAppHidden(_ hidden: Bool, bundleIdentifier: String) {
        guard preferences.setBundleHidden(hidden, for: bundleIdentifier, notify: false) else { return }
        if let index = menuBarApps.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) {
            menuBarApps[index].isHidden = hidden
        }
        if isHidden && usesNativeMenuBarVisibility {
            applyNativeVisibility()
        }
        if panelController.isVisible {
            presentFloatingPanel()
        }
        NotificationCenter.default.post(name: .hiddenAppsDidChange, object: self)
    }

    func removeKnownApp(bundleIdentifier: String) {
        preferences.removeKnownMenuBarApp(bundleIdentifier)
        CapturedStatusIconCache.shared.remove(for: bundleIdentifier)
        menuBarApps.removeAll { $0.bundleIdentifier == bundleIdentifier }
        if isHidden && usesNativeMenuBarVisibility {
            applyNativeVisibility()
        }
        if panelController.isVisible {
            presentFloatingPanel()
        }
        NotificationCenter.default.post(name: .menuBarAppsDidChange, object: nil)
    }

    func resetAllHiddenApps() {
        preferences.resetAllHiddenBundles()
        for index in menuBarApps.indices {
            menuBarApps[index].isHidden = false
        }
        if isHidden && usesNativeMenuBarVisibility {
            applyNativeVisibility()
        }
        if panelController.isVisible {
            presentFloatingPanel()
        }
        NotificationCenter.default.post(name: .menuBarAppsDidChange, object: nil)
    }

    /// Fast concurrent off-main-thread inventory refresh.
    /// Coalesces overlapping calls so callers (like startup) wait for completion before hiding.
    func refreshMenuBarApps(
        captureRealIcons: Bool = false,
        allowTemporaryReveal: Bool = false
    ) async {
        if let existing = activeRefreshTask {
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefreshMenuBarApps(
                captureRealIcons: captureRealIcons,
                allowTemporaryReveal: allowTemporaryReveal
            )
        }
        activeRefreshTask = task
        await task.value
        if activeRefreshTask == task {
            activeRefreshTask = nil
        }
    }

    private func performRefreshMenuBarApps(
        captureRealIcons: Bool,
        allowTemporaryReveal: Bool
    ) async {
        guard PermissionManager.current.accessibility else {
            rebuildMenuBarAppsFromStore()
            NotificationCenter.default.post(name: .menuBarAppsDidChange, object: nil)
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }

        let needsTemporaryReveal = allowTemporaryReveal
            && captureRealIcons
            && isHidden
            && usesNativeMenuBarVisibility
            && PermissionManager.current.screenRecording
            && !preferences.hiddenBundleIdentifiers.isEmpty

        if needsTemporaryReveal {
            nativeHideTask?.cancel()
            nativeHideTask = nil
            pendingAllowedBundles = nil
            lastAppliedAllowedBundles = nil
            nativeVisibility.show()
            // Allow MenuBarAgent to finish fading icons in and settling their final frames.
            try? await Task.sleep(for: .milliseconds(550))
        }

        let discovered = await itemService.scanMenuBarApps()
        var namesToRecord: [String: String] = [:]
        for item in discovered {
            let name = MenuBarAppIdentityCache.shared.displayName(
                for: item.bundleIdentifier,
                fallbackName: item.ownerName
            )
            namesToRecord[item.bundleIdentifier] = name
            outsideApplicationsMap[item.bundleIdentifier] = item.runsOutsideApplicationsFolder
        }

        // Only capture real status icons while the bar is actually visible (never mid-hide).
        let canCaptureNow = captureRealIcons
            && PermissionManager.current.screenRecording
            && !discovered.isEmpty
            && (!isHidden || needsTemporaryReveal)
        if canCaptureNow {
            let captured = await itemService.captureStatusIcons(for: discovered)
            // Guard against a hide starting while the capture was in flight.
            if !isHidden || needsTemporaryReveal {
                for (bundleID, image) in captured {
                    CapturedStatusIconCache.shared.store(image, for: bundleID)
                }
            }
        }

        if !preferences.hasInitializedHiddenBundles {
            var seeded = Set<String>()
            if let boundary = toggleBoundaryTopLeft(), boundary.minX > 40 {
                for item in discovered {
                    if let frame = item.frame, frame.midX < boundary.minX {
                        seeded.insert(item.bundleIdentifier)
                    }
                }
            }
            preferences.seedHiddenBundlesIfNeeded(seeded)
        }

        preferences.recordKnownMenuBarApps(namesToRecord)
        rebuildMenuBarAppsFromStore()

        if isHidden && usesNativeMenuBarVisibility {
            applyNativeVisibility()
        }
        if panelController.isVisible {
            presentFloatingPanel()
        }
        NotificationCenter.default.post(name: .menuBarAppsDidChange, object: nil)
    }

    /// Quietly fills in real status icons for newly launched apps once the user expands the bar.
    private func scheduleLazyMissingIconCaptureIfNeeded() {
        lazyIconCaptureTask?.cancel()
        lazyIconCaptureTask = nil
        guard !isHidden,
              PermissionManager.current.accessibility,
              PermissionManager.current.screenRecording,
              menuBarApps.contains(where: { $0.isRunning && $0.capturedIcon == nil }) else {
            return
        }
        lazyIconCaptureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard let self, !Task.isCancelled, !self.isHidden, !self.isRefreshing else { return }
            let missingBundles = Set(self.menuBarApps.filter { $0.isRunning && $0.capturedIcon == nil }.map(\.bundleIdentifier))
            guard !missingBundles.isEmpty else { return }
            let discovered = await self.itemService.scanMenuBarApps()
            guard !Task.isCancelled, !self.isHidden else { return }
            let targets = discovered.filter { missingBundles.contains($0.bundleIdentifier) }
            guard !targets.isEmpty else { return }
            let captured = await self.itemService.captureStatusIcons(for: targets)
            guard !Task.isCancelled, !self.isHidden, !captured.isEmpty else { return }
            for (bundleID, image) in captured {
                CapturedStatusIconCache.shared.store(image, for: bundleID)
            }
            self.rebuildMenuBarAppsFromStore()
            NotificationCenter.default.post(name: .hiddenAppsDidChange, object: self)
        }
    }

    func activateApp(_ entry: MenuBarAppEntry, rightClick: Bool) {
        panelController.close()

        Task { @MainActor [weak self] in
            guard let self else { return }
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleIdentifier)
                .first { !$0.isTerminated }
            guard let pid = running?.processIdentifier ?? entry.pid else { return }

            if !self.isHidden {
                if await self.itemService.tryActivateStatusItem(pid: pid, rightClick: rightClick) {
                    return
                }
                _ = await self.itemService.waitAndClickStatusItem(pid: pid, rightClick: rightClick)
                return
            }

            // Temporarily reveal so macOS paints the status item, then click only this app's slot.
            self.expandIcons()
            if self.preferences.autoHideEnabled {
                self.scheduleAutoHideIfNeeded(minimumDelay: 6)
            }
            guard !self.isHidden else { return }
            _ = await self.itemService.waitAndClickStatusItem(pid: pid, rightClick: rightClick)
        }
    }

    func resetStatusItemPositions() {
        panelController.close()
        stopAutoHideTimer()
        removeStatusItems()

        let defaults = UserDefaults.standard
        let allNames = [Constants.toggleAutosaveName, Constants.spacerAutosaveName] + Constants.legacyAutosaveNames
        for name in allNames {
            defaults.removeObject(forKey: preferredPositionKey(for: name))
            defaults.removeObject(forKey: preferredPositionKey(for: saltedName(name)))
        }
        defaults.removeObject(forKey: Constants.togglePositionDefaultsKey)
        itemGeneration += 1
        defaults.set(itemGeneration, forKey: Constants.generationDefaultsKey)

        isHidden = false
        createStatusItems()
        applyLayout()
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    // MARK: - Native & Legacy Visibility Layout

    private func computeAllowedBundles(excluding hidden: Set<String>) -> [String] {
        var allowed = Set<String>()
        allowed.insert(ownBundleIdentifier)
        allowed.insert("com.apple.controlcenter")

        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { continue }
            if bundleID == "com.apple.MenuBarAgent" { continue }
            if !MenuBarItemService.mayOwnStatusItems(bundleURL: app.bundleURL, bundleIdentifier: bundleID) {
                continue
            }
            if !hidden.contains(bundleID) {
                allowed.insert(bundleID)
            }
        }
        for bundleID in preferences.knownMenuBarApps.keys where !hidden.contains(bundleID) {
            allowed.insert(bundleID)
        }
        allowed.insert(ownBundleIdentifier)
        return allowed.sorted()
    }

    private func applyNativeVisibility() {
        let hidden = preferences.hiddenBundleIdentifiers
        guard !hidden.isEmpty else {
            nativeHideTask?.cancel()
            nativeHideTask = nil
            pendingAllowedBundles = nil
            lastAppliedAllowedBundles = nil
            nativeVisibility.show()
            return
        }

        let allowed = computeAllowedBundles(excluding: hidden)
        if nativeVisibility.isActive, lastAppliedAllowedBundles == allowed {
            return
        }
        if pendingAllowedBundles == allowed, nativeHideTask != nil {
            return
        }

        nativeHideTask?.cancel()
        pendingAllowedBundles = allowed
        nativeHideTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.isHidden else { return }
            let succeeded = await self.nativeVisibility.hide(allowedBundles: allowed)
            guard !Task.isCancelled, self.isHidden else {
                if self.pendingAllowedBundles == allowed {
                    self.pendingAllowedBundles = nil
                }
                return
            }
            if self.pendingAllowedBundles == allowed {
                self.pendingAllowedBundles = nil
                self.nativeHideTask = nil
            }
            if succeeded {
                self.lastAppliedAllowedBundles = allowed
            } else if !self.nativeVisibility.isActive {
                self.installLegacySpacer()
            }
        }
    }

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
            if usesNativeMenuBarVisibility {
                removeLegacySpacer()
                applyNativeVisibility()
            } else {
                installLegacySpacer()
            }
        } else {
            pendingAllowedBundles = nil
            lastAppliedAllowedBundles = nil
            nativeVisibility.show()
            removeLegacySpacer()
        }
    }

    // MARK: - Legacy Spacer Fallback (macOS 14–26)

    private func installLegacySpacer() {
        removeLegacySpacer()
        let togglePos = ensureTogglePreferredPosition()
        let widest = NSScreen.screens.map(\.frame.width).max() ?? 1440
        let length = max(500, min(widest * 2, Constants.maximumStatusItemLength))

        UserDefaults.standard.set(
            togglePos + Constants.spacerPositionOffset,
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
        legacySpacerItem = spacer
    }

    private func removeLegacySpacer() {
        if let legacySpacerItem {
            NSStatusBar.system.removeStatusItem(legacySpacerItem)
            self.legacySpacerItem = nil
        }
    }

    // MARK: - App Catalog & Launch Sync

    private func rebuildMenuBarAppsFromStore() {
        var runningByBundle: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { continue }
            if runningByBundle[bundleID] == nil {
                runningByBundle[bundleID] = app
            }
        }

        let allBundles = Set(preferences.knownMenuBarApps.keys)
            .union(preferences.hiddenBundleIdentifiers)
            .filter { $0 != ownBundleIdentifier && !MenuBarItemService.systemItemOwners.contains($0) }

        let entries: [MenuBarAppEntry] = allBundles.map { bundleID in
            let runningApp = runningByBundle[bundleID]
            let fallbackName = runningApp?.localizedName ?? preferences.knownMenuBarApps[bundleID]
            let name = MenuBarAppIdentityCache.shared.displayName(for: bundleID, fallbackName: fallbackName)
            let icon = MenuBarAppIdentityCache.shared.icon(for: bundleID, fallbackName: fallbackName)
            let outsideApps: Bool = {
                if let known = outsideApplicationsMap[bundleID] { return known }
                if let url = runningApp?.bundleURL {
                    let result = MenuBarItemService.runsOutsideApplicationsFolder(url)
                    outsideApplicationsMap[bundleID] = result
                    return result
                }
                return false
            }()
            return MenuBarAppEntry(
                bundleIdentifier: bundleID,
                name: name,
                pid: runningApp?.processIdentifier,
                icon: icon,
                capturedIcon: CapturedStatusIconCache.shared.icon(for: bundleID),
                isHidden: preferences.isBundleHidden(bundleID),
                isRunning: runningApp != nil,
                runsOutsideApplicationsFolder: outsideApps
            )
        }

        menuBarApps = entries.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.bundleIdentifier < rhs.bundleIdentifier : order == .orderedAscending
        }
    }

    private func syncRunningApplicationsDiff() {
        let currentApps = NSWorkspace.shared.runningApplications
        let currentPIDs = Set(currentApps.map(\.processIdentifier))
        let launchedPIDs = currentPIDs.subtracting(knownRunningPIDs)
        let terminatedPIDs = knownRunningPIDs.subtracting(currentPIDs)
        knownRunningPIDs = currentPIDs

        if !launchedPIDs.isEmpty {
            for app in currentApps where launchedPIDs.contains(app.processIdentifier) {
                handleApplicationLaunched(app)
            }
        }
        if !terminatedPIDs.isEmpty {
            var changed = false
            for index in menuBarApps.indices {
                if let pid = menuBarApps[index].pid, terminatedPIDs.contains(pid) {
                    let stillRunning = NSRunningApplication.runningApplications(withBundleIdentifier: menuBarApps[index].bundleIdentifier)
                        .first { !$0.isTerminated }
                    menuBarApps[index] = MenuBarAppEntry(
                        bundleIdentifier: menuBarApps[index].bundleIdentifier,
                        name: menuBarApps[index].name,
                        pid: stillRunning?.processIdentifier,
                        icon: menuBarApps[index].icon,
                        capturedIcon: menuBarApps[index].capturedIcon,
                        isHidden: menuBarApps[index].isHidden,
                        isRunning: stillRunning != nil,
                        runsOutsideApplicationsFolder: menuBarApps[index].runsOutsideApplicationsFolder
                    )
                    changed = true
                }
            }
            if changed {
                if panelController.isVisible {
                    presentFloatingPanel()
                }
                NotificationCenter.default.post(name: .menuBarAppsDidChange, object: nil)
            }
        }
    }

    private func handleApplicationLaunched(_ app: NSRunningApplication?) {
        guard let app, !app.isTerminated else { return }
        let pid = app.processIdentifier
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let bundleID = app.bundleIdentifier,
              bundleID != ownBundleIdentifier,
              MenuBarItemService.mayOwnStatusItems(bundleURL: app.bundleURL, bundleIdentifier: bundleID) else {
            return
        }

        // If BarTuck is collapsed and this newly launched app is NOT switched hidden,
        // update the native allow-list immediately so macOS keeps its icon visible.
        if isHidden && usesNativeMenuBarVisibility
            && !preferences.hiddenBundleIdentifiers.isEmpty
            && !preferences.isBundleHidden(bundleID) {
            applyNativeVisibility()
        }

        if let index = menuBarApps.firstIndex(where: { $0.bundleIdentifier == bundleID }) {
            if !menuBarApps[index].isRunning || menuBarApps[index].pid != pid {
                menuBarApps[index] = MenuBarAppEntry(
                    bundleIdentifier: bundleID,
                    name: menuBarApps[index].name,
                    pid: pid,
                    icon: menuBarApps[index].icon,
                    capturedIcon: menuBarApps[index].capturedIcon,
                    isHidden: menuBarApps[index].isHidden,
                    isRunning: true,
                    runsOutsideApplicationsFolder: menuBarApps[index].runsOutsideApplicationsFolder
                )
                if panelController.isVisible {
                    presentFloatingPanel()
                }
                NotificationCenter.default.post(name: .menuBarAppsDidChange, object: nil)
            }
            return
        }

        // Unknown app: probe ONLY this single process off-main-thread after a short settle.
        guard PermissionManager.current.accessibility else { return }
        pendingAppProbes[pid]?.cancel()
        pendingAppProbes[pid] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, !Task.isCancelled else { return }
            self.pendingAppProbes.removeValue(forKey: pid)
            guard let discovered = await self.itemService.scanSingleApp(pid: pid) else { return }
            let name = MenuBarAppIdentityCache.shared.displayName(
                for: discovered.bundleIdentifier,
                fallbackName: discovered.ownerName
            )
            if PermissionManager.current.screenRecording,
               !self.isHidden || !self.preferences.isBundleHidden(discovered.bundleIdentifier),
               CapturedStatusIconCache.shared.icon(for: discovered.bundleIdentifier) == nil {
                let captured = await self.itemService.captureStatusIcons(for: [discovered])
                if let image = captured[discovered.bundleIdentifier] {
                    CapturedStatusIconCache.shared.store(image, for: discovered.bundleIdentifier)
                }
            }
            self.outsideApplicationsMap[discovered.bundleIdentifier] = discovered.runsOutsideApplicationsFolder
            self.preferences.recordKnownMenuBarApps([discovered.bundleIdentifier: name])
            self.rebuildMenuBarAppsFromStore()
            NotificationCenter.default.post(name: .menuBarAppsDidChange, object: nil)
        }
    }

    private func handleApplicationTerminated(_ app: NSRunningApplication?) {
        guard let app, let bundleID = app.bundleIdentifier else { return }
        pendingAppProbes[app.processIdentifier]?.cancel()
        pendingAppProbes.removeValue(forKey: app.processIdentifier)

        guard let index = menuBarApps.firstIndex(where: { $0.bundleIdentifier == bundleID }) else { return }
        let stillRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { !$0.isTerminated && $0.processIdentifier != app.processIdentifier }
        menuBarApps[index] = MenuBarAppEntry(
            bundleIdentifier: bundleID,
            name: menuBarApps[index].name,
            pid: stillRunning?.processIdentifier,
            icon: menuBarApps[index].icon,
            capturedIcon: menuBarApps[index].capturedIcon,
            isHidden: menuBarApps[index].isHidden,
            isRunning: stillRunning != nil,
            runsOutsideApplicationsFolder: menuBarApps[index].runsOutsideApplicationsFolder
        )
        if panelController.isVisible {
            presentFloatingPanel()
        }
        NotificationCenter.default.post(name: .menuBarAppsDidChange, object: nil)
    }

    // MARK: - Floating Panel

    private func wirePanelCallbacks() {
        panelController.onActivateItem = { [weak self] entry, rightClick in
            self?.activateApp(entry, rightClick: rightClick)
        }
        panelController.onOpenOverview = { [weak self] in
            self?.openOverview()
        }
        panelController.onOpenSettings = { [weak self] in
            self?.openSettings()
        }
        panelController.onDismiss = {
            NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
        }
        panelController.onRequestAccessibility = {
            PermissionManager.requestAccessibility()
        }
    }

    private func presentFloatingPanel() {
        ensureToggleVisible()
        let button = toggleItem?.button
        let buttonWindow = button?.window
        let anchorRect: NSRect
        if let button, let buttonWindow {
            let buttonRectInWindow = button.convert(button.bounds, to: nil)
            anchorRect = buttonWindow.convertToScreen(buttonRectInWindow)
        } else if let boundary = toggleBoundaryTopLeft(),
                  let screen = NSScreen.main ?? NSScreen.screens.first {
            anchorRect = NSRect(
                x: boundary.minX,
                y: screen.frame.maxY - boundary.maxY,
                width: boundary.width,
                height: boundary.height
            )
        } else {
            return
        }
        let targetScreen = buttonWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        panelController.show(
            relativeTo: anchorRect,
            anchorWindow: buttonWindow,
            on: targetScreen,
            items: hiddenRunningApps,
            hasConfiguredHiddenApps: !preferences.hiddenBundleIdentifiers.isEmpty,
            permissions: PermissionManager.current
        )
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    // MARK: - Status Item Setup & Actions

    private func createStatusItems() {
        cleanupLegacyPositionDefaults()
        _ = ensureTogglePreferredPosition()

        let toggle = NSStatusBar.system.statusItem(withLength: Constants.toggleLength)
        toggle.autosaveName = saltedName(Constants.toggleAutosaveName)
        if let button = toggle.button {
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = "BarTuck（左键展开或收起，右键打开设置）"
            button.target = self
            button.action = #selector(handleToggleClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.focusRingType = .none
        }
        self.toggleItem = toggle
        applyLayout()
    }

    private func removeStatusItems() {
        removeLegacySpacer()
        if let toggleItem {
            NSStatusBar.system.removeStatusItem(toggleItem)
            self.toggleItem = nil
        }
    }

    private func toggleBoundaryTopLeft() -> CGRect? {
        guard let frame = toggleItem?.button?.window?.frame,
              frame.width > 1,
              frame.minX > 1 else {
            return nil
        }
        return MenuBarItemService.appKitToTopLeft(frame)
    }

    private func saltedName(_ base: String) -> String {
        "\(base)G\(itemGeneration)"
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

    private func cleanupLegacyPositionDefaults() {
        let defaults = UserDefaults.standard
        for name in Constants.legacyAutosaveNames {
            defaults.removeObject(forKey: preferredPositionKey(for: name))
        }
    }

    @objc
    private func handleToggleClick() {
        guard let button = toggleItem?.button else { return }
        let event = NSApp.currentEvent

        if let event,
           event.type == .rightMouseDown || event.type == .rightMouseUp
            || event.modifierFlags.contains(.control) {
            showContextMenu(from: button)
            return
        }
        if let event {
            if event.eventNumber == lastToggleClickEventNumber,
               let previous = lastToggleClickTimestamp,
               abs(event.timestamp - previous) < 0.08 {
                return
            }
            lastToggleClickEventNumber = event.eventNumber
            lastToggleClickTimestamp = event.timestamp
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

    private func openOverview() {
        panelController.close()
        ensureToggleVisible()
        DispatchQueue.main.async { [weak self] in
            self?.onOpenOverview?()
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
        }
        NotificationCenter.default.post(name: .tuckStateDidChange, object: nil)
    }

    private func handleHiddenAppsChangedExternally() {
        for index in menuBarApps.indices {
            menuBarApps[index].isHidden = preferences.isBundleHidden(menuBarApps[index].bundleIdentifier)
        }
        if isHidden && usesNativeMenuBarVisibility {
            applyNativeVisibility()
        }
        if panelController.isVisible {
            presentFloatingPanel()
        }
    }

    private func handleScreenParametersChanged() {
        guard isHidden, !usesNativeMenuBarVisibility else { return }
        installLegacySpacer()
    }

    // MARK: - Auto-Hide Timer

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
        let menuBarHeight = screen.map { max(24, $0.frame.maxY - $0.visibleFrame.maxY) } ?? 30
        let menuOrPopoverOpen = itemService.hasOpenMenuOrPopover(
            excludingPID: ProcessInfo.processInfo.processIdentifier,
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

        hideIcons()
    }
}
