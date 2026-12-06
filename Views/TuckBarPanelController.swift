import AppKit

@MainActor
final class TuckBarPanelController: NSObject {
    var onActivateItem: ((TuckedMenuBarItem, Bool) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onRequestAccessibility: (() -> Void)?

    /// Logical presentation state. NSWindow.isVisible can lag behind orderFront/orderOut while
    /// AppKit is inside menu-bar tracking, which made a quick second click look like an open.
    private(set) var isOpen = false
    var isVisible: Bool { isOpen }
    /// Called when the panel hides itself (outside click, Esc); the owner cancels pending work.
    var onDismiss: (() -> Void)?

    private let panel: NSPanel
    /// Transparent click catcher over the toggle. While a panel is open AppKit can swallow the
    /// next status-item click inside its menu-bar tracking loop; catching it in our own window
    /// makes the second click arrive synchronously and close immediately.
    private let anchorCatcher: NSPanel
    private weak var anchorWindow: NSWindow?
    private var anchorHitRect: NSRect = .zero
    /// Set when the panel was dismissed by clicking the toggle itself, so the status item's
    /// action that follows the same click does not immediately reopen it.
    private(set) var lastAnchorDismissAt: Date = .distantPast
    private(set) var lastDismissAt: Date = .distantPast
    private var localMonitor: Any?
    private var globalMonitor: Any?

    override init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: UITheme.Space.x6),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        // A pop-up-menu level window makes AppKit treat the menu bar as covered, so clicks on
        // our own status item stop arriving while the panel is open. Stay just above the bar.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        // .transient would let AppKit order the panel out on any app switch without telling us,
        // which leaves a stale "visible" state and makes the toggle feel one click late.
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
    }

    isolated deinit {
        removeMonitors()
    }

    func show(
        relativeTo anchorRect: NSRect,
        anchorWindow: NSWindow?,
        on screen: NSScreen?,
        items: [TuckedMenuBarItem],
        permissions: PermissionState
    ) {
        self.anchorWindow = anchorWindow
        let windowFrame = anchorWindow?.frame ?? anchorRect
        self.anchorHitRect = windowFrame.union(anchorRect).insetBy(dx: -4, dy: -4)

        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let availableWidth = (targetScreen?.visibleFrame.width ?? 1440) - UITheme.Space.x4
        let maxRowWidth = min(560, max(240, floor(availableWidth / UITheme.Space.x1) * UITheme.Space.x1))

        let root = buildContentView(items: items, permissions: permissions, maxRowWidth: maxRowWidth)
        panel.contentView = root
        root.layoutSubtreeIfNeeded()
        let contentSize = root.fittingSize
        panel.setContentSize(contentSize)

        var originX = round(anchorRect.midX - contentSize.width / 2)
        var originY = round(anchorRect.minY - UITheme.Space.x1 - contentSize.height)

        if let visible = targetScreen?.visibleFrame {
            let safeRect = visible.insetBy(dx: UITheme.Space.x1, dy: UITheme.Space.x1)
            originX = min(max(safeRect.minX, originX), max(safeRect.minX, safeRect.maxX - contentSize.width))
            originY = max(safeRect.minY, originY)
        }

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
        isOpen = true
        // Do NOT activate the app: a non-activating panel that is ordered front right before an
        // app activation gets ordered out again by AppKit without an orderOut/close, which made
        // the toggle look one click late.
        panel.orderFrontRegardless()
        anchorCatcher.setFrameOrigin(anchorRect.origin)
        anchorCatcher.setContentSize(anchorRect.size)
        anchorCatcher.orderFrontRegardless()
        MenuBarItemService.debugDump("panel-show", ["\(Date().timeIntervalSince1970) frame=\(panel.frame) catcher=\(anchorCatcher.frame)"])
        installMonitors()
    }

    func close() {
        let wasOpen = isOpen
        isOpen = false
        MenuBarItemService.debugDump("panel-close", ["\(Date().timeIntervalSince1970) wasOpen=\(wasOpen) windowVisible=\(panel.isVisible) mouse=\(NSEvent.mouseLocation)"])
        removeMonitors()
        anchorCatcher.orderOut(nil)
        if wasOpen {
            lastDismissAt = Date()
            // Drop alpha first: when the click that dismisses us is a status-item mouseDown,
            // AppKit is inside its menu-bar tracking loop and defers the actual orderOut, which
            // is what made the close feel one beat late. Alpha hides the panel instantly.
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
        items: [TuckedMenuBarItem],
        permissions: PermissionState,
        maxRowWidth: CGFloat
    ) -> NSView {
        let surface = SurfaceView(
            fillColor: UITheme.Color.popoverBackground,
            borderColor: UITheme.Color.borderStrong,
            borderWidth: 1,
            cornerRadius: UITheme.Space.x1
        )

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
                to: surface,
                insets: NSEdgeInsets(
                    top: UITheme.Space.x1,
                    left: UITheme.Space.x2,
                    bottom: UITheme.Space.x1,
                    right: UITheme.Space.x2
                )
            )
            surface.heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true
            return surface
        }

        if items.isEmpty {
            let barIcon = NSImageView()
            barIcon.image = UITheme.Symbol.image("menubar.rectangle", pointSize: 14, weight: .regular)
            barIcon.contentTintColor = UITheme.Color.textSecondary
            barIcon.imageScaling = .scaleProportionallyDown

            let label = UITheme.label("按住 ⌘ 将图标拖至箭头左侧", font: UITheme.Font.body, color: UITheme.Color.textSecondary)

            let row = UITheme.stack(
                [barIcon, label],
                orientation: .horizontal,
                spacing: UITheme.Space.x1,
                alignment: .centerY
            )
            row.setCustomSpacing(UITheme.Space.x2, after: label)
            row.pin(
                to: surface,
                insets: NSEdgeInsets(
                    top: UITheme.Space.x1,
                    left: UITheme.Space.x2,
                    bottom: UITheme.Space.x1,
                    right: UITheme.Space.x2
                )
            )
            surface.heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true
            return surface
        }

        // Grid of real tucked items (up to 8 per row or maxRowWidth, 8pt spacing)
        let columnsPerRow = 8
        let tiles = items.map { item in
            TuckItemTile(item: item) { [weak self] rightClick in
                self?.close()
                self?.onActivateItem?(item, rightClick)
            }
        }
        var gridRows: [NSView] = []
        var currentRow: [TuckItemTile] = []
        var currentRowWidth: CGFloat = 0
        for tile in tiles {
            let exceedsCount = currentRow.count >= columnsPerRow
            let exceedsWidth = !currentRow.isEmpty && (currentRowWidth + UITheme.Space.x1 + tile.tileWidth > maxRowWidth)
            if exceedsCount || exceedsWidth {
                gridRows.append(UITheme.stack(currentRow, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY))
                currentRow = [tile]
                currentRowWidth = tile.tileWidth
            } else {
                currentRowWidth += (currentRow.isEmpty ? 0 : UITheme.Space.x1) + tile.tileWidth
                currentRow.append(tile)
            }
        }
        if !currentRow.isEmpty {
            gridRows.append(UITheme.stack(currentRow, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY))
        }

        let itemsColumn = UITheme.stack(gridRows, orientation: .vertical, spacing: UITheme.Space.x1, alignment: .leading)
        itemsColumn.pin(
            to: surface,
            insets: NSEdgeInsets(
                top: UITheme.Space.x1,
                left: UITheme.Space.x1,
                bottom: UITheme.Space.x1,
                right: UITheme.Space.x1
            )
        )
        return surface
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
                // Clicking the toggle again is the fastest way to dismiss, but while the panel is
                // on screen the status item no longer receives that click itself, so dismiss here.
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
                    // Record and close before AppKit continues the status-item tracking loop.
                    if clickedAnchor { self.lastAnchorDismissAt = Date() }
                    self.close()
                    // Swallow clicks on the toggle so the status item's own action cannot reopen
                    // the panel in the same gesture.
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
    private let originalCapturedImage: NSImage?
    private var lastAdaptedDark: Bool?
    private let backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let imageView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    init(item: TuckedMenuBarItem, onActivate: @escaping (Bool) -> Void) {
        self.onActivate = onActivate
        self.originalCapturedImage = item.capturedImage
        if let captured = item.capturedImage {
            let needed = ceil((captured.size.width + UITheme.Space.x2) / UITheme.Space.x1) * UITheme.Space.x1
            self.tileWidth = min(128, max(UITheme.Space.x4, needed))
        } else {
            self.tileWidth = UITheme.Space.x4
        }
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: tileWidth, height: UITheme.Space.x4)))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)

        backgroundView.pin(to: self)

        if item.capturedImage != nil {
            imageView.imageScaling = .scaleProportionallyDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            backgroundView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: backgroundView.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor),
                imageView.widthAnchor.constraint(lessThanOrEqualToConstant: tileWidth - UITheme.Space.x1),
                imageView.heightAnchor.constraint(lessThanOrEqualToConstant: UITheme.Space.x3)
            ])
            refreshCapturedImageIfNeeded()
        } else if let appIcon = item.appIcon {
            imageView.image = appIcon
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            backgroundView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: backgroundView.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: UITheme.Space.x3),
                imageView.heightAnchor.constraint(equalToConstant: UITheme.Space.x3)
            ])
        } else {
            imageView.image = UITheme.Symbol.image(
                item.isNowPlaying ? "play.circle" : "app",
                pointSize: 16,
                weight: .regular
            )
            imageView.contentTintColor = UITheme.Color.textPrimary
            imageView.imageScaling = .scaleProportionallyDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            backgroundView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: backgroundView.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor)
            ])
        }

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: tileWidth),
            heightAnchor.constraint(equalToConstant: UITheme.Space.x4)
        ])

        toolTip = item.title == item.appName ? item.appName : "\(item.appName) · \(item.title)"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(toolTip ?? item.appName)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: tileWidth, height: UITheme.Space.x4) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshCapturedImageIfNeeded()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshCapturedImageIfNeeded()
    }

    private func refreshCapturedImageIfNeeded() {
        guard let originalCapturedImage else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard lastAdaptedDark != isDark else { return }
        lastAdaptedDark = isDark
        imageView.image = UITheme.adaptCapturedMenuBarIcon(originalCapturedImage, for: effectiveAppearance)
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
            backgroundView.fillColor = UITheme.Color.surfaceActive
        } else if isHovered {
            backgroundView.fillColor = UITheme.Color.surfaceHover
        } else {
            backgroundView.fillColor = .clear
        }
    }
}
