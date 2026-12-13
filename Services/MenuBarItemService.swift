import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
enum PermissionManager {
    private static var permissionMonitor: Timer?
    private static var lastKnownState: PermissionState?
    private static var pollingConsumers = 0

    static var current: PermissionState {
        PermissionState(
            accessibility: AXIsProcessTrusted(),
            screenRecording: CGPreflightScreenCaptureAccess()
        )
    }

    static func beginPolling() {
        pollingConsumers += 1
        refresh()
        let state = current
        guard !(state.accessibility && state.screenRecording), permissionMonitor == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionMonitor = timer
    }

    static func endPolling() {
        pollingConsumers = max(0, pollingConsumers - 1)
        if pollingConsumers == 0 {
            permissionMonitor?.invalidate()
            permissionMonitor = nil
        }
    }

    static func refresh() {
        let state = current
        if state.accessibility && state.screenRecording {
            permissionMonitor?.invalidate()
            permissionMonitor = nil
        }
        guard state != lastKnownState else { return }
        lastKnownState = state
        NotificationCenter.default.post(name: .permissionsDidChange, object: state)
    }

    static func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openAccessibilitySettings()
    }

    static func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        openScreenRecordingSettings()
    }

    static func openAccessibilitySettings() {
        openPrivacySettings(anchor: "Privacy_Accessibility")
    }

    static func openScreenRecordingSettings() {
        openPrivacySettings(anchor: "Privacy_ScreenCapture")
    }

    private static func openPrivacySettings(anchor: String) {
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)",
            "x-apple.systempreferences:"
        ]
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            if NSWorkspace.shared.open(url) { return }
        }

        let alert = NSAlert()
        alert.messageText = "无法打开系统设置"
        alert.informativeText = "请手动前往「系统设置 › 隐私与安全性」找到对应权限。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}

// MARK: - Captured Status Icon Disk & Memory Cache

/// Stores real captured status-bar glyphs in memory and on disk so BarTuck shows crisp real
/// menu-bar icons across launches without running ScreenCaptureKit on every startup or collapse.
@MainActor
final class CapturedStatusIconCache {
    static let shared = CapturedStatusIconCache()

    private struct DiskMeta: Codable {
        let width: Double
        let height: Double
    }

    private let cacheDirectory: URL
    private let ioQueue = DispatchQueue(label: "com.bartuck.status-icon-cache", qos: .utility)
    private var memoryCache: [String: NSImage] = [:]
    private var loadedFromDisk = Set<String>()

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        cacheDirectory = base
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.bartuck.app", isDirectory: true)
            .appendingPathComponent("status-icons", isDirectory: true)
    }

    func icon(for bundleIdentifier: String) -> NSImage? {
        if let cached = memoryCache[bundleIdentifier] {
            return cached
        }
        guard !loadedFromDisk.contains(bundleIdentifier) else { return nil }
        loadedFromDisk.insert(bundleIdentifier)

        let pngURL = fileURL(for: bundleIdentifier, ext: "png")
        let metaURL = fileURL(for: bundleIdentifier, ext: "json")
        guard let data = try? Data(contentsOf: pngURL),
              let rep = NSBitmapImageRep(data: data),
              let cgImage = rep.cgImage else {
            return nil
        }

        let logicalSize: NSSize
        if let metaData = try? Data(contentsOf: metaURL),
           let meta = try? JSONDecoder().decode(DiskMeta.self, from: metaData),
           meta.width > 1, meta.height > 1 {
            logicalSize = NSSize(width: meta.width, height: meta.height)
        } else {
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            logicalSize = NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        }
        let image = NSImage(cgImage: cgImage, size: logicalSize)
        memoryCache[bundleIdentifier] = image
        return image
    }

    func store(_ image: NSImage, for bundleIdentifier: String) {
        memoryCache[bundleIdentifier] = image
        loadedFromDisk.insert(bundleIdentifier)

        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return }
        let meta = DiskMeta(width: Double(image.size.width), height: Double(image.size.height))
        let metaData = try? JSONEncoder().encode(meta)

        let dir = cacheDirectory
        let pngURL = fileURL(for: bundleIdentifier, ext: "png")
        let metaURL = fileURL(for: bundleIdentifier, ext: "json")
        ioQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? pngData.write(to: pngURL, options: .atomic)
            if let metaData {
                try? metaData.write(to: metaURL, options: .atomic)
            }
        }
    }

    func remove(for bundleIdentifier: String) {
        memoryCache.removeValue(forKey: bundleIdentifier)
        loadedFromDisk.remove(bundleIdentifier)
        let pngURL = fileURL(for: bundleIdentifier, ext: "png")
        let metaURL = fileURL(for: bundleIdentifier, ext: "json")
        ioQueue.async {
            try? FileManager.default.removeItem(at: pngURL)
            try? FileManager.default.removeItem(at: metaURL)
        }
    }

    private func fileURL(for bundleIdentifier: String, ext: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let safe = bundleIdentifier.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return cacheDirectory.appendingPathComponent("\(String(safe)).\(ext)")
    }
}

// MARK: - App Identity & Icon Cache (zero ScreenCaptureKit)

@MainActor
final class MenuBarAppIdentityCache {
    static let shared = MenuBarAppIdentityCache()

    private enum IconSource: Equatable {
        case app(URL)
        case symbol(String)
        case generic
    }

    private struct ResolvedIdentity {
        let name: String
        let iconSource: IconSource
    }

    /// Friendly display names & SF Symbols for macOS background agents that own a menu-bar icon.
    private static let knownServices: [String: (label: String, appBundle: String?, symbol: String)] = [
        "com.apple.chronod": ("小组件与实时活动", nil, "widget.small"),
        "com.apple.calaccessd": ("日历", "com.apple.iCal", "calendar"),
        "com.apple.sharingd": ("隔空投送与共享", nil, "dot.radiowaves.left.and.right"),
        "com.apple.siriactionsd": ("快捷指令", "com.apple.shortcuts", "bolt"),
        "com.apple.photolibraryd": ("照片", "com.apple.Photos", "photo"),
        "com.apple.print.daemon.printtool": ("打印", nil, "printer"),
        "com.apple.screensharing.agent": ("屏幕共享", "com.apple.ScreenSharing", "display"),
        "com.apple.SSMenuAgent": ("屏幕共享", "com.apple.ScreenSharing", "display"),
        "com.apple.UIKitSystemApp": ("iPhone 与 iPad 应用", nil, "ipad.and.iphone"),
        "com.apple.backgroundtaskmanagement.agent": ("后台项目", nil, "gearshape"),
        "com.apple.wifi.WiFiAgent": ("Wi-Fi", nil, "wifi"),
        "com.apple.systemuiserver": ("系统菜单项", nil, "menubar.rectangle")
    ]

    private var identities: [String: ResolvedIdentity] = [:]
    private var icons: [String: NSImage] = [:]

    private init() {}

    func displayName(for bundleIdentifier: String, fallbackName: String? = nil) -> String {
        let resolved = resolve(bundleIdentifier: bundleIdentifier, fallbackName: fallbackName)
        return resolved.name
    }

    func icon(for bundleIdentifier: String, fallbackName: String? = nil) -> NSImage {
        if let cached = icons[bundleIdentifier] {
            return cached
        }
        let source = resolve(bundleIdentifier: bundleIdentifier, fallbackName: fallbackName).iconSource
        let image = loadIcon(for: source)
        if source != .generic {
            icons[bundleIdentifier] = image
        }
        return image
    }

    private func resolve(bundleIdentifier: String, fallbackName: String?) -> ResolvedIdentity {
        if let cached = identities[bundleIdentifier] {
            return cached
        }

        if let service = Self.knownServices[bundleIdentifier] {
            let source: IconSource
            if let appBundle = service.appBundle,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appBundle) {
                source = .app(Self.outermostApp(url))
            } else {
                source = .symbol(service.symbol)
            }
            let result = ResolvedIdentity(name: service.label, iconSource: source)
            identities[bundleIdentifier] = result
            return result
        }

        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first(where: { !$0.isTerminated }),
           let bundleURL = running.bundleURL {
            let appURL = Self.outermostApp(bundleURL)
            let name = Self.appDisplayName(for: appURL) ?? running.localizedName ?? fallbackName ?? bundleIdentifier
            let result = ResolvedIdentity(name: name, iconSource: .app(appURL))
            identities[bundleIdentifier] = result
            return result
        }

        if let installedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            let appURL = Self.outermostApp(installedURL)
            let name = Self.appDisplayName(for: appURL) ?? fallbackName ?? bundleIdentifier
            let result = ResolvedIdentity(name: name, iconSource: .app(appURL))
            identities[bundleIdentifier] = result
            return result
        }

        let name = fallbackName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = (name?.isEmpty == false ? name! : nil) ?? bundleIdentifier
        return ResolvedIdentity(name: effectiveName, iconSource: .generic)
    }

    private static func outermostApp(_ url: URL) -> URL {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return url }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[0...index])))
    }

    private static func appDisplayName(for appURL: URL) -> String? {
        let raw = FileManager.default.displayName(atPath: appURL.path)
        let stripped = raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let stem = appURL.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? nil : stem
    }

    private func loadIcon(for source: IconSource) -> NSImage {
        let targetSize = NSSize(width: UITheme.Space.x3, height: UITheme.Space.x3)
        switch source {
        case .app(let url):
            let image = (NSWorkspace.shared.icon(forFile: url.path).copy() as? NSImage) ?? NSImage()
            image.size = targetSize
            return image
        case .symbol(let name):
            if let symbol = UITheme.Symbol.image(name, pointSize: 14, weight: .regular) {
                return symbol
            }
            return loadIcon(for: .generic)
        case .generic:
            let image = (NSWorkspace.shared.icon(for: .applicationBundle).copy() as? NSImage) ?? NSImage()
            image.size = targetSize
            return image
        }
    }
}

// MARK: - Lightweight Concurrent Menu Bar Inventory

struct DiscoveredMenuBarApp: Sendable {
    let bundleIdentifier: String
    let pid: pid_t
    let ownerName: String?
    /// Rightmost observed status-item frame in top-left Accessibility coordinates, if readable.
    let frame: CGRect?
    let runsOutsideApplicationsFolder: Bool
}

private struct AXBox: @unchecked Sendable {
    let element: AXUIElement?
    let frame: CGRect?
}

@MainActor
final class MenuBarItemService {
    static let shared = MenuBarItemService()

    /// Bundles whose items are macOS's own controls protected by system item identifiers.
    static let systemItemOwners: Set<String> = [
        "com.apple.MenuBarAgent",
        "com.apple.controlcenter",
        "com.apple.TextInputMenuAgent"
    ]

    private nonisolated static let fastTimeout: Float = 0.1
    private nonisolated static let retryTimeout: Float = 0.35

    private final class LockedResults: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [ProbeResult]

        init(count: Int) {
            self.storage = [ProbeResult](repeating: .none, count: count)
        }

        func set(_ index: Int, _ value: ProbeResult) {
            lock.lock()
            storage[index] = value
            lock.unlock()
        }

        func snapshot() -> [ProbeResult] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private struct AppCandidate: Sendable {
        let pid: pid_t
        let bundleIdentifier: String
        let ownerName: String?
        let runsOutsideApplicationsFolder: Bool
    }

    private enum ProbeResult: Sendable {
        case none
        case found(DiscoveredMenuBarApp)
        case timedOut
    }

    private init() {}

    static func appKitToTopLeft(_ rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let topLeftY = primaryHeight - rect.maxY
        return CGRect(x: rect.minX, y: topLeftY, width: rect.width, height: rect.height)
    }

    static func debugDump(_ label: String, _ lines: [String]) {
        guard ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" else { return }
        let text = "=== \(label) ===\n" + lines.joined(separator: "\n") + "\n"
        let url = URL(fileURLWithPath: "/tmp/bartuck-scan.log")
        let data = Data(text.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// Skip XPC services and app extensions (dozens of WebKit/system helpers that never own
    /// status items and would otherwise sit out the AX timeout).
    static func mayOwnStatusItems(bundleURL: URL?, bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        if systemItemOwners.contains(bundleIdentifier) { return false }
        if let url = bundleURL, ["xpc", "appex"].contains(url.pathExtension.lowercased()) {
            return false
        }
        return true
    }

    static func runsOutsideApplicationsFolder(_ bundleURL: URL?) -> Bool {
        guard let url = bundleURL else { return false }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if ["/System/", "/usr/", "/Library/Apple/"].contains(where: path.hasPrefix) {
            return false
        }
        let appFolders = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
        return !appFolders.contains { folder in
            path.hasPrefix(folder.resolvingSymlinksInPath().standardizedFileURL.path + "/")
        }
    }

    /// Concurrent off-main-thread shallow AXExtrasMenuBar inventory.
    /// Finishes in ~100-200ms without blocking the UI or capturing any screenshots.
    func scanMenuBarApps() async -> [DiscoveredMenuBarApp] {
        guard AXIsProcessTrusted() else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier

        let candidates: [AppCandidate] = NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard pid > 0, pid != ownPID, !app.isTerminated,
                  let bundleID = app.bundleIdentifier,
                  bundleID != ownBundle,
                  Self.mayOwnStatusItems(bundleURL: app.bundleURL, bundleIdentifier: bundleID) else {
                return nil
            }
            return AppCandidate(
                pid: pid,
                bundleIdentifier: bundleID,
                ownerName: app.localizedName,
                runsOutsideApplicationsFolder: Self.runsOutsideApplicationsFolder(app.bundleURL)
            )
        }
        guard !candidates.isEmpty else { return [] }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let discovered = Self.probeConcurrently(candidates)
                continuation.resume(returning: discovered)
            }
        }
    }

    /// Lightweight single-process check when an app launches. Costs 1 AX round-trip off main thread.
    func scanSingleApp(pid: pid_t) async -> DiscoveredMenuBarApp? {
        guard AXIsProcessTrusted(), pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              let bundleID = app.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier,
              Self.mayOwnStatusItems(bundleURL: app.bundleURL, bundleIdentifier: bundleID) else {
            return nil
        }

        let candidate = AppCandidate(
            pid: pid,
            bundleIdentifier: bundleID,
            ownerName: app.localizedName,
            runsOutsideApplicationsFolder: Self.runsOutsideApplicationsFolder(app.bundleURL)
        )

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                switch Self.probe(candidate, timeout: Self.retryTimeout) {
                case .found(let item):
                    continuation.resume(returning: item)
                case .none, .timedOut:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - Single-PID Activation (for floating bar clicks)

    /// Attempts to trigger an app's menu-bar item directly through its own AXExtrasMenuBar.
    func tryActivateStatusItem(pid: pid_t, rightClick: Bool) async -> Bool {
        guard AXIsProcessTrusted(), pid > 0 else { return false }
        let box: AXBox = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let el = Self.firstExtrasItem(pid: pid, timeout: 0.25)
                continuation.resume(returning: AXBox(element: el, frame: nil))
            }
        }
        guard let element = box.element else { return false }
        AXUIElementSetMessagingTimeout(element, 0.4)
        let actions = Self.copyActions(element)
        let candidates: [String]
        if rightClick {
            candidates = [kAXShowMenuAction]
        } else if actions.contains(kAXPressAction) {
            candidates = [kAXPressAction]
        } else {
            candidates = [kAXShowMenuAction]
        }
        for action in candidates where actions.contains(action) {
            guard AXUIElementPerformAction(element, action as CFString) == .success else { continue }
            try? await Task.sleep(for: .milliseconds(160))
            if menuIsVisible(forPID: pid) { return true }
        }
        return false
    }

    /// Waits briefly for a single app's status item to become visible on screen, then clicks it.
    func waitAndClickStatusItem(pid: pid_t, rightClick: Bool) async -> Bool {
        guard AXIsProcessTrusted(), pid > 0 else { return false }

        var resolvedFrame: CGRect?
        var resolvedElement: AXUIElement?
        var previousX: CGFloat?
        var stablePolls = 0

        for _ in 0..<24 {
            if Task.isCancelled { return false }
            let probe: AXBox = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if let el = Self.firstExtrasItem(pid: pid, timeout: 0.2),
                       let frame = Self.copyFrame(el) {
                        continuation.resume(returning: AXBox(element: el, frame: frame))
                    } else {
                        continuation.resume(returning: AXBox(element: nil, frame: nil))
                    }
                }
            }
            if let el = probe.element, let frame = probe.frame, isVisibleMenuBarFrame(frame) {
                resolvedElement = el
                resolvedFrame = frame
                if let prev = previousX, abs(frame.minX - prev) <= 1.5 {
                    stablePolls += 1
                    if stablePolls >= 2 { break }
                } else {
                    stablePolls = 0
                }
                previousX = frame.minX
            } else {
                previousX = nil
                stablePolls = 0
            }
            try? await Task.sleep(for: .milliseconds(50))
        }

        if let frame = resolvedFrame, await clickPoint(CGPoint(x: frame.midX, y: frame.midY), rightClick: rightClick) {
            return true
        }
        if let element = resolvedElement {
            let actions = Self.copyActions(element)
            let action = rightClick ? kAXShowMenuAction : (actions.contains(kAXPressAction) ? kAXPressAction : kAXShowMenuAction)
            if actions.contains(action) {
                return AXUIElementPerformAction(element, action as CFString) == .success
            }
        }
        return false
    }

    func hasOpenMenuOrPopover(excludingPID ownPID: pid_t, isolatedItemPID: pid_t? = nil, menuBarHeight: CGFloat) -> Bool {
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let controlCenterPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first?.processIdentifier
        return windowList.contains { info in
            guard let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber else { return false }
            let pid = pid_t(pidNumber.int32Value)
            guard pid != ownPID,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                return false
            }
            if layer >= 101 && bounds.width > 20 && bounds.height > 20 {
                return true
            }
            if let controlCenterPID, pid == controlCenterPID, layer >= 20, bounds.height > 60 {
                return true
            }
            if let isolatedItemPID, pid == isolatedItemPID, layer >= 20,
               bounds.minY <= menuBarHeight + 24,
               bounds.height > 40, bounds.height < 900 {
                return true
            }
            return false
        }
    }

    private func menuIsVisible(forPID pid: pid_t) -> Bool {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let menuBarHeight = screen.map { max(24, $0.frame.maxY - $0.visibleFrame.maxY) } ?? 30
        return hasOpenMenuOrPopover(
            excludingPID: ProcessInfo.processInfo.processIdentifier,
            isolatedItemPID: pid,
            menuBarHeight: menuBarHeight
        )
    }

    private func isVisibleMenuBarFrame(_ frame: CGRect) -> Bool {
        guard frame.width > 1, frame.height > 1 else { return false }
        return NSScreen.screens.contains { screen in
            let bounds = Self.appKitToTopLeft(screen.frame)
            return frame.minX >= bounds.minX - 2
                && frame.maxX <= bounds.maxX + 2
                && frame.minY >= bounds.minY - 20
                && frame.minY <= bounds.minY + 80
        }
    }

    private func clickPoint(_ center: CGPoint, rightClick: Bool) async -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let downType: CGEventType = rightClick ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightClick ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = rightClick ? .right : .left

        guard let moveEvent = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: button),
              let downEvent = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: center, mouseButton: button),
              let upEvent = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: center, mouseButton: button) else {
            return false
        }
        downEvent.setIntegerValueField(.mouseEventClickState, value: 1)
        upEvent.setIntegerValueField(.mouseEventClickState, value: 1)
        downEvent.setIntegerValueField(.mouseEventButtonNumber, value: rightClick ? 2 : 0)
        upEvent.setIntegerValueField(.mouseEventButtonNumber, value: rightClick ? 2 : 0)
        moveEvent.flags = []
        downEvent.flags = []
        upEvent.flags = []

        moveEvent.post(tap: .cghidEventTap)
        downEvent.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(50))
        upEvent.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Lightweight Off-Main-Thread Status Icon Capture

    private struct CaptureTarget: Sendable {
        let bundleIdentifier: String
        let frame: CGRect
    }

    private struct DisplayCaptureBatch: Sendable {
        let displayID: UInt32
        let scale: CGFloat
        let menuBarHeight: CGFloat
        let targets: [CaptureTarget]
    }

    private struct CapturedGlyph: @unchecked Sendable {
        let bundleIdentifier: String
        let cgImage: CGImage
        let logicalSize: CGSize
    }

    private final class DeadlineFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finished { return false }
            finished = true
            return true
        }
    }

    /// Captures real menu-bar status icons for all visible discovered apps in a single
    /// ScreenCaptureKit shot per display, performing cropping & trimming off the main thread.
    func captureStatusIcons(for discovered: [DiscoveredMenuBarApp]) async -> [String: NSImage] {
        guard CGPreflightScreenCaptureAccess(), !discovered.isEmpty else { return [:] }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [:] }

        var batchesByDisplay: [UInt32: (scale: CGFloat, menuBarHeight: CGFloat, targets: [CaptureTarget])] = [:]
        for item in discovered {
            guard let frame = item.frame, frame.width > 1, frame.height > 1 else { continue }
            guard let matchedScreen = screens.first(where: { screen in
                let bounds = Self.appKitToTopLeft(screen.frame)
                return frame.midX >= bounds.minX && frame.midX <= bounds.maxX
                    && frame.minY >= bounds.minY - 20 && frame.minY <= bounds.minY + 80
            }) else { continue }

            let displayID = (matchedScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                ?? CGMainDisplayID()
            let scale = max(1.0, matchedScreen.backingScaleFactor)
            let screenBounds = Self.appKitToTopLeft(matchedScreen.frame)
            let rawHeight = matchedScreen.frame.maxY - matchedScreen.visibleFrame.maxY
            let menuBarHeight = max(28.0, min(60.0, max(rawHeight, frame.maxY - screenBounds.minY + 4)))

            var existing = batchesByDisplay[displayID] ?? (scale: scale, menuBarHeight: menuBarHeight, targets: [])
            existing.menuBarHeight = max(existing.menuBarHeight, menuBarHeight)
            existing.targets.append(CaptureTarget(bundleIdentifier: item.bundleIdentifier, frame: frame))
            batchesByDisplay[displayID] = existing
        }

        let batches = batchesByDisplay.map { id, value in
            DisplayCaptureBatch(
                displayID: id,
                scale: value.scale,
                menuBarHeight: value.menuBarHeight,
                targets: value.targets
            )
        }
        guard !batches.isEmpty else { return [:] }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let glyphs = await Self.captureGlyphsWithDeadline(milliseconds: 1200) {
            await Self.captureGlyphBatches(batches, ownPID: ownPID)
        } ?? []

        var captured: [String: NSImage] = [:]
        for glyph in glyphs {
            captured[glyph.bundleIdentifier] = NSImage(cgImage: glyph.cgImage, size: glyph.logicalSize)
        }
        return captured
    }

    private nonisolated static func captureGlyphsWithDeadline(
        milliseconds: Int,
        operation: @escaping @Sendable () async -> [CapturedGlyph]
    ) async -> [CapturedGlyph]? {
        let flag = DeadlineFlag()
        return await withCheckedContinuation { continuation in
            let work = Task.detached(priority: .userInitiated) {
                let value = await operation()
                if flag.claim() { continuation.resume(returning: value) }
            }
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .milliseconds(milliseconds))
                if flag.claim() {
                    work.cancel()
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated static func captureGlyphBatches(
        _ batches: [DisplayCaptureBatch],
        ownPID: pid_t
    ) async -> [CapturedGlyph] {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            var results: [CapturedGlyph] = []

            for batch in batches {
                if Task.isCancelled { break }
                guard let display = content.displays.first(where: { $0.displayID == batch.displayID })
                    ?? content.displays.first else {
                    continue
                }

                // Always use an exact integer point height whose scaled pixel height is EVEN.
                // An odd pixel height (e.g. 65px) causes ScreenCaptureKit to clamp the video
                // surface to 64px and proportionally shrink X by 64/65, shifting right-side
                // menu bar icons left by ~35pt!
                let rawPixelHeight = Int((max(24.0, min(60.0, batch.menuBarHeight)) * batch.scale).rounded(.up))
                let evenPixelHeight = max(24, rawPixelHeight + (rawPixelHeight % 2))
                let stripHeight = CGFloat(evenPixelHeight) / batch.scale

                let rawPixelWidth = Int((CGFloat(display.width) * batch.scale).rounded())
                let evenPixelWidth = max(2, rawPixelWidth - (rawPixelWidth % 2))
                let sourceWidth = CGFloat(evenPixelWidth) / batch.scale

                let displayTopStrip = CGRect(
                    x: display.frame.minX,
                    y: display.frame.minY,
                    width: display.frame.width,
                    height: stripHeight + 20
                )
                let statusWindows = content.windows.filter {
                    ($0.windowLayer == 25 || ($0.windowLayer == 24 && $0.frame.height <= 64))
                        && $0.owningApplication?.processID != ownPID
                        && $0.frame.intersects(displayTopStrip)
                }

                let filter: SCContentFilter
                if !statusWindows.isEmpty {
                    filter = SCContentFilter(display: display, including: statusWindows)
                } else {
                    let excluded = content.windows.filter {
                        $0.owningApplication?.processID == ownPID && $0.windowLayer != 25
                    }
                    filter = SCContentFilter(display: display, excludingWindows: excluded)
                }

                let config = SCStreamConfiguration()
                config.sourceRect = CGRect(x: 0, y: 0, width: sourceWidth, height: stripHeight)
                config.width = evenPixelWidth
                config.height = evenPixelHeight
                config.scalesToFit = false
                config.showsCursor = false

                guard let stripImage = try? await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: config
                ) else {
                    continue
                }

                // Sort left-to-right and clamp slight adjacent AX frame overlaps (commonly 1-3pt
                // on macOS 27) so a neighboring icon sliver never bleeds into a crop.
                let sortedTargets = batch.targets.sorted { $0.frame.minX < $1.frame.minX }
                let imageBounds = CGRect(x: 0, y: 0, width: stripImage.width, height: stripImage.height)

                for (index, target) in sortedTargets.enumerated() {
                    var minX = target.frame.minX
                    var maxX = target.frame.maxX

                    if index > 0 {
                        let prev = sortedTargets[index - 1].frame
                        if prev.maxX > minX {
                            let overlap = prev.maxX - minX
                            // Heavy overlap indicates a stale/unsettled frame; skip instead of poisoning cache.
                            if overlap > min(prev.width, target.frame.width) * 0.4 { continue }
                            minX = (prev.maxX + minX) * 0.5 + 0.5
                        }
                    }
                    if index + 1 < sortedTargets.count {
                        let next = sortedTargets[index + 1].frame
                        if maxX > next.minX {
                            let overlap = maxX - next.minX
                            if overlap > min(next.width, target.frame.width) * 0.4 { continue }
                            maxX = (maxX + next.minX) * 0.5 - 0.5
                        }
                    }
                    guard maxX - minX >= 4 else { continue }

                    let rawCrop = CGRect(
                        x: (minX - display.frame.minX) * batch.scale,
                        y: (target.frame.minY - display.frame.minY) * batch.scale,
                        width: (maxX - minX) * batch.scale,
                        height: target.frame.height * batch.scale
                    ).integral
                    let clamped = rawCrop.intersection(imageBounds)
                    guard !clamped.isNull, clamped.width >= 3, clamped.height >= 3,
                          let cropped = stripImage.cropping(to: clamped),
                          let trimmed = trimTransparentPadding(from: cropped, scale: batch.scale) else {
                        continue
                    }
                    results.append(CapturedGlyph(
                        bundleIdentifier: target.bundleIdentifier,
                        cgImage: trimmed.cgImage,
                        logicalSize: trimmed.logicalSize
                    ))
                }
            }
            return results
        } catch {
            return []
        }
    }

    /// Crops outer transparent margin off-main-thread so real menu-bar glyphs sit centered cleanly.
    private nonisolated static func trimTransparentPadding(
        from cgImage: CGImage,
        scale: CGFloat
    ) -> (cgImage: CGImage, logicalSize: CGSize)? {
        let width = cgImage.width
        let height = cgImage.height
        guard width >= 2, height >= 2 else { return nil }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        var inkPixels = 0

        for y in 0..<height {
            let rowStart = y * bytesPerRow
            for x in 0..<width {
                if pixels[rowStart + x * 4 + 3] >= 8 {
                    inkPixels += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard inkPixels >= max(16, width * height / 120),
              maxX >= minX, maxY >= minY,
              (maxX - minX + 1) >= 3, (maxY - minY + 1) >= 3 else {
            return nil
        }

        let paddedMinX = max(0, minX - 1)
        let paddedMinY = max(0, minY - 1)
        let paddedMaxX = min(width - 1, maxX + 1)
        let paddedMaxY = min(height - 1, maxY + 1)
        let tightRect = CGRect(
            x: paddedMinX,
            y: paddedMinY,
            width: paddedMaxX - paddedMinX + 1,
            height: paddedMaxY - paddedMinY + 1
        )
        let finalImage = cgImage.cropping(to: tightRect) ?? cgImage
        let logicalSize = CGSize(
            width: CGFloat(finalImage.width) / scale,
            height: CGFloat(finalImage.height) / scale
        )
        return (finalImage, logicalSize)
    }

    // MARK: - Nonisolated Concurrent AX Helpers

    private nonisolated static func probeConcurrently(_ candidates: [AppCandidate]) -> [DiscoveredMenuBarApp] {
        let count = candidates.count
        let buffer = LockedResults(count: count)

        DispatchQueue.concurrentPerform(iterations: count) { index in
            let res = probe(candidates[index], timeout: fastTimeout)
            buffer.set(index, res)
        }

        let firstPass = buffer.snapshot()
        let timedOutIndices = firstPass.indices.filter {
            if case .timedOut = firstPass[$0] { return true }
            return false
        }
        if !timedOutIndices.isEmpty {
            DispatchQueue.concurrentPerform(iterations: timedOutIndices.count) { pos in
                let index = timedOutIndices[pos]
                let res = probe(candidates[index], timeout: retryTimeout)
                buffer.set(index, res)
            }
        }

        let results = buffer.snapshot()
        var byBundle: [String: DiscoveredMenuBarApp] = [:]
        var orderedBundles: [String] = []
        for result in results {
            guard case .found(let item) = result else { continue }
            if let existing = byBundle[item.bundleIdentifier] {
                // Keep whichever instance reports the rightmost (most visible) frame.
                let existingX = existing.frame?.midX ?? -.greatestFiniteMagnitude
                let candidateX = item.frame?.midX ?? -.greatestFiniteMagnitude
                if candidateX > existingX {
                    byBundle[item.bundleIdentifier] = item
                }
            } else {
                orderedBundles.append(item.bundleIdentifier)
                byBundle[item.bundleIdentifier] = item
            }
        }
        return orderedBundles.compactMap { byBundle[$0] }
    }

    private nonisolated static func probe(_ candidate: AppCandidate, timeout: Float) -> ProbeResult {
        let appElement = AXUIElementCreateApplication(candidate.pid)
        AXUIElementSetMessagingTimeout(appElement, timeout)

        var barValue: CFTypeRef?
        let barError = AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &barValue)
        if barError == .cannotComplete { return .timedOut }
        guard barError == .success, let bar = barValue, CFGetTypeID(bar) == AXUIElementGetTypeID() else {
            return .none
        }

        var childrenValue: CFTypeRef?
        let barElement = unsafeDowncast(bar, to: AXUIElement.self)
        let childrenError = AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &childrenValue)
        if childrenError == .cannotComplete { return .timedOut }
        guard childrenError == .success,
              let children = childrenValue as? [AXUIElement],
              !children.isEmpty else {
            return .none
        }

        var rightmostFrame: CGRect?
        for child in children {
            if let frame = copyFrame(child), frame.width > 1, frame.height > 1 {
                if let current = rightmostFrame {
                    if frame.midX > current.midX { rightmostFrame = frame }
                } else {
                    rightmostFrame = frame
                }
            }
        }

        return .found(DiscoveredMenuBarApp(
            bundleIdentifier: candidate.bundleIdentifier,
            pid: candidate.pid,
            ownerName: candidate.ownerName,
            frame: rightmostFrame,
            runsOutsideApplicationsFolder: candidate.runsOutsideApplicationsFolder
        ))
    }

    private nonisolated static func firstExtrasItem(pid: pid_t, timeout: Float) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, timeout)
        var barValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &barValue) == .success,
              let bar = barValue,
              CFGetTypeID(bar) == AXUIElementGetTypeID() else {
            return nil
        }
        let barElement = unsafeDowncast(bar, to: AXUIElement.self)
        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &childrenValue) == .success,
              let children = childrenValue as? [AXUIElement],
              !children.isEmpty else {
            return nil
        }
        return children.first { child in
            if let frame = copyFrame(child), frame.width > 1, frame.height > 1 { return true }
            return false
        } ?? children.first
    }

    private nonisolated static func copyActions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success,
              let list = names as? [String] else {
            return []
        }
        return list
    }

    private nonisolated static func copyFrame(_ element: AXUIElement) -> CGRect? {
        var rawPos: CFTypeRef?
        var rawSize: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &rawPos) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &rawSize) == .success,
              let posVal = rawPos, let sizeVal = rawSize,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posVal, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(sizeVal, to: AXValue.self), .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }
}
