import AppKit

private enum PermissionDragKind {
    case accessibility
    case screenRecording

    var windowTitle: String {
        switch self {
        case .accessibility: "添加辅助功能权限"
        case .screenRecording: "添加屏幕录制权限"
        }
    }

    var detail: String {
        switch self {
        case .accessibility: "拖到上方“辅助功能”列表中即可完成授权"
        case .screenRecording: "拖到上方“录屏与系统录音”列表中即可完成授权"
        }
    }

    func isAuthorized(in state: PermissionState) -> Bool {
        switch self {
        case .accessibility: state.accessibility
        case .screenRecording: state.screenRecording
        }
    }
}

@MainActor
final class PermissionDragWindowController: NSWindowController, NSWindowDelegate {
    static let accessibility = PermissionDragWindowController(kind: .accessibility)
    static let screenRecording = PermissionDragWindowController(kind: .screenRecording)

    private let kind: PermissionDragKind
    private var permissionObserver: NSObjectProtocol?
    private var repositionTask: Task<Void, Never>?
    private var isPolling = false
    private var isPositioningProgrammatically = false
    private var hasUserMovedWindow = false

    private init(kind: PermissionDragKind) {
        self.kind = kind
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 448, height: 104),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = kind.windowTitle
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = PermissionDragContentView(kind: kind)
        super.init(window: panel)
        panel.delegate = self

        permissionObserver = NotificationCenter.default.addObserver(
            forName: .permissionsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let state = notification.object as? PermissionState
            let shouldHide = state.map { kind.isAuthorized(in: $0) } ?? false
            Task { @MainActor in
                guard shouldHide else { return }
                self?.hide()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        repositionTask?.cancel()
        stopPolling()
        if let permissionObserver {
            NotificationCenter.default.removeObserver(permissionObserver)
        }
    }

    func show() {
        guard !kind.isAuthorized(in: PermissionManager.current) else { return }
        guard let window else { return }

        if !window.isVisible {
            hasUserMovedWindow = false
            positionAtBottomOfSettingsWindow(allowFallback: true)
        }
        window.orderFrontRegardless()
        startPolling()

        repositionTask?.cancel()
        repositionTask = Task { @MainActor [weak self] in
            for delayMs in [350, 800] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self,
                      !Task.isCancelled,
                      let window = self.window,
                      window.isVisible,
                      !self.hasUserMovedWindow else {
                    return
                }
                self.positionAtBottomOfSettingsWindow(allowFallback: false)
            }
        }
    }

    func hide() {
        repositionTask?.cancel()
        repositionTask = nil
        stopPolling()
        window?.orderOut(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard !isPositioningProgrammatically else { return }
        hasUserMovedWindow = true
    }

    func windowWillClose(_ notification: Notification) {
        repositionTask?.cancel()
        repositionTask = nil
        stopPolling()
    }

    private func positionAtBottomOfSettingsWindow(allowFallback: Bool) {
        guard let window else { return }
        let visibleFrame = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin = UITheme.Space.x2
        let panelWidth = window.frame.width
        let panelHeight = window.frame.height

        let origin: NSPoint
        if let settingsFrame = systemSettingsWindowFrame() {
            let maxX = max(visibleFrame.minX + margin, visibleFrame.maxX - panelWidth - margin)
            let targetX = min(max(visibleFrame.minX + margin, round(settingsFrame.midX - panelWidth / 2)), maxX)
            let belowY = round(settingsFrame.minY - panelHeight - UITheme.Space.x1)
            let minY = visibleFrame.minY + margin
            let maxY = max(minY, visibleFrame.maxY - panelHeight - margin)
            let targetY = min(max(minY, belowY >= minY ? belowY : settingsFrame.minY + margin), maxY)
            origin = NSPoint(x: targetX, y: targetY)
        } else if allowFallback {
            let maxX = max(visibleFrame.minX + margin, visibleFrame.maxX - panelWidth - margin)
            let targetX = min(max(visibleFrame.minX + margin, round(visibleFrame.midX - panelWidth / 2)), maxX)
            let targetY = round(visibleFrame.minY + UITheme.Space.x3)
            origin = NSPoint(x: targetX, y: targetY)
        } else {
            return
        }

        isPositioningProgrammatically = true
        window.setFrameOrigin(origin)
        isPositioningProgrammatically = false
    }

    private func systemSettingsWindowFrame() -> NSRect? {
        let settingsPIDs = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
                .map(\.processIdentifier)
        )
        guard !settingsPIDs.isEmpty,
              let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            return nil
        }

        for info in windowList {
            guard let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber,
                  settingsPIDs.contains(pid_t(pidNum.int32Value)),
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 400,
                  cgRect.height >= 300 else {
                continue
            }
            return NSRect(
                x: cgRect.minX,
                y: primaryHeight - cgRect.maxY,
                width: cgRect.width,
                height: cgRect.height
            )
        }
        return nil
    }

    private func startPolling() {
        guard !isPolling else { return }
        isPolling = true
        PermissionManager.beginPolling()
    }

    private func stopPolling() {
        guard isPolling else { return }
        isPolling = false
        PermissionManager.endPolling()
    }
}

@MainActor
private final class PermissionDragContentView: NSView, NSDraggingSource {
    private let background = SurfaceView(fillColor: UITheme.Color.canvas)
    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?

    init(kind: PermissionDragKind) {
        super.init(frame: .zero)

        background.pin(to: self)

        let accentBar = SurfaceView(fillColor: UITheme.Color.accent)
        accentBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(accentBar)

        iconView.image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentHuggingPriority(.required, for: .vertical)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: UITheme.Space.x6),
            iconView.heightAnchor.constraint(equalToConstant: UITheme.Space.x6)
        ])

        let indicatorIcon = NSImageView()
        indicatorIcon.image = UITheme.Symbol.tinted(
            "arrow.up.circle.fill",
            pointSize: 14,
            weight: .semibold,
            color: UITheme.Color.accent
        )
        indicatorIcon.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            indicatorIcon.widthAnchor.constraint(equalToConstant: UITheme.Space.x2),
            indicatorIcon.heightAnchor.constraint(equalToConstant: UITheme.Space.x2)
        ])

        let titleLabel = UITheme.label(
            "按住此处任意位置，向上拖入设置列表",
            font: UITheme.Font.heading,
            color: UITheme.Color.textPrimary
        )
        let titleRow = UITheme.stack(
            [indicatorIcon, titleLabel, UITheme.spacer()],
            orientation: .horizontal,
            spacing: UITheme.Space.x1,
            alignment: .centerY
        )

        let detailLabel = UITheme.label(kind.detail, font: UITheme.Font.body, color: UITheme.Color.textSecondary)
        detailLabel.lineBreakMode = .byTruncatingTail

        let textColumn = UITheme.stack(
            [titleRow, detailLabel],
            orientation: .vertical,
            spacing: UITheme.Space.x1,
            alignment: .leading
        )

        let row = UITheme.stack(
            [iconView, textColumn],
            orientation: .horizontal,
            spacing: UITheme.Space.x2,
            alignment: .centerY
        )
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            accentBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            accentBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            accentBar.topAnchor.constraint(equalTo: topAnchor),
            accentBar.heightAnchor.constraint(equalToConstant: 2),

            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UITheme.Space.x3),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -UITheme.Space.x3),
            row.topAnchor.constraint(equalTo: accentBar.bottomAnchor, constant: UITheme.Space.x2),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -UITheme.Space.x2)
        ])

        toolTip = "按住此处任意位置拖动到系统权限列表"
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("拖动 BarTuck 到系统权限列表")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        background.fillColor = UITheme.Color.surface
    }

    override func mouseExited(with event: NSEvent) {
        background.fillColor = UITheme.Color.canvas
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let mouseDownPoint else { return }
        let currentPoint = convert(event.locationInWindow, from: nil)
        let deltaX = currentPoint.x - mouseDownPoint.x
        let deltaY = currentPoint.y - mouseDownPoint.y
        guard hypot(deltaX, deltaY) >= 4 else { return }

        let draggingItem = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        let icon = iconView.image ?? NSApp.applicationIconImage
        let iconSize = NSSize(width: UITheme.Space.x6, height: UITheme.Space.x6)
        draggingItem.setDraggingFrame(
            NSRect(
                x: currentPoint.x - iconSize.width / 2,
                y: currentPoint.y - iconSize.height / 2,
                width: iconSize.width,
                height: iconSize.height
            ),
            contents: icon
        )
        self.mouseDownPoint = nil
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }
}
