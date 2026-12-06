import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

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

/// Hashable wrapper so AXUIElement can be de-duplicated with CFEqual / CFHash.
private struct AXElementBox: Hashable {
    let element: AXUIElement

    static func == (lhs: AXElementBox, rhs: AXElementBox) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}

/// Intermediate scan hit before conversion to TuckedMenuBarItem.
private struct ScannedMenuBarHit {
    let element: AXUIElement?
    let role: String
    let subrole: String?
    let title: String?
    let description: String?
    let help: String?
    let identifier: String?
    let actions: [String]
    let frame: CGRect?
    let sourcePID: pid_t
    let sourceBundleID: String?

    var isActionable: Bool {
        actions.contains(kAXPressAction) || actions.contains(kAXShowMenuAction)
    }

    var hasUsableFrame: Bool {
        guard let frame else { return false }
        return frame.width > 1 && frame.height > 1
    }

    /// Folded menu bar items may report nil / zero frames while still being real items.
    var isPlaceholderCandidate: Bool {
        guard !hasUsableFrame else { return false }
        if sourceBundleID == "com.apple.MenuBarAgent" || sourceBundleID == "com.apple.controlcenter" {
            return true
        }
        return role == kAXMenuBarItemRole || role == "AXMenuExtra"
    }
}

enum MenuBarItemZone {
    case visible
    case folded
    case offscreen
}

enum MenuBarScanScope {
    case hiddenOnly
    case allInBand
}

struct MenuBarScan {
    let items: [TuckedMenuBarItem]
    let overflowIndicator: AXUIElement?
    let overflowFrame: CGRect?
    let isOverflowExpanded: Bool
}

struct OverflowIndicator {
    let element: AXUIElement
    let frame: CGRect
    let isExpanded: Bool
}

@MainActor
final class MenuBarItemService {
    static let shared = MenuBarItemService()

    private init() {}

    static func appKitToTopLeft(_ rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let topLeftY = primaryHeight - rect.maxY
        return CGRect(x: rect.minX, y: topLeftY, width: rect.width, height: rect.height)
    }

    /// How far left of the visible screen we still treat as this screen's overflowed menu bar.
    private func overflowLeftBound(for screenBounds: CGRect) -> CGFloat {
        screenBounds.minX - 3000
    }

    private func isMenuBarBandFrame(_ frame: CGRect, screenBounds: CGRect) -> Bool {
        !frame.isNull
            && !frame.isInfinite
            && frame.width > 1
            && frame.height > 1
            && frame.minY >= screenBounds.minY - 20
            && frame.minY <= screenBounds.minY + 60
            && frame.midX >= overflowLeftBound(for: screenBounds)
            && frame.midX <= screenBounds.maxX + 160
    }

    /// Every item at or left of this x belongs to the floating bar: BarTuck's own boundary
    /// plus the system overflow chevron, which is exactly where macOS parks folded items.
    private func hiddenLimitX(
        boundaryTopLeftX: CGFloat,
        overflowFrame: CGRect?,
        notchBand: ClosedRange<CGFloat>?,
        screenBounds: CGRect
    ) -> CGFloat {
        var limit = boundaryTopLeftX
        // The toggle has no window of its own right after launch; without a measurable
        // boundary, everything left of the visible section counts as hidden.
        if limit <= 1, let notchBand {
            limit = notchBand.upperBound
        }
        guard let overflowFrame,
              overflowFrame.width > 1,
              overflowFrame.midX > screenBounds.minX + 80 else {
            return limit
        }
        return max(limit, overflowFrame.maxX + 2)
    }

    private func hiddenZone(
        for frame: CGRect,
        limitX: CGFloat,
        notchBand: ClosedRange<CGFloat>?,
        screenBounds: CGRect
    ) -> MenuBarItemZone {
        guard isMenuBarBandFrame(frame, screenBounds: screenBounds) else { return .visible }

        // The band left of the notch is where macOS re-draws folded icons while the overflow
        // list is open, so a parked slot there is still a tucked item, not a visible one.
        if let notchBand, frame.minX < notchBand.upperBound, frame.maxX > notchBand.lowerBound {
            return .folded
        }
        guard frame.midX < limitX else { return .visible }
        return frame.maxX < screenBounds.minX + 2 ? .offscreen : .folded
    }

    private let menuBarAgentBundleID = "com.apple.MenuBarAgent"
    private let controlCenterBundleID = "com.apple.controlcenter"
    private let overflowIndicatorIdentifier = "menu-bar-overflow-indicator"
    private let expandedOverflowIndicatorIdentifier = "menu-bar-overflow-indicator-expanded"

    // MARK: - Status item size catalog

    /// Folded MenuBarAgent nodes carry no title and no owner; the only stable signal left
    /// is the slot size. Each app's own AXExtrasMenuBar reports that size whenever macOS
    /// keeps the item materialized, so remember the size per bundle and reuse it later.
    private struct StatusSignature: Codable {
        var width: Double
        var height: Double
    }

    private static let signatureCatalogKey = "BarTuckStatusItemSizeCatalog"
    private var signatureCatalog: [String: [StatusSignature]] = [:]
    private var isCatalogLoaded = false

    private func loadSignatureCatalog() {
        guard !isCatalogLoaded else { return }
        isCatalogLoaded = true
        guard let data = UserDefaults.standard.data(forKey: Self.signatureCatalogKey),
              let decoded = try? JSONDecoder().decode([String: [StatusSignature]].self, from: data) else {
            return
        }
        signatureCatalog = decoded
    }

    private func recordSignature(bundle: String, frame: CGRect) {
        loadSignatureCatalog()
        guard frame.width > 1, frame.height > 1 else { return }
        let signature = StatusSignature(
            width: (frame.width * 2).rounded() / 2,
            height: (frame.height * 2).rounded() / 2
        )
        var list = signatureCatalog[bundle] ?? []
        guard !list.contains(where: {
            abs($0.width - signature.width) < 0.6 && abs($0.height - signature.height) < 0.6
        }) else { return }
        list.append(signature)
        if list.count > 4 { list.removeFirst(list.count - 4) }
        signatureCatalog[bundle] = list
        if let data = try? JSONEncoder().encode(signatureCatalog) {
            UserDefaults.standard.set(data, forKey: Self.signatureCatalogKey)
        }
    }

    /// Resolves an ownerless folded node by matching its slot size against known apps.
    private func ownerBySignature(
        frame: CGRect?,
        runningApps: [NSRunningApplication],
        excluding excludedBundles: Set<String> = []
    ) -> NSRunningApplication? {
        loadSignatureCatalog()
        guard let frame, frame.width > 1, frame.height > 1 else { return nil }
        let candidates = runningApps.filter { app in
            guard app.activationPolicy != .prohibited,
                  app.processIdentifier > 0,
                  let bundle = app.bundleIdentifier,
                  bundle != menuBarAgentBundleID,
                  bundle != controlCenterBundleID,
                  bundle != Bundle.main.bundleIdentifier,
                  !excludedBundles.contains(bundle) else { return false }
            guard let signatures = signatureCatalog[bundle] else { return false }
            return signatures.contains {
                abs($0.width - frame.width) <= 2 && abs($0.height - frame.height) <= 2
            }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private let targetRoles: Set<String> = [
        kAXMenuBarItemRole,
        "AXMenuExtra",
        kAXButtonRole
    ]
    private let ignoredRoles: Set<String> = [kAXMenuRole]
    private let ignoredSubroles: Set<String> = [
        kAXCloseButtonSubrole,
        kAXMinimizeButtonSubrole,
        kAXZoomButtonSubrole,
        kAXFullScreenButtonSubrole
    ]

    private func isOverflowChevron(description: String, title: String?, frame: CGRect?, screenBounds: CGRect) -> Bool {
        if description.contains("隐藏菜单栏")
            || description.contains("显示隐藏的菜单栏")
            || description.localizedCaseInsensitiveContains("hidden menu bar")
            || description.localizedCaseInsensitiveContains("show hidden menu bar") {
            return true
        }
        guard let frame, frame.width > 1, frame.height > 1 else { return false }
        // The on-screen overflow control sits at the visible left edge; do not use this
        // heuristic on already-folded icons further left off-screen.
        return title == nil
            && frame.width <= 22
            && frame.maxX > screenBounds.minX
            && frame.midX < screenBounds.minX + 36
    }

    private func isOverflowControl(
        identifier: String?,
        description: String,
        title: String?,
        frame: CGRect?,
        screenBounds: CGRect
    ) -> Bool {
        if let identifier {
            if identifier == overflowIndicatorIdentifier
                || identifier == expandedOverflowIndicatorIdentifier
                || identifier.hasPrefix("menu-bar-overflow-indicator") {
                return true
            }
        }
        return isOverflowChevron(description: description, title: title, frame: frame, screenBounds: screenBounds)
    }

    /// Two collectors report the same physical item with the same frame; two *different*
    /// items merely parked in the same strip can overlap slightly, so the match has to be
    /// nearly exact rather than a loose area overlap.
    private func framesOverlapClosely(_ a: CGRect, _ b: CGRect) -> Bool {
        guard a.width > 1, a.height > 1, b.width > 1, b.height > 1 else { return false }
        return abs(a.minX - b.minX) < 4
            && abs(a.midY - b.midY) < 4
            && abs(a.width - b.width) < 5
            && abs(a.height - b.height) < 5
    }

    private func isDuplicateHit(_ existing: ScannedMenuBarHit, _ candidate: ScannedMenuBarHit) -> Bool {
        if let left = existing.element, let right = candidate.element, CFEqual(left, right) {
            return true
        }

        let existingTitle = (existing.title ?? existing.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateTitle = (candidate.title ?? candidate.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sameTitle = !existingTitle.isEmpty && existingTitle == candidateTitle
        let sameIdentifier: Bool = {
            guard let a = existing.identifier, let b = candidate.identifier, !a.isEmpty else { return false }
            return a == b
        }()

        if let ef = existing.frame, let cf = candidate.frame, ef.width > 1, ef.height > 1, cf.width > 1, cf.height > 1 {
            if framesOverlapClosely(ef, cf) {
                if existing.sourcePID == candidate.sourcePID { return true }
                if sameTitle || sameIdentifier { return true }
                // Cross-source: MenuBarAgent vs owning app vs CGWindow often share the painted rect.
                if abs(ef.midX - cf.midX) < 6 && abs(ef.width - cf.width) < 10 {
                    return true
                }
            }
        }

        if sameTitle || sameIdentifier {
            if existing.sourcePID == candidate.sourcePID { return true }
            // Same owner identity with a missing frame on one side (folded placeholder).
            if (!existing.hasUsableFrame || !candidate.hasUsableFrame),
               existing.sourceBundleID != nil,
               existing.sourceBundleID == candidate.sourceBundleID {
                return true
            }
        }

        return false
    }

    private func preferHit(_ existing: ScannedMenuBarHit, _ candidate: ScannedMenuBarHit) -> ScannedMenuBarHit {
        // Prefer actionable AX-backed hits with a usable frame and a resolved owner bundle.
        func score(_ hit: ScannedMenuBarHit) -> Int {
            var value = 0
            if hit.element != nil { value += 4 }
            if hit.isActionable { value += 3 }
            if hit.hasUsableFrame { value += 2 }
            if hit.sourceBundleID != nil && hit.sourceBundleID != menuBarAgentBundleID { value += 2 }
            if hit.title != nil { value += 1 }
            if hit.identifier != nil { value += 1 }
            return value
        }
        return score(candidate) > score(existing) ? candidate : existing
    }

    private func appendUniqueHit(_ hit: ScannedMenuBarHit, into hits: inout [ScannedMenuBarHit]) {
        if let index = hits.firstIndex(where: { isDuplicateHit($0, hit) }) {
            hits[index] = preferHit(hits[index], hit)
            return
        }
        hits.append(hit)
    }

    // MARK: - Public scan

    /// Collects the menu bar items that are hidden from the user — either pushed off the
    /// screen by BarTuck or folded away by macOS behind the overflow chevron / notch.
    func scanTuckedItems(
        boundaryTopLeftX: CGFloat,
        screenBounds: CGRect,
        notchBand: ClosedRange<CGFloat>? = nil,
        scope: MenuBarScanScope = .hiddenOnly,
        preHideCapture: Bool = false
    ) -> MenuBarScan {
        guard AXIsProcessTrusted() else {
            return MenuBarScan(items: [], overflowIndicator: nil, overflowFrame: nil, isOverflowExpanded: false)
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let runningApps = NSWorkspace.shared.runningApplications
        let appsByPID = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.processIdentifier, $0) })

        var hits: [ScannedMenuBarHit] = []
        var visited = Set<AXElementBox>()

        // 1) Each app's own AXExtrasMenuBar: authoritative owner, title and slot size.
        //    Collected first so it wins the merge against anonymous MenuBarAgent shells.
        collectAppExtrasHits(
            ownPID: ownPID,
            screenBounds: screenBounds,
            runningApps: runningApps,
            visited: &visited,
            into: &hits
        )

        // 2) MenuBarAgent: AXWindows + AXExtrasMenuBar with deep shell penetration (macOS 26/27).
        //    Kept aside first: only this source reports the frames that are really painted,
        //    so it decides which app-reported status items are visible right now.
        var agentHits: [ScannedMenuBarHit] = []
        var agentVisited = Set<AXElementBox>()
        collectMenuBarAgentHits(
            screenBounds: screenBounds,
            runningApps: runningApps,
            visited: &agentVisited,
            into: &agentHits
        )

        // 3) CGWindowList layer-25 fallback for status windows AX missed.
        collectWindowListHits(
            ownPID: ownPID,
            screenBounds: screenBounds,
            appsByPID: appsByPID,
            into: &hits
        )

        for hit in agentHits {
            appendUniqueHit(hit, into: &hits)
        }

        let overflow = hits.first { hit in
            guard hit.hasUsableFrame else { return false }
            return isOverflowControl(
                identifier: hit.identifier,
                description: hit.description ?? "",
                title: hit.title,
                frame: hit.frame,
                screenBounds: screenBounds
            )
        }
        let overflowFrame = overflow?.frame
        let isOverflowExpanded = (overflow?.identifier ?? "").hasPrefix(expandedOverflowIndicatorIdentifier)
        let limitX = hiddenLimitX(
            boundaryTopLeftX: boundaryTopLeftX,
            overflowFrame: overflowFrame,
            notchBand: notchBand,
            screenBounds: screenBounds
        )

        // Only slots on the visible side of the overflow chevron count as painted. A status
        // item macOS parked in the app-menu area (overflow list open) or inside the notch
        // band reports a frame too, but nothing of it is really drawn there.
        let visibleSideX: CGFloat = {
            if let overflowFrame, overflowFrame.width > 1 { return overflowFrame.maxX }
            if !preHideCapture, boundaryTopLeftX > 1, boundaryTopLeftX < screenBounds.maxX - 4 {
                return boundaryTopLeftX
            }
            if let notchBand { return notchBand.upperBound }
            if let menuEnd = frontMenuEndX() { return menuEnd + 8 }
            return screenBounds.minX
        }()
        let paintedFrames: [CGRect] = agentHits.compactMap { hit in
            guard let frame = hit.frame,
                  isMenuBarBandFrame(frame, screenBounds: screenBounds),
                  frame.minX >= visibleSideX - 1,
                  !isOverflowControl(
                      identifier: hit.identifier,
                      description: hit.description ?? "",
                      title: hit.title,
                      frame: frame,
                      screenBounds: screenBounds
                  ) else { return nil }
            return frame
        }

        func paintedSlot(for frame: CGRect) -> CGRect? {
            paintedFrames.first {
                abs($0.minX - frame.minX) < 6 && abs($0.width - frame.width) < 3
            }
        }

        func zone(for hit: ScannedMenuBarHit) -> MenuBarItemZone? {
            if isOverflowControl(
                identifier: hit.identifier,
                description: hit.description ?? "",
                title: hit.title,
                frame: hit.frame,
                screenBounds: screenBounds
            ) {
                return nil
            }

            let isHostSource = hit.sourceBundleID == menuBarAgentBundleID
                || hit.sourceBundleID == controlCenterBundleID
            let captureLeftEdge = max(
                overflowFrame?.maxX ?? screenBounds.minX,
                notchBand?.upperBound ?? screenBounds.minX
            )
            let effectiveFrame: CGRect? = {
                guard let frame = hit.frame else { return nil }
                if isHostSource { return frame }
                return paintedSlot(for: frame)
            }()

            if !isHostSource, hit.frame != nil, effectiveFrame == nil {
                // An app-reported status item with no matching painted slot is folded away.
                return .folded
            }
            if preHideCapture, let frame = effectiveFrame,
               frame.midX >= captureLeftEdge,
               frame.midX < boundaryTopLeftX {
                // These icons are still painted now and will be pushed off-screen by the
                // spacer. Capture their real pixels before macOS removes their AX nodes.
                return .offscreen
            }
            if let frame = effectiveFrame, isMenuBarBandFrame(frame, screenBounds: screenBounds) {
                return hiddenZone(for: frame, limitX: limitX, notchBand: notchBand, screenBounds: screenBounds)
            }
            if hit.isPlaceholderCandidate { return .folded }
            return nil
        }

        let classified: [(hit: ScannedMenuBarHit, zone: MenuBarItemZone)] = hits.compactMap { hit in
            guard let zone = zone(for: hit) else { return nil }
            if scope == .hiddenOnly && zone == .visible { return nil }
            return (hit, zone)
        }

        // Apps whose status item is painted right now can never be the owner of an anonymous
        // folded slot. Without this, several apps sharing one slot size (24x24 ChatGPT vs
        // ArcZip, 34x24 Cursor vs FloShot) would make the signature match ambiguous and the
        // folded icon would silently vanish.
        let visibleBundles = Set(classified.compactMap { entry -> String? in
            // `.offscreen` is the launch/pre-hide state of an icon that is painted right now
            // and will be pushed away by the spacer, so it is visible too.
            guard entry.zone == .visible || entry.zone == .offscreen else { return nil }
            guard let bundle = entry.hit.sourceBundleID,
                  bundle != menuBarAgentBundleID,
                  bundle != controlCenterBundleID else { return nil }
            return bundle
        })

        let items: [TuckedMenuBarItem] = classified.compactMap { entry in
            makeTuckedItem(
                from: entry.hit,
                zone: entry.zone,
                ownPID: ownPID,
                runningApps: runningApps,
                appsByPID: appsByPID,
                visibleBundles: visibleBundles,
                screenBounds: screenBounds
            )
        }

        var dedupedItems = deduplicateByOwner(items)
        if scope == .allInBand {
            dedupedItems = mergeRememberedItems(
                into: dedupedItems,
                visibleBundles: visibleBundles,
                runningApps: runningApps,
                appsByPID: appsByPID,
                screenBounds: screenBounds
            )
        }

        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            Self.debugDump("visible-bundles", visibleBundles.sorted())
            Self.debugDump("painted", paintedFrames.map { "\(Int($0.minX)),\(Int($0.width))x\(Int($0.height))" })
            Self.debugDump("raw-hits", hits.map { hit in
                let frameText = hit.frame.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "nil"
                let painted = hit.frame.map { paintedSlot(for: $0) != nil } ?? false
                return "role=\(hit.role) title=\(hit.title ?? "-") desc=\(hit.description ?? "-") id=\(hit.identifier ?? "-") frame=\(frameText) painted=\(painted) src=\(hit.sourcePID)/\(hit.sourceBundleID ?? "-")"
            })
            Self.debugDump("scan-items", dedupedItems.map { item in
                "pid=\(item.pid) bundle=\(item.bundleIdentifier ?? "-") app=\(item.appName) title=\(item.title) folded=\(item.isSystemFolded) frame=\(Int(item.frame.minX)),\(Int(item.frame.minY)) \(Int(item.frame.width))x\(Int(item.frame.height))"
            })
        }

        return MenuBarScan(
            items: dedupedItems.sorted { lhs, rhs in
                let lx = sortX(for: lhs.frame)
                let rx = sortX(for: rhs.frame)
                if lx != rx { return lx < rx }
                return lhs.title < rhs.title
            },
            overflowIndicator: overflow?.element,
            overflowFrame: overflowFrame,
            isOverflowExpanded: isOverflowExpanded
        )
    }

    /// One status item per slot: an app's own AXExtrasMenuBar entry and the anonymous
    /// MenuBarAgent shell describe the same slot, so only the better-labelled one survives,
    /// while distinct non-overlapping visible slots of the same app remain separate.
    private func deduplicateByOwner(_ items: [TuckedMenuBarItem]) -> [TuckedMenuBarItem] {
        var merged: [TuckedMenuBarItem] = []
        for item in items {
            guard let bundle = item.bundleIdentifier, !bundle.isEmpty else {
                merged.append(item)
                continue
            }
            let sameSlot = merged.firstIndex { existing in
                guard existing.bundleIdentifier == bundle else { return false }
                if existing.isSystemFolded || item.isSystemFolded {
                    return abs(existing.frame.width - item.frame.width) <= 2
                        && abs(existing.frame.height - item.frame.height) <= 2
                }
                return framesOverlapClosely(existing.frame, item.frame)
            }
            guard let index = sameSlot else {
                merged.append(item)
                continue
            }
            let existing = merged[index]
            if existing.isSystemFolded && !item.isSystemFolded {
                merged[index] = item
            } else if existing.isSystemFolded == item.isSystemFolded,
                      isGenericItemTitle(existing.title),
                      !isGenericItemTitle(item.title) {
                merged[index] = item
            }
        }

        // Folded icons are rendered into a composite host group, so one physical icon can be
        // reported twice: once by its owner and once as an anonymous shell of the same slot.
        // An anonymous entry that shares an owner entry's exact slot is that same icon.
        let ownedFoldedSlots = merged.filter { $0.bundleIdentifier != nil && $0.isSystemFolded }
        return merged.filter { item in
            guard item.bundleIdentifier == nil, item.isSystemFolded else { return true }
            return !ownedFoldedSlots.contains {
                abs($0.frame.width - item.frame.width) <= 1
                    && abs($0.frame.height - item.frame.height) <= 1
            }
        }
    }

    // MARK: - Remembered tucked set

    /// macOS only materializes a subset of the folded status items in the AX tree at any
    /// given launch (Cursor and QQ音乐 often vanish completely). Remember what was really
    /// seen last time and restore the missing slots for apps that are still running.
    private struct HistoryEntry: Codable {
        var bundle: String
        var title: String
        var width: Double
        var height: Double
        var misses: Int
    }

    private static let historyKey = "BarTuckTuckedHistory"

    private func loadHistory() -> [HistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: Self.historyKey),
              let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveHistory(_ entries: [HistoryEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: Self.historyKey)
    }

    private func mergeRememberedItems(
        into items: [TuckedMenuBarItem],
        visibleBundles: Set<String>,
        runningApps: [NSRunningApplication],
        appsByPID: [pid_t: NSRunningApplication],
        screenBounds: CGRect
    ) -> [TuckedMenuBarItem] {
        // Only folded items are remembered: a visible status item is macOS's own business and
        // must never be resurrected as a tucked tile.
        let present = Set(items.filter { $0.isSystemFolded }.compactMap { $0.bundleIdentifier })
        var history = loadHistory()

        // Bootstrap: the size catalog already knows which non-Apple bundles own a status
        // item, so the very first launch can fill the slots this scan could not see.
        loadSignatureCatalog()
        for (bundle, signatures) in signatureCatalog
        where !bundle.hasPrefix("com.apple.")
            && !history.contains(where: { $0.bundle == bundle })
            && !visibleBundles.contains(bundle)
            && bundle != Bundle.main.bundleIdentifier {
            guard let signature = signatures.max(by: { $0.width < $1.width }) else { continue }
            history.append(HistoryEntry(
                bundle: bundle,
                title: "",
                width: signature.width,
                height: signature.height,
                misses: 0
            ))
        }

        var result = items

        var offset: CGFloat = 0
        for index in history.indices {
            let entry = history[index]
            guard !present.contains(entry.bundle),
                  !visibleBundles.contains(entry.bundle),
                  entry.bundle != Bundle.main.bundleIdentifier,
                  let app = runningApps.first(where: { $0.bundleIdentifier == entry.bundle }),
                  !app.isTerminated else { continue }

            history[index].misses = 0
            // Park the placeholder far right of the screen: it must stay out of the menu bar
            // band so nothing gets cropped there, and it sorts after the real slots.
            let frame = CGRect(
                x: screenBounds.maxX + 400 + offset,
                y: screenBounds.minY + 4,
                width: max(16, entry.width),
                height: max(16, entry.height)
            )
            offset += entry.width + 8
            result.append(TuckedMenuBarItem(
                id: "remembered-\(entry.bundle)-\(Int(entry.width))x\(Int(entry.height))",
                pid: app.processIdentifier,
                appName: app.localizedName ?? entry.bundle,
                bundleIdentifier: entry.bundle,
                title: entry.title.isEmpty ? (app.localizedName ?? entry.bundle) : entry.title,
                frame: frame,
                appIcon: app.icon,
                capturedImage: nil,
                axElement: nil,
                isSystemFolded: true
            ))
        }

        // Refresh the memory: seen entries reset their miss counter, unseen ones age out.
        var updated: [HistoryEntry] = []
        var indexByBundle = [String: Int]()
        for item in result where item.isSystemFolded {
            guard let bundle = item.bundleIdentifier else { continue }
            let entry = HistoryEntry(
                bundle: bundle,
                title: item.title,
                width: Double(item.frame.width.rounded()),
                height: Double(item.frame.height.rounded()),
                misses: 0
            )
            if let index = indexByBundle[bundle] {
                if updated[index].title.isEmpty { updated[index].title = entry.title }
            } else {
                indexByBundle[bundle] = updated.count
                updated.append(entry)
            }
        }
        for entry in history where indexByBundle[entry.bundle] == nil {
            var aged = entry
            aged.misses += 1
            if aged.misses <= 5 { updated.append(aged) }
        }
        // Keep only apps that are still around.
        updated = updated.filter { entry in
            runningApps.contains { $0.bundleIdentifier == entry.bundle }
        }
        saveHistory(updated)

        return result
    }

    private func isGenericItemTitle(_ title: String) -> Bool {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return true }
        return ["菜单栏图标", "favorite", "star", "status item"].contains(normalized)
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

    private func collectAppExtrasHits(
        ownPID: pid_t,
        screenBounds: CGRect,
        runningApps: [NSRunningApplication],
        visited: inout Set<AXElementBox>,
        into hits: inout [ScannedMenuBarHit]
    ) {
        for app in runningApps {
            let pid = app.processIdentifier
            guard pid != ownPID, pid > 0, app.activationPolicy != .prohibited else { continue }
            if app.bundleIdentifier == menuBarAgentBundleID { continue }

            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)
            guard let extrasBar = copyElement(appElement, attribute: "AXExtrasMenuBar") else { continue }

            var appHits: [ScannedMenuBarHit] = []
            traverse(
                element: extrasBar,
                depth: 0,
                maxDepth: 10,
                sourcePID: pid,
                sourceBundleID: app.bundleIdentifier,
                visited: &visited,
                results: &appHits
            )
            for hit in appHits {
                if let frame = hit.frame {
                    // Learn the slot size even when the item currently sits outside the band.
                    if let bundle = app.bundleIdentifier {
                        recordSignature(bundle: bundle, frame: frame)
                    }
                    guard isMenuBarBandFrame(frame, screenBounds: screenBounds) else { continue }
                } else {
                    guard hit.isPlaceholderCandidate else { continue }
                }
                appendUniqueHit(hit, into: &hits)
            }
        }
    }

    private func collectWindowListHits(
        ownPID: pid_t,
        screenBounds: CGRect,
        appsByPID: [pid_t: NSRunningApplication],
        into hits: inout [ScannedMenuBarHit]
    ) {
        guard let windowList = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        for info in windowList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 25,
                  let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber else {
                continue
            }
            let pid = pid_t(pidNumber.int32Value)
            guard pid != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict),
                  frame.width > 1,
                  frame.width < 300,
                  frame.height >= 12,
                  frame.height <= 60,
                  isMenuBarBandFrame(frame, screenBounds: screenBounds) else {
                continue
            }

            let app = appsByPID[pid]
            let ownerName = (info[kCGWindowOwnerName as String] as? String)
                ?? app?.localizedName
                ?? app?.bundleIdentifier
            let windowTitle = (info[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (windowTitle?.isEmpty == false ? windowTitle : nil) ?? ownerName
            let hit = ScannedMenuBarHit(
                element: nil,
                role: "CGWindow",
                subrole: nil,
                title: title,
                description: ownerName,
                help: nil,
                identifier: nil,
                actions: [],
                frame: frame,
                sourcePID: pid,
                sourceBundleID: app?.bundleIdentifier
            )
            appendUniqueHit(hit, into: &hits)
        }
    }

    private func sortX(for frame: CGRect) -> CGFloat {
        if frame.width <= 1 || frame.height <= 1 {
            return .greatestFiniteMagnitude
        }
        return frame.minX
    }

    private func makeTuckedItem(
        from hit: ScannedMenuBarHit,
        zone: MenuBarItemZone,
        ownPID: pid_t,
        runningApps: [NSRunningApplication],
        appsByPID: [pid_t: NSRunningApplication],
        visibleBundles: Set<String> = [],
        screenBounds: CGRect
    ) -> TuckedMenuBarItem? {
        if isOverflowControl(
            identifier: hit.identifier,
            description: hit.description ?? "",
            title: hit.title,
            frame: hit.frame,
            screenBounds: screenBounds
        ) {
            return nil
        }

        let owner = resolveOwnerApp(
            title: hit.title,
            description: hit.description,
            help: hit.help,
            identifier: hit.identifier,
            sourcePID: hit.sourcePID,
            sourceBundleID: hit.sourceBundleID,
            runningApps: runningApps,
            appsByPID: appsByPID
        )
        // MenuBarAgent merely hosts the item; it is never the owning app, and using it as
        // the label turns folded icons into "MenuBarAgent · <title>" tiles.
        let ownerApp = owner?.bundleIdentifier == menuBarAgentBundleID ? nil : owner
        if hit.sourcePID == ownPID || ownerApp?.bundleIdentifier == Bundle.main.bundleIdentifier { return nil }

        // BarTuck's own toggle is hosted by MenuBarAgent too; it is the control that opens
        // this bar, not an item to list inside it.
        if hit.sourceBundleID == menuBarAgentBundleID,
           hit.description == "返回" || hit.description == "前进" {
            return nil
        }
        if hit.sourceBundleID == menuBarAgentBundleID || hit.sourceBundleID == controlCenterBundleID {
            let ownLabels = [hit.title, hit.description, hit.help, hit.identifier]
                .compactMap { $0 }
                .map { $0.lowercased() }
            if ownLabels.contains(where: { $0.contains("bartuck") }) {
                return nil
            }
        }

        let fallbackTitle = hit.title ?? hit.description ?? hit.help
        let isHost = hit.sourceBundleID == menuBarAgentBundleID || hit.sourceBundleID == controlCenterBundleID
        let isSystemMenuExtra = hit.identifier?.hasPrefix("com.apple.menuextra.") == true
        let isNowPlayingExtra = isNowPlaying(
            identifier: hit.identifier,
            title: fallbackTitle,
            description: hit.description
        )

        // Anonymous MenuBarAgent nodes lose every label once folded. Their slot size still
        // matches the owning app's status item, so fall back to that signature.
        let signatureOwner: NSRunningApplication? = {
            guard isHost, ownerApp == nil, !isSystemMenuExtra, fallbackTitle == nil else { return nil }
            return ownerBySignature(
                frame: hit.frame,
                runningApps: runningApps,
                excluding: visibleBundles
            )
        }()
        // System extras (now playing, …) when folded have no pixels or app icon to show, so
        // keep Now Playing while omitting other folded system extras.
        if isSystemMenuExtra, zone == .folded, !isNowPlayingExtra { return nil }

        // A host node with no label, no owner and no signature match is a ghost slot macOS
        // parks in the bar while re-laying it out; listing it only adds an empty tile.
        if isHost, ownerApp == nil, signatureOwner == nil, fallbackTitle == nil { return nil }

        let resolvedOwner = ownerApp ?? signatureOwner
        let pid = resolvedOwner?.processIdentifier ?? hit.sourcePID
        if pid == ownPID || resolvedOwner?.bundleIdentifier == Bundle.main.bundleIdentifier { return nil }

        let appName = resolvedOwner?.localizedName
            ?? resolvedOwner?.bundleIdentifier
            ?? (isHost ? (fallbackTitle?.isEmpty == false ? fallbackTitle! : "菜单栏图标") : appsByPID[hit.sourcePID]?.localizedName)
            ?? "菜单栏图标"
        let title: String = {
            if let text = fallbackTitle, !text.isEmpty { return text }
            if let name = resolvedOwner?.localizedName, !name.isEmpty { return name }
            return "菜单栏图标"
        }()
        let frame = hit.frame ?? .zero
        let idSeed = hit.identifier ?? "\(hit.role)|\(hit.description ?? "")|\(hit.help ?? "")|\(title)"
        let itemID = "\(pid)-\(Int(frame.minX.rounded()))-\(Int(frame.width.rounded()))-\(idSeed)"

        return TuckedMenuBarItem(
            id: itemID,
            pid: pid,
            appName: appName,
            bundleIdentifier: resolvedOwner?.bundleIdentifier ?? (isHost ? nil : hit.sourceBundleID),
            title: title,
            frame: frame,
            appIcon: resolvedOwner?.icon
                ?? (isHost ? nil : appsByPID[hit.sourcePID]?.icon),
            capturedImage: nil,
            axElement: hit.element,
            isSystemFolded: zone == .folded
        )
    }

    // MARK: - MenuBarAgent deep scan (user sample algorithm)

    private func collectMenuBarAgentHits(
        screenBounds: CGRect,
        runningApps: [NSRunningApplication],
        visited: inout Set<AXElementBox>,
        into hits: inout [ScannedMenuBarHit]
    ) {
        let agents = runningApps.filter {
            $0.bundleIdentifier == menuBarAgentBundleID || $0.bundleIdentifier == controlCenterBundleID
        }
        guard !agents.isEmpty else { return }

        for agent in agents {
            let appElement = AXUIElementCreateApplication(agent.processIdentifier)
            AXUIElementSetMessagingTimeout(appElement, 1.0)

            var agentHits: [ScannedMenuBarHit] = []

            if let windows = copyElements(appElement, attribute: kAXWindowsAttribute) {
                for window in windows {
                    traverse(
                        element: window,
                        depth: 0,
                        maxDepth: 10,
                        sourcePID: agent.processIdentifier,
                        sourceBundleID: agent.bundleIdentifier,
                        visited: &visited,
                        results: &agentHits
                    )
                }
            }

            if let extrasBar = copyElement(appElement, attribute: "AXExtrasMenuBar") {
                traverse(
                    element: extrasBar,
                    depth: 0,
                    maxDepth: 10,
                    sourcePID: agent.processIdentifier,
                    sourceBundleID: agent.bundleIdentifier,
                    visited: &visited,
                    results: &agentHits
                )
            }

            for hit in agentHits {
                if let frame = hit.frame {
                    guard isMenuBarBandFrame(frame, screenBounds: screenBounds) else { continue }
                } else {
                    guard hit.isPlaceholderCandidate else { continue }
                }
                appendUniqueHit(hit, into: &hits)
            }
        }
    }

    /// Returns whether this subtree contributed a real interactive item.
    @discardableResult
    private func traverse(
        element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        sourcePID: pid_t,
        sourceBundleID: String?,
        visited: inout Set<AXElementBox>,
        results: inout [ScannedMenuBarHit]
    ) -> Bool {
        guard depth <= maxDepth else { return false }

        let box = AXElementBox(element: element)
        guard visited.insert(box).inserted else { return false }

        let role = copyString(element, attribute: kAXRoleAttribute) ?? ""
        if ignoredRoles.contains(role) { return false }

        let subrole = copyString(element, attribute: kAXSubroleAttribute)
        if let subrole, ignoredSubroles.contains(subrole) { return false }

        let actions = copyActions(element)
        let isTargetRole = targetRoles.contains(role)
        let hasPressOrMenu = actions.contains(kAXPressAction) || actions.contains(kAXShowMenuAction)

        // Real interactive node: keep it and do not walk visual children.
        if isTargetRole && hasPressOrMenu {
            results.append(
                makeHit(
                    element: element,
                    role: role,
                    subrole: subrole,
                    actions: actions,
                    sourcePID: sourcePID,
                    sourceBundleID: sourceBundleID
                )
            )
            return true
        }

        // Penetrate shell containers (AXWindow / AXGroup / AXHostingView / inert outer AXMenuBarItem).
        var foundRealChild = false
        if let children = copyElements(element, attribute: kAXChildrenAttribute) {
            for child in children {
                if traverse(
                    element: child,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    sourcePID: sourcePID,
                    sourceBundleID: sourceBundleID,
                    visited: &visited,
                    results: &results
                ) {
                    foundRealChild = true
                }
            }
        }

        // Placeholder target roles with no actions and no interactive children (folded stubs).
        if isTargetRole && !foundRealChild {
            results.append(
                makeHit(
                    element: element,
                    role: role,
                    subrole: subrole,
                    actions: actions,
                    sourcePID: sourcePID,
                    sourceBundleID: sourceBundleID
                )
            )
            return true
        }

        return foundRealChild
    }

    private func makeHit(
        element: AXUIElement,
        role: String,
        subrole: String?,
        actions: [String],
        sourcePID: pid_t,
        sourceBundleID: String?
    ) -> ScannedMenuBarHit {
        ScannedMenuBarHit(
            element: element,
            role: role,
            subrole: subrole,
            title: copyString(element, attribute: kAXTitleAttribute),
            description: copyString(element, attribute: kAXDescriptionAttribute),
            help: copyString(element, attribute: kAXHelpAttribute),
            identifier: copyString(element, attribute: kAXIdentifierAttribute),
            actions: actions,
            frame: copyFrame(element),
            sourcePID: sourcePID,
            sourceBundleID: sourceBundleID
        )
    }

    // MARK: - Capture


/// ScreenCaptureKit requests can suspend indefinitely when the process has no screen
/// recording grant (no prompt is shown for command-line launches). A hard deadline keeps
/// the launch pipeline moving instead of stalling on a continuation that never resumes.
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

func withDeadline<T: Sendable>(_ milliseconds: Int, _ operation: @escaping @Sendable () async -> T?) async -> T? {
    let flag = DeadlineFlag()
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        let work = Task {
            let value = await operation()
            if flag.claim() { continuation.resume(returning: value) }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            if flag.claim() {
                work.cancel()
                continuation.resume(returning: nil)
            }
        }
    }
}

    func attachCapturedImages(
        to items: [TuckedMenuBarItem],
        on screen: NSScreen,
        menuBarHeight: CGFloat
    ) async -> [TuckedMenuBarItem] {
        guard CGPreflightScreenCaptureAccess(), !items.isEmpty else {
            logPermissions(stage: "attach")
            return items
        }
        let targetDisplayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let scale = max(1.0, screen.backingScaleFactor)
        let result = await withDeadline(1500) {
            await self.captureStripImages(
                to: items,
                targetDisplayID: targetDisplayID,
                scale: scale,
                menuBarHeight: menuBarHeight
            )
        }
        if result == nil {
            logPermissions(stage: "attach-timeout")
        }
        return result ?? items
    }

    func logPermissions(stage: String) {
        guard ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" else { return }
        Self.debugDump("permissions", [
            "stage=\(stage) ax=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess())"
        ])
    }

    private func captureStripImages(
        to items: [TuckedMenuBarItem],
        targetDisplayID: UInt32?,
        scale: CGFloat,
        menuBarHeight: CGFloat
    ) async -> [TuckedMenuBarItem]? {
        guard CGPreflightScreenCaptureAccess(), !items.isEmpty else { return items }

        let ownPID = ProcessInfo.processInfo.processIdentifier

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard let display = content.displays.first(where: { display in
                if let targetDisplayID {
                    return display.displayID == targetDisplayID
                }
                return true
            }) ?? content.displays.first else {
                return items
            }

            let stripHeight = max(24.0, min(60.0, menuBarHeight))
            let displayTopStrip = CGRect(
                x: display.frame.minX,
                y: display.frame.minY,
                width: display.frame.width,
                height: stripHeight + 20
            )
            let statusItemWindows = content.windows.filter {
                $0.windowLayer == 25
                    && $0.owningApplication?.processID != ownPID
                    && $0.frame.intersects(displayTopStrip)
            }
            let menubarLayer24Windows = content.windows.filter {
                $0.windowLayer == 24
                    && $0.owningApplication?.processID != ownPID
                    && $0.frame.height <= 64
                    && $0.frame.intersects(displayTopStrip)
            }
            let targetWindows = statusItemWindows + menubarLayer24Windows

            let filter: SCContentFilter
            if !targetWindows.isEmpty {
                filter = SCContentFilter(display: display, including: targetWindows)
            } else {
                let excludedWindows = content.windows.filter {
                    $0.owningApplication?.processID == ownPID && $0.windowLayer != 25
                }
                filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
            }

            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: 0, y: 0, width: CGFloat(display.width), height: stripHeight)
            config.width = max(1, Int((CGFloat(display.width) * scale).rounded()))
            config.height = max(1, Int((stripHeight * scale).rounded()))
            config.showsCursor = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let imageBounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
            var updated = items
            for index in updated.indices {
                let item = updated[index]
                // System-folded items have no pixels at their parked AX frame; the strip
                // there contains the overflow chevron/notch, not the item's icon. Keep the
                // owning app icon (or generic fallback) instead of cropping a fake image.
                if item.isSystemFolded { continue }
                guard item.frame.width > 1, item.frame.height > 1 else { continue }
                let rawCrop = CGRect(
                    x: (item.frame.minX - display.frame.minX) * scale,
                    y: (item.frame.minY - display.frame.minY) * scale,
                    width: item.frame.width * scale,
                    height: item.frame.height * scale
                ).integral
                let clampedCrop = rawCrop.intersection(imageBounds)
                guard !clampedCrop.isNull, clampedCrop.width >= 2, clampedCrop.height >= 2,
                      let cropped = cgImage.cropping(to: clampedCrop) else {
                    continue
                }
                updated[index].capturedImage = trimTransparentPadding(from: cropped, scale: scale)
            }
            return updated
        } catch {
            return items
        }
    }

    /// Right edge of the frontmost app's menus. Tucked icons that would be laid out in that
    /// region are never painted, which is what makes hiding work on wide displays.
    func frontMenuEndX() -> CGFloat? {
        guard AXIsProcessTrusted() else { return nil }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != "com.bartuck.app" else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.2)
        guard let bar = copyElement(appElement, attribute: kAXMenuBarAttribute as String) else {
            return nil
        }
        let menuItems = copyElements(bar, attribute: kAXChildrenAttribute) ?? []
        var endX: CGFloat = 0
        for item in menuItems {
            if let frame = copyFrame(item) {
                endX = max(endX, frame.maxX)
            }
        }
        return endX > 60 ? endX : nil
    }

    private func foreignPaintedFrame(for hit: ScannedMenuBarHit, screenBounds: CGRect) -> CGRect? {
        guard let frame = hit.frame,
              isMenuBarBandFrame(frame, screenBounds: screenBounds) else {
            return nil
        }
        if isOverflowControl(
            identifier: hit.identifier,
            description: hit.description ?? "",
            title: hit.title,
            frame: frame,
            screenBounds: screenBounds
        ) {
            return nil
        }
        if hit.description == "返回" || hit.description == "前进" {
            return nil
        }
        if hit.title == nil && hit.description == nil && hit.identifier == nil && frame.width > 200 {
            return nil
        }
        return frame
    }

    /// Returns true if MenuBarAgent is still painting a foreign status item to the left of
    /// BarTuck's leading spacer (i.e. an item slipped between the leading and tail spacers).
    func hasVisibleStatusItemLeftOf(spacerLeftX: CGFloat, screenBounds: CGRect) -> Bool {
        guard AXIsProcessTrusted(), spacerLeftX > screenBounds.minX + 12 else { return false }
        var visited = Set<AXElementBox>()
        var agentHits: [ScannedMenuBarHit] = []
        collectMenuBarAgentHits(
            screenBounds: screenBounds,
            runningApps: NSWorkspace.shared.runningApplications,
            visited: &visited,
            into: &agentHits
        )
        return agentHits.contains { hit in
            guard let frame = foreignPaintedFrame(for: hit, screenBounds: screenBounds) else { return false }
            return frame.minX >= screenBounds.minX - 2 && frame.maxX <= spacerLeftX + 6
        }
    }

    func hasOpenMenuOrPopover(excludingPID ownPID: pid_t, isolatedItemPID: pid_t?, menuBarHeight: CGFloat) -> Bool {
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let controlCenterPID = NSRunningApplication.runningApplications(withBundleIdentifier: controlCenterBundleID).first?.processIdentifier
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

    private func isNowPlaying(identifier: String?, title: String?, description: String?) -> Bool {
        if identifier == "com.apple.menuextra.now-playing" {
            return true
        }
        return [title, description].compactMap { $0 }.contains { text in
            text == "播放中"
                || text == "正在播放"
                || text.caseInsensitiveCompare("Now Playing") == .orderedSame
        }
    }

    /// Read-only zero-flash probe checking if Now Playing sits visibly right of BarTuck's toggle.
    func hasVisibleNowPlayingItem(rightOf toggleMinX: CGFloat, screenBounds: CGRect) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var visited = Set<AXElementBox>()
        var agentHits: [ScannedMenuBarHit] = []
        collectMenuBarAgentHits(
            screenBounds: screenBounds,
            runningApps: NSWorkspace.shared.runningApplications,
            visited: &visited,
            into: &agentHits
        )
        return agentHits.contains { hit in
            guard isNowPlaying(identifier: hit.identifier, title: hit.title, description: hit.description),
                  let frame = hit.frame,
                  isMenuBarBandFrame(frame, screenBounds: screenBounds) else {
                return false
            }
            return frame.midX >= toggleMinX - 2
        }
    }

    func hasExtrasMenuBar(pid: pid_t) -> Bool {
        guard AXIsProcessTrusted(), pid > 0 else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.2)
        return copyElement(appElement, attribute: "AXExtrasMenuBar") != nil
    }

    func isAppVisibleRightOfToggle(pid: pid_t, toggleMinX: CGFloat, screenBounds: CGRect) -> Bool {
        guard AXIsProcessTrusted(), pid > 0 else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.2)
        guard let extrasBar = copyElement(appElement, attribute: "AXExtrasMenuBar") else { return false }
        var visited = Set<AXElementBox>()
        var hits: [ScannedMenuBarHit] = []
        traverse(
            element: extrasBar,
            depth: 0,
            maxDepth: 10,
            sourcePID: pid,
            sourceBundleID: nil,
            visited: &visited,
            results: &hits
        )
        return hits.contains { hit in
            guard let frame = hit.frame,
                  isMenuBarBandFrame(frame, screenBounds: screenBounds) else {
                return false
            }
            return frame.midX >= toggleMinX - 2
        }
    }

    // MARK: - Real capture of folded icons

    /// macOS only draws a folded status item while the overflow list is open, so the parked
    /// AX frame has nothing on screen. Drive the chevron open with verification, screenshot
    /// the strip, crop each folded slot, then put the bar back exactly as it was.
    func captureFoldedIcons(
        for items: [TuckedMenuBarItem],
        on screen: NSScreen,
        menuBarHeight: CGFloat
    ) async -> [TuckedMenuBarItem] {
        func note(_ message: String) {
            guard ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" else { return }
            Self.debugDump("folded-capture", [message])
        }
        guard AXIsProcessTrusted() else { return items }
        guard CGPreflightScreenCaptureAccess() else {
            note("skipped: no screen recording")
            return items
        }
        let pending = items.filter {
            $0.isSystemFolded && $0.capturedImage == nil && $0.bundleIdentifier != nil
        }
        guard !pending.isEmpty else { return items }

        let screenBounds = Self.appKitToTopLeft(screen.frame)
        guard let indicator = overflowIndicator(screenBounds: screenBounds) else {
            note("skipped: no overflow indicator")
            return items
        }
        guard !indicator.isExpanded else {
            note("skipped: already expanded")
            return items
        }
        guard pressOverflowIndicator(indicator) else {
            note("skipped: press failed")
            return items
        }
        note("pressed indicator, waiting for expansion")

        var didExpand = false
        for _ in 0..<14 {
            try? await Task.sleep(for: .milliseconds(100))
            if overflowIndicator(screenBounds: screenBounds)?.isExpanded == true {
                didExpand = true
                break
            }
        }
        guard didExpand else {
            note("skipped: expansion not verified")
            await restoreOverflow(toExpanded: false, screenBounds: screenBounds)
            return items
        }
        note("expanded, capturing")

        // The revealed icons need one frame to be laid out and painted.
        try? await Task.sleep(for: .milliseconds(140))

        // While the list is open each folded item reports the slot it is really drawn in.
        let scan = scanTuckedItems(
            boundaryTopLeftX: screenBounds.maxX,
            screenBounds: screenBounds,
            notchBand: nil,
            scope: .allInBand,
            preHideCapture: true
        )
        var frameByBundle: [String: CGRect] = [:]
        for scanned in scan.items {
            guard let bundle = scanned.bundleIdentifier,
                  scanned.frame.width > 4,
                  scanned.frame.height > 4 else { continue }
            if let existing = frameByBundle[bundle] {
                if scanned.frame.width > existing.width { frameByBundle[bundle] = scanned.frame }
            } else {
                frameByBundle[bundle] = scanned.frame
            }
        }

        var updated = items
        var captured = 0
        if let strip = await captureMenuBarStrip(on: screen, menuBarHeight: menuBarHeight),
           !frameByBundle.isEmpty {
            let (image, displayFrame, scale) = strip
            let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            for index in updated.indices {
                let item = updated[index]
                guard item.isSystemFolded, item.capturedImage == nil,
                      let bundle = item.bundleIdentifier,
                      let frame = frameByBundle[bundle] else { continue }
                let rawCrop = CGRect(
                    x: (frame.minX - displayFrame.minX) * scale,
                    y: (frame.minY - displayFrame.minY) * scale,
                    width: frame.width * scale,
                    height: frame.height * scale
                ).integral
                let clamped = rawCrop.intersection(imageBounds)
                guard !clamped.isNull, clamped.width >= 3, clamped.height >= 3,
                      let cropped = image.cropping(to: clamped),
                      let trimmed = trimTransparentPadding(from: cropped, scale: scale) else { continue }
                updated[index].capturedImage = trimmed
                captured += 1
            }
        }

        await restoreOverflow(toExpanded: false, screenBounds: screenBounds)

        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            Self.debugDump("folded-capture", [
                "pending=\(pending.count) expanded=\(didExpand) captured=\(captured) scanned=\(scan.items.count)"
            ] + updated.filter { $0.isSystemFolded }.map { item in
                "\(item.appName) | img=\(item.capturedImage != nil) | \(Int(item.frame.minX))"
            })
        }
        return updated
    }

    /// Screenshot of the menu bar strip with this app's own windows excluded, so the floating
    /// panel never lands in the crop.
    private func captureMenuBarStrip(
        on screen: NSScreen,
        menuBarHeight: CGFloat
    ) async -> (CGImage, CGRect, CGFloat)? {
        let targetDisplayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let scale = max(1.0, screen.backingScaleFactor)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard let display = content.displays.first(where: { display in
                if let targetDisplayID { return display.displayID == targetDisplayID }
                return true
            }) ?? content.displays.first else { return nil }

            let stripHeight = max(24.0, min(60.0, menuBarHeight))
            let excluded = content.windows.filter { $0.owningApplication?.processID == ownPID }
            let filter = SCContentFilter(display: display, excludingWindows: excluded)

            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: 0, y: 0, width: CGFloat(display.width), height: stripHeight)
            config.width = max(1, Int((CGFloat(display.width) * scale).rounded()))
            config.height = max(1, Int((stripHeight * scale).rounded()))
            config.showsCursor = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return (image, display.frame, scale)
        } catch {
            return nil
        }
    }

    /// Puts the overflow list back into the requested state, verifying the AX identifier
    /// instead of trusting a single press.
    private func restoreOverflow(toExpanded expanded: Bool, screenBounds: CGRect) async {
        for _ in 0..<8 {
            guard let indicator = overflowIndicator(screenBounds: screenBounds) else { return }
            if indicator.isExpanded == expanded { return }
            pressOverflowIndicator(indicator)
            try? await Task.sleep(for: .milliseconds(180))
        }
    }

    /// Crops outer transparent margin so menu bar icons sit centered without background halos.
    private func trimTransparentPadding(from cgImage: CGImage, scale: CGFloat) -> NSImage? {
        let width = cgImage.width
        let height = cgImage.height
        let fallbackSize = NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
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

        // A parking slot hidden behind the notch or the chevron carries almost no ink;
        // reporting that as an icon would show a black or blank tile.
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
        guard let tight = cgImage.cropping(to: tightRect) else {
            return NSImage(cgImage: cgImage, size: fallbackSize)
        }
        return NSImage(
            cgImage: tight,
            size: NSSize(width: CGFloat(tight.width) / scale, height: CGFloat(tight.height) / scale)
        )
    }

    // MARK: - Overflow (system-folded items)

    /// Finds the system overflow chevron that holds the icons macOS folded away.
    /// Uses the same collectors as the scan so the chevron found here is exactly the one
    /// the scan reported (the identifier-only lookup missed it on macOS 26).
    func overflowIndicator(screenBounds: CGRect? = nil) -> OverflowIndicator? {
        for attempt in 0..<3 {
            if let found = overflowIndicatorPass(screenBounds: screenBounds) { return found }
            if attempt < 2 { Thread.sleep(forTimeInterval: 0.08) }
        }
        return nil
    }

    private func overflowIndicatorPass(screenBounds: CGRect?) -> OverflowIndicator? {
        guard AXIsProcessTrusted() else { return nil }
        // NSScreen.main is nil for a menu-bar-only app, which silently zeroed the band
        // filter and hid the chevron from this lookup. CGDisplayBounds is always available.
        let bounds = screenBounds ?? CGDisplayBounds(CGMainDisplayID())
        var visited = Set<AXElementBox>()
        var hits: [ScannedMenuBarHit] = []
        collectMenuBarAgentHits(
            screenBounds: bounds,
            runningApps: NSWorkspace.shared.runningApplications,
            visited: &visited,
            into: &hits
        )
        guard let hit = hits.first(where: {
            isOverflowControl(
                identifier: $0.identifier,
                description: $0.description ?? "",
                title: $0.title,
                frame: $0.frame,
                screenBounds: bounds
            )
        }), let element = hit.element else {
            return nil
        }
        let isExpanded = (hit.identifier ?? "").hasPrefix(expandedOverflowIndicatorIdentifier)
        return OverflowIndicator(element: element, frame: hit.frame ?? .zero, isExpanded: isExpanded)
    }

    @discardableResult
    func pressOverflowIndicator(_ indicator: OverflowIndicator) -> Bool {
        // AXPress is accepted by the chevron but does not actually reveal the overflow on
        // macOS 26, so click the control itself first and only fall back to AXPress.
        if indicator.frame.width > 1,
           indicator.frame.height > 1,
           let source = CGEventSource(stateID: .hidSystemState) {
            let center = CGPoint(x: indicator.frame.midX, y: indicator.frame.midY)
            if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: center, mouseButton: .left),
               let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: center, mouseButton: .left) {
                let saved = CGEvent(source: nil)?.location
                CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                if let saved {
                    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: saved, mouseButton: .left)?.post(tap: .cghidEventTap)
                }
                return true
            }
        }
        if copyActions(indicator.element).contains(kAXPressAction) {
            return AXUIElementPerformAction(indicator.element, kAXPressAction as CFString) == .success
        }
        guard indicator.frame.width > 1,
              let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let center = CGPoint(x: indicator.frame.midX, y: indicator.frame.midY)
        guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: center, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: center, mouseButton: .left) else {
            return false
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    static func cacheKey(pid: pid_t, bundleIdentifier: String?, title: String) -> String {
        "\(pid)|\(bundleIdentifier ?? "")|\(title)"
    }

    // MARK: - Click

    func proxyClick(item: TuckedMenuBarItem, rightClick: Bool) async {
        // A folded icon has no pixels on screen, so a mouse click at its parked frame would
        // land on the notch. Press its AX element directly; only reveal if that is refused.
        if item.isSystemFolded, !rightClick,
           let element = item.axElement,
           copyActions(element).contains(kAXPressAction),
           AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
            return
        }
        if item.isSystemFolded,
           let indicator = overflowIndicator(),
           !indicator.isExpanded,
           pressOverflowIndicator(indicator) {
            try? await Task.sleep(for: .milliseconds(400))
        }
        var (liveElement, liveFrame) = resolveLiveElementAndFrame(for: item)
        for attempt in 0..<4 {
            let isUsable = liveFrame.width > 1 && liveFrame.height > 1 && liveFrame.minX >= -1
            if liveElement != nil && isUsable {
                break
            }
            if attempt < 3 {
                try? await Task.sleep(for: .milliseconds(100))
                (liveElement, liveFrame) = resolveLiveElementAndFrame(for: item)
            }
        }
        clickResolved(element: liveElement, frame: liveFrame, rightClick: rightClick)
    }

    func clickResolved(element: AXUIElement?, frame: CGRect, rightClick: Bool) {
        let center = CGPoint(x: frame.midX, y: frame.midY)

        if frame.width > 1, frame.height > 1,
           let source = CGEventSource(stateID: .hidSystemState) {
            let downType: CGEventType = rightClick ? .rightMouseDown : .leftMouseDown
            let upType: CGEventType = rightClick ? .rightMouseUp : .leftMouseUp
            let button: CGMouseButton = rightClick ? .right : .left

            let moveEvent = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: button)
            let downEvent = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: center, mouseButton: button)
            let upEvent = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: center, mouseButton: button)

            if let downEvent, let upEvent {
                moveEvent?.post(tap: .cghidEventTap)
                downEvent.post(tap: .cghidEventTap)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(35))
                    upEvent.post(tap: .cghidEventTap)
                }
                return
            }
        }

        if !rightClick, let axElement = element {
            let actions = copyActions(axElement)
            if actions.contains(kAXPressAction) {
                AXUIElementPerformAction(axElement, kAXPressAction as CFString)
            } else if actions.contains(kAXShowMenuAction) {
                AXUIElementPerformAction(axElement, kAXShowMenuAction as CFString)
            }
        }
    }

    private func resolveOwnerApp(
        title: String?,
        description: String?,
        help: String?,
        identifier: String?,
        sourcePID: pid_t,
        sourceBundleID: String?,
        runningApps: [NSRunningApplication],
        appsByPID: [pid_t: NSRunningApplication]
    ) -> NSRunningApplication? {
        if let sourceBundleID,
           sourceBundleID != menuBarAgentBundleID,
           sourceBundleID != controlCenterBundleID,
           let app = runningApps.first(where: { $0.bundleIdentifier == sourceBundleID }) {
            return app
        }

        if let identifier, identifier.hasPrefix("com.apple.menuextra") {
            return runningApps.first { $0.bundleIdentifier == menuBarAgentBundleID }
                ?? runningApps.first { $0.bundleIdentifier == controlCenterBundleID }
        }

        let candidates = runningApps.filter { app in
            app.processIdentifier > 0 && app.activationPolicy != .prohibited
        }

        if let identifier,
           let byBundle = candidates.first(where: { $0.bundleIdentifier == identifier }) {
            return byBundle
        }

        let texts = [title, description, help]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for text in texts {
            if let exact = candidates.first(where: { $0.localizedName == text }) {
                return exact
            }
            if let prefix = candidates.first(where: { app in
                guard let localized = app.localizedName, !localized.isEmpty else { return false }
                return text.hasPrefix(localized) || localized.hasPrefix(text)
            }) {
                return prefix
            }
            if let commonPrefix = candidates.first(where: { app in
                guard let localized = app.localizedName, localized.count >= 4, text.count >= 4 else { return false }
                return text.commonPrefix(with: localized).count >= 4
            }) {
                return commonPrefix
            }
            if let contained = candidates.first(where: { app in
                guard let localized = app.localizedName, localized.count >= 2 else { return false }
                return text.contains(localized) || localized.contains(text)
            }) {
                return contained
            }
        }

        let lastComponent = identifier?.split(separator: ".").last.map(String.init)
        if let lastComponent, lastComponent.count >= 3,
           let byComponent = candidates.first(where: { app in
               app.bundleIdentifier?.localizedCaseInsensitiveContains(lastComponent) == true
                   || app.localizedName?.localizedCaseInsensitiveContains(lastComponent) == true
                   || app.bundleURL?.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveCompare(lastComponent) == .orderedSame
           }) {
            return byComponent
        }

        if sourceBundleID == menuBarAgentBundleID || sourceBundleID == controlCenterBundleID {
            return appsByPID[sourcePID]
        }

        return appsByPID[sourcePID]
    }

    func resolveLiveElementAndFrame(for item: TuckedMenuBarItem) -> (AXUIElement?, CGRect) {
        func isMenuBarBand(_ frame: CGRect, allowOffscreen: Bool) -> Bool {
            let minWidth: CGFloat = allowOffscreen ? 0.5 : 1
            let minHeight: CGFloat = allowOffscreen ? 0.5 : 1
            return frame.width >= minWidth
                && frame.height >= minHeight
                && frame.minY >= -20
                && frame.minY <= 80
        }

        if let element = item.axElement,
           let frame = copyFrame(element),
           isMenuBarBand(frame, allowOffscreen: false),
           frame.minX >= -2, frame.width > 1, frame.height > 1 {
            return (element, frame)
        }

        guard AXIsProcessTrusted() else {
            return (item.axElement, item.frame)
        }

        var visited = Set<AXElementBox>()
        var hits: [ScannedMenuBarHit] = []

        // Prefer the owning app extras bar, then MenuBarAgent shells.
        let pidsToSearch: [pid_t] = {
            var list: [pid_t] = []
            if item.pid > 0 { list.append(item.pid) }
            let agents = NSRunningApplication.runningApplications(withBundleIdentifier: menuBarAgentBundleID)
                + NSRunningApplication.runningApplications(withBundleIdentifier: controlCenterBundleID)
            for agent in agents where !list.contains(agent.processIdentifier) {
                list.append(agent.processIdentifier)
            }
            return list
        }()

        for pid in pidsToSearch {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.5)

            if let extrasBar = copyElement(appElement, attribute: "AXExtrasMenuBar") {
                traverse(
                    element: extrasBar,
                    depth: 0,
                    maxDepth: 10,
                    sourcePID: pid,
                    sourceBundleID: nil,
                    visited: &visited,
                    results: &hits
                )
            }

            if let windows = copyElements(appElement, attribute: kAXWindowsAttribute) {
                for window in windows {
                    traverse(
                        element: window,
                        depth: 0,
                        maxDepth: 10,
                        sourcePID: pid,
                        sourceBundleID: nil,
                        visited: &visited,
                        results: &hits
                    )
                }
            }
        }

        let title = item.title
        let isThirdPartyOwner = item.bundleIdentifier != nil
            && item.bundleIdentifier != menuBarAgentBundleID
            && item.bundleIdentifier != controlCenterBundleID

        var bestOwnerHit: (AXUIElement, CGRect, CGFloat)?
        var bestBandHit: (AXUIElement, CGRect, CGFloat)?

        for hit in hits {
            guard let element = hit.element,
                  let frame = hit.frame,
                  frame.width > 1, frame.height > 1 else { continue }
            let isOnScreen = frame.minX >= -2 && isMenuBarBand(frame, allowOffscreen: false)
            if item.isNowPlaying,
               isNowPlaying(identifier: hit.identifier, title: hit.title, description: hit.description),
               isOnScreen {
                return (element, frame)
            }
            let label = hit.title ?? hit.description ?? ""
            if !title.isEmpty, label == title, isOnScreen {
                return (element, frame)
            }
            if isOnScreen {
                let dist = abs(frame.midX - item.frame.midX) + abs(frame.midY - item.frame.midY)
                if isThirdPartyOwner, hit.sourcePID == item.pid {
                    if bestOwnerHit == nil || dist < bestOwnerHit!.2 {
                        bestOwnerHit = (element, frame, dist)
                    }
                }
                if bestBandHit == nil || dist < bestBandHit!.2 {
                    bestBandHit = (element, frame, dist)
                }
            }
        }
        if let bestOwnerHit {
            return (bestOwnerHit.0, bestOwnerHit.1)
        }
        if let bestBandHit {
            return (bestBandHit.0, bestBandHit.1)
        }

        return (item.axElement, item.frame)
    }

    // MARK: - AX helpers

    private func copyAttribute(_ element: AXUIElement, attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return error == .success ? value : nil
    }

    private func copyString(_ element: AXUIElement, attribute: String) -> String? {
        guard let text = copyAttribute(element, attribute: attribute) as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        guard let raw = copyAttribute(element, attribute: attribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(raw, to: AXUIElement.self)
    }

    private func copyElements(_ element: AXUIElement, attribute: String) -> [AXUIElement]? {
        copyAttribute(element, attribute: attribute) as? [AXUIElement]
    }

    private func copyActions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        let error = AXUIElementCopyActionNames(element, &names)
        guard error == .success, let list = names as? [String] else { return [] }
        return list
    }

    /// Prefer AXFrame; fall back to AXPosition + AXSize.
    private func copyFrame(_ element: AXUIElement) -> CGRect? {
        if let rawFrame = copyAttribute(element, attribute: "AXFrame"),
           CFGetTypeID(rawFrame) == AXValueGetTypeID() {
            let axValue = unsafeDowncast(rawFrame, to: AXValue.self)
            var rect = CGRect.zero
            if AXValueGetType(axValue) == .cgRect, AXValueGetValue(axValue, .cgRect, &rect) {
                return rect
            }
        }

        guard let rawPos = copyAttribute(element, attribute: kAXPositionAttribute),
              let rawSize = copyAttribute(element, attribute: kAXSizeAttribute),
              CFGetTypeID(rawPos) == AXValueGetTypeID(),
              CFGetTypeID(rawSize) == AXValueGetTypeID() else {
            return nil
        }

        let posVal = unsafeDowncast(rawPos, to: AXValue.self)
        let sizeVal = unsafeDowncast(rawSize, to: AXValue.self)
        var point = CGPoint.zero
        var size = CGSize.zero

        guard AXValueGetType(posVal) == .cgPoint,
              AXValueGetType(sizeVal) == .cgSize,
              AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }
}
