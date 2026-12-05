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
        case .accessibility: "拖到“设备控制和数据访问”的应用列表中"
        case .screenRecording: "拖到“录屏与系统录音”的应用列表中"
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
    private var isPolling = false

    private init(kind: PermissionDragKind) {
        self.kind = kind
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 168),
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
        panel.contentView = Self.makeContentView(kind: kind)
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
        stopPolling()
        if let permissionObserver {
            NotificationCenter.default.removeObserver(permissionObserver)
        }
    }

    func show() {
        guard !kind.isAuthorized(in: PermissionManager.current) else { return }
        guard let window else { return }

        if !window.isVisible {
            let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame
            let origin = NSPoint(
                x: (visibleFrame?.maxX ?? window.frame.maxX) - window.frame.width - UITheme.Space.x3,
                y: (visibleFrame?.midY ?? window.frame.midY) - window.frame.height / 2
            )
            window.setFrameOrigin(origin)
        }
        window.orderFrontRegardless()
        startPolling()
    }

    func hide() {
        stopPolling()
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        stopPolling()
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

    private static func makeContentView(kind: PermissionDragKind) -> NSView {
        let root = SurfaceView(fillColor: UITheme.Color.canvas)
        let dragView = ApplicationDragView()
        let titleLabel = UITheme.label("将 BarTuck 拖入列表", font: UITheme.Font.heading, color: UITheme.Color.textPrimary)
        titleLabel.alignment = .center

        let detailLabel = UITheme.label(kind.detail, font: UITheme.Font.caption, color: UITheme.Color.textSecondary)
        detailLabel.alignment = .center

        let stack = UITheme.stack(
            [dragView, titleLabel, detailLabel],
            orientation: .vertical,
            spacing: UITheme.Space.x1,
            alignment: .centerX
        )
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: UITheme.Space.x3),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -UITheme.Space.x3)
        ])
        return root
    }
}

@MainActor
private final class ApplicationDragView: NSView, NSDraggingSource {
    private let iconView = NSImageView()
    private var mouseDownPoint: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)

        iconView.image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.pin(to: self)
        toolTip = "拖动到系统权限列表"
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("拖动 BarTuck 到系统权限列表")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: UITheme.Space.x6, height: UITheme.Space.x6)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let mouseDownPoint else { return }
        let currentPoint = convert(event.locationInWindow, from: nil)
        let deltaX = currentPoint.x - mouseDownPoint.x
        let deltaY = currentPoint.y - mouseDownPoint.y
        guard hypot(deltaX, deltaY) >= 4 else { return }

        let draggingItem = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        let icon = iconView.image ?? NSApp.applicationIconImage
        let iconSize = intrinsicContentSize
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
