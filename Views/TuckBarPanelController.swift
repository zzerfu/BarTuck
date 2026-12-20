import AppKit

@MainActor
final class TuckBarPanelController: NSObject {
    var onActivateItem: ((MenuBarAppEntry, Bool) -> Void)?
    var onOpenOverview: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onRequestAccessibility: (() -> Void)?
    var onDismiss: (() -> Void)?

    private(set) var isOpen = false
    var isVisible: Bool { isOpen }

    private let panel: NSPanel
    private let anchorCatcher: NSPanel
    private weak var anchorWindow: NSWindow?
    private var anchorHitRect: NSRect = .zero
    private(set) var lastAnchorDismissAt: Date = .distantPast
    private(set) var lastDismissAt: Date = .distantPast
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var spaceObserver: NSObjectProtocol?

    override init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: UITheme.Space.x6),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel

        let catcher = NSPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        catcher.level = .popUpMenu
        catcher.isOpaque = false
        catcher.backgroundColor = .clear
        catcher.hasShadow = false
        catcher.hidesOnDeactivate = false
        catcher.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.anchorCatcher = catcher
        super.init()
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOpen else { return }
                self.close()
            }
        }
    }

    isolated deinit {
        removeMonitors()
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
    }

    func show(
        relativeTo anchorRect: NSRect,
        anchorWindow: NSWindow?,
        on screen: NSScreen?,
        items: [MenuBarAppEntry],
        hasConfiguredHiddenApps: Bool,
        permissions: PermissionState
    ) {
        self.anchorWindow = anchorWindow
        let windowFrame = anchorWindow?.frame ?? anchorRect
        self.anchorHitRect = windowFrame.union(anchorRect).insetBy(dx: -4, dy: -4)

        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let availableWidth = max(UITheme.Space.x8, (targetScreen?.visibleFrame.width ?? 1440) - UITheme.Space.x6)
        let maxRowWidth = floor(availableWidth / UITheme.Space.x1) * UITheme.Space.x1

        let (root, measuredView) = buildContentView(
            items: items,
            hasConfiguredHiddenApps: hasConfiguredHiddenApps,
            permissions: permissions,
            maxRowWidth: maxRowWidth
        )
        panel.contentView = root
        measuredView.layoutSubtreeIfNeeded()
        let contentSize = measuredView.fittingSize
        panel.setContentSize(contentSize)

        var originX = round(anchorRect.midX - contentSize.width / 2)
        var originY = round(anchorRect.minY - contentSize.height - UITheme.Space.x1)

        if let visible = targetScreen?.visibleFrame {
            let safeRect = visible.insetBy(dx: UITheme.Space.x1, dy: UITheme.Space.x1)
            originX = min(max(safeRect.minX, originX), max(safeRect.minX, safeRect.maxX - contentSize.width))
            originY = max(safeRect.minY, originY)
        }

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
        isOpen = true
        panel.orderFrontRegardless()
        anchorCatcher.setFrameOrigin(anchorRect.origin)
        anchorCatcher.setContentSize(anchorRect.size)
        anchorCatcher.orderFrontRegardless()
        installMonitors()
    }

    func close() {
        let wasOpen = isOpen
        isOpen = false
        removeMonitors()
        anchorCatcher.orderOut(nil)
        if wasOpen {
            lastDismissAt = Date()
            panel.alphaValue = 0
            panel.orderOut(nil)
            panel.alphaValue = 1
        }
        anchorWindow = nil
        anchorHitRect = .zero
        if wasOpen {
            onDismiss?()
        }
    }

    private func buildContentView(
        items: [MenuBarAppEntry],
        hasConfiguredHiddenApps: Bool,
        permissions: PermissionState,
        maxRowWidth: CGFloat
    ) -> (root: NSView, measuredView: NSView) {
        let contentContainer = NSView()
        contentContainer.translatesAutoresizingMaskIntoConstraints = false

        if !permissions.accessibility {
            let lockIcon = NSImageView()
            lockIcon.image = UITheme.Symbol.image("lock.shield", pointSize: 14, weight: .regular)
            lockIcon.contentTintColor = UITheme.Color.accent
            lockIcon.imageScaling = .scaleProportionallyDown

            let label = UITheme.label("需辅助功能权限", font: UITheme.Font.body, color: UITheme.Color.textPrimary)
            let authButton = ActionButton(title: "去授权", style: .primary, compact: true) { [weak self] in
                self?.close()
                self?.onRequestAccessibility?()
            }

            let row = UITheme.stack(
                [lockIcon, label, authButton],
                orientation: .horizontal,
                spacing: UITheme.Space.x1,
                alignment: .centerY
            )
            row.setCustomSpacing(UITheme.Space.x2, after: label)
            row.pin(
                to: contentContainer,
                insets: NSEdgeInsets(
                    top: UITheme.Space.x1,
                    left: UITheme.Space.x2,
                    bottom: UITheme.Space.x1,
                    right: UITheme.Space.x2
                )
            )
            contentContainer.heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true
            return (wrapInSystemGlass(contentContainer), contentContainer)
        }

        if items.isEmpty {
            let barIcon = NSImageView()
            barIcon.image = UITheme.Symbol.image("menubar.rectangle", pointSize: 14, weight: .regular)
            barIcon.contentTintColor = UITheme.Color.textSecondary
            barIcon.imageScaling = .scaleProportionallyDown

            let message = hasConfiguredHiddenApps ? "已隐藏的应用当前未运行" : "尚未选择要隐藏的图标"
            let label = UITheme.label(message, font: UITheme.Font.body, color: UITheme.Color.textSecondary)

            var views: [NSView] = [barIcon, label]
            if !hasConfiguredHiddenApps {
                let openButton = ActionButton(title: "去选择", style: .secondary, compact: true) { [weak self] in
                    self?.close()
                    self?.onOpenOverview?()
                }
                views.append(openButton)
            }

            let row = UITheme.stack(
                views,
                orientation: .horizontal,
                spacing: UITheme.Space.x1,
                alignment: .centerY
            )
            row.setCustomSpacing(UITheme.Space.x2, after: label)
            row.pin(
                to: contentContainer,
                insets: NSEdgeInsets(
                    top: UITheme.Space.x1,
                    left: UITheme.Space.x2,
                    bottom: UITheme.Space.x1,
                    right: UITheme.Space.x2
                )
            )
            contentContainer.heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true
            return (wrapInSystemGlass(contentContainer), contentContainer)
        }

        let tiles = items.map { entry in
            TuckItemTile(entry: entry) { [weak self] rightClick in
                self?.close()
                self?.onActivateItem?(entry, rightClick)
            }
        }
        let itemsRow = UITheme.stack(tiles, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)
        itemsRow.translatesAutoresizingMaskIntoConstraints = false
        let contentWidth = tiles.reduce(0) { $0 + $1.tileWidth } + CGFloat(max(0, tiles.count - 1)) * UITheme.Space.x1

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = contentWidth > maxRowWidth
        scrollView.autohidesScrollers = true
        scrollView.horizontalLineScroll = UITheme.Space.x4
        scrollView.documentView = itemsRow
        NSLayoutConstraint.activate([
            itemsRow.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor),
            itemsRow.widthAnchor.constraint(equalToConstant: contentWidth)
        ])

        let rowWidth = min(contentWidth, maxRowWidth)
        scrollView.pin(
            to: contentContainer,
            insets: NSEdgeInsets(
                top: UITheme.Space.x1,
                left: UITheme.Space.x1,
                bottom: UITheme.Space.x1,
                right: UITheme.Space.x1
            )
        )
        scrollView.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
        contentContainer.heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true
        return (wrapInSystemGlass(contentContainer), contentContainer)
    }

    private func wrapInSystemGlass(_ content: NSView) -> NSView {
        // Outer corner radius 16pt is concentric with inner 8pt tile radius + 8pt padding.
        let cornerRadius = UITheme.Space.x2
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = true
            }
            content.translatesAutoresizingMaskIntoConstraints = true
            content.autoresizingMask = [.width, .height]
            glass.contentView = content
            return glass
        }

        let visualEffect = NSVisualEffectView()
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = cornerRadius
        visualEffect.layer?.masksToBounds = true
        content.pin(to: visualEffect)
        return visualEffect
    }

    private func installMonitors() {
        removeMonitors()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOpen else { return }
                let mouse = NSEvent.mouseLocation
                if self.panel.frame.contains(mouse) {
                    return
                }
                let insideAnchor = self.anchorHitRect.insetBy(dx: -4, dy: -4).contains(mouse)
                if insideAnchor { self.lastAnchorDismissAt = Date() }
                self.close()
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.isOpen else { return event }

            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if event.window !== self.panel {
                    let mouse = NSEvent.mouseLocation
                    let hitRect = self.anchorHitRect.insetBy(dx: -2, dy: -2)
                    let anchorWin = self.anchorWindow
                    let clickedAnchor = hitRect.contains(mouse) || (anchorWin != nil && event.window === anchorWin)
                    if clickedAnchor { self.lastAnchorDismissAt = Date() }
                    self.close()
                    if clickedAnchor { return nil }
                }
                return event
            }

            if event.type == .keyDown {
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags == .command && event.charactersIgnoringModifiers == "," {
                    self.close()
                    self.onOpenSettings?()
                    return nil
                }
                if event.keyCode == 53 {
                    self.close()
                    return nil
                }
            }
            return event
        }
    }

    private func removeMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }
}

private final class TuckItemTile: NSView {
    let tileWidth: CGFloat
    private let onActivate: (Bool) -> Void
    private let originalCapturedIcon: NSImage?
    private var lastAdaptedDark: Bool?
    private let backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let imageView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    init(entry: MenuBarAppEntry, onActivate: @escaping (Bool) -> Void) {
        self.onActivate = onActivate
        self.originalCapturedIcon = entry.capturedIcon
        if let captured = entry.capturedIcon {
            let needed = ceil((captured.size.width + UITheme.Space.x2) / UITheme.Space.x1) * UITheme.Space.x1
            self.tileWidth = min(128, max(UITheme.Space.x4, needed))
        } else {
            self.tileWidth = UITheme.Space.x4
        }
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: tileWidth, height: UITheme.Space.x4)))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)

        backgroundView.pin(to: self)

        if entry.capturedIcon != nil {
            imageView.imageScaling = .scaleProportionallyDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            backgroundView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: backgroundView.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor),
                imageView.widthAnchor.constraint(lessThanOrEqualToConstant: tileWidth - UITheme.Space.x1),
                imageView.heightAnchor.constraint(lessThanOrEqualToConstant: UITheme.Space.x3)
            ])
            refreshCapturedIconIfNeeded()
        } else {
            imageView.image = entry.icon
            imageView.contentTintColor = entry.icon.isTemplate ? UITheme.Color.textPrimary : nil
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            backgroundView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: backgroundView.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: UITheme.Space.x3),
                imageView.heightAnchor.constraint(equalToConstant: UITheme.Space.x3)
            ])
        }

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: tileWidth),
            heightAnchor.constraint(equalToConstant: UITheme.Space.x4)
        ])

        toolTip = entry.name
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(entry.name)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: tileWidth, height: UITheme.Space.x4) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshCapturedIconIfNeeded()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshCapturedIconIfNeeded()
    }

    private func refreshCapturedIconIfNeeded() {
        guard let originalCapturedIcon else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard lastAdaptedDark != isDark else { return }
        lastAdaptedDark = isDark
        imageView.image = UITheme.adaptCapturedMenuBarIcon(originalCapturedIcon, for: effectiveAppearance)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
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
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard wasPressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            let rightClick = event.modifierFlags.contains(.control)
            onActivate(rightClick)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
    }

    override func rightMouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard wasPressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onActivate(true)
        }
    }

    private func updateAppearance() {
        if isPressed {
            backgroundView.fillColor = NSColor.labelColor.withAlphaComponent(0.14)
        } else if isHovered {
            backgroundView.fillColor = NSColor.labelColor.withAlphaComponent(0.08)
        } else {
            backgroundView.fillColor = .clear
        }
    }
}
