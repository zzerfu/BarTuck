import AppKit

@MainActor
enum UITheme {
    @MainActor
    enum Color {
        private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            }
        }

        static let canvas = dynamic(
            light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
            dark: NSColor(srgbRed: 0.090, green: 0.094, blue: 0.106, alpha: 1.0)
        )
        static let surface = dynamic(
            light: NSColor(srgbRed: 0.973, green: 0.976, blue: 0.980, alpha: 1.0),
            dark: NSColor(srgbRed: 0.114, green: 0.118, blue: 0.133, alpha: 1.0)
        )
        static let surfaceHover = dynamic(
            light: NSColor(srgbRed: 0.941, green: 0.945, blue: 0.953, alpha: 1.0),
            dark: NSColor(srgbRed: 0.153, green: 0.157, blue: 0.176, alpha: 1.0)
        )
        static let surfaceActive = dynamic(
            light: NSColor(srgbRed: 0.914, green: 0.922, blue: 0.937, alpha: 1.0),
            dark: NSColor(srgbRed: 0.184, green: 0.192, blue: 0.216, alpha: 1.0)
        )
        static let tileBackground = dynamic(
            light: NSColor(srgbRed: 0.953, green: 0.957, blue: 0.965, alpha: 1.0),
            dark: NSColor(srgbRed: 0.145, green: 0.149, blue: 0.169, alpha: 1.0)
        )
        static let popoverBackground = dynamic(
            light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
            dark: NSColor(srgbRed: 0.114, green: 0.118, blue: 0.133, alpha: 1.0)
        )
        static let border = dynamic(
            light: NSColor.black.withAlphaComponent(0.08),
            dark: NSColor.white.withAlphaComponent(0.09)
        )
        static let borderStrong = dynamic(
            light: NSColor.black.withAlphaComponent(0.16),
            dark: NSColor.white.withAlphaComponent(0.18)
        )
        static let textPrimary = dynamic(
            light: NSColor(srgbRed: 0.086, green: 0.094, blue: 0.114, alpha: 1.0),
            dark: NSColor(srgbRed: 0.949, green: 0.953, blue: 0.965, alpha: 1.0)
        )
        static let textSecondary = dynamic(
            light: NSColor(srgbRed: 0.400, green: 0.424, blue: 0.467, alpha: 1.0),
            dark: NSColor(srgbRed: 0.620, green: 0.643, blue: 0.686, alpha: 1.0)
        )
        static let textMuted = dynamic(
            light: NSColor(srgbRed: 0.569, green: 0.588, blue: 0.627, alpha: 1.0),
            dark: NSColor(srgbRed: 0.431, green: 0.451, blue: 0.494, alpha: 1.0)
        )

        // Single accent: Linear Indigo (#5E6AD2)
        static let accent = NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 1.0)
        static let accentHover = NSColor(srgbRed: 0.325, green: 0.373, blue: 0.776, alpha: 1.0)
        static let accentSubtle = NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 0.12)
        static let accentText = NSColor.white
    }

    // Strictly 4 font sizes across the entire app: 18, 14, 13, 11
    @MainActor
    enum Font {
        static let title = NSFont.systemFont(ofSize: 18, weight: .semibold)
        static let heading = NSFont.systemFont(ofSize: 14, weight: .semibold)
        static let body = NSFont.systemFont(ofSize: 13, weight: .regular)
        static let bodyMedium = NSFont.systemFont(ofSize: 13, weight: .medium)
        static let caption = NSFont.systemFont(ofSize: 11, weight: .regular)
        static let captionMedium = NSFont.systemFont(ofSize: 11, weight: .medium)
        static let captionTabular = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    }

    // Multiples of 8 everywhere
    enum Space {
        static let x1: CGFloat = 8
        static let x2: CGFloat = 16
        static let x3: CGFloat = 24
        static let x4: CGFloat = 32
        static let x5: CGFloat = 40
        static let x6: CGFloat = 48
    }

    @MainActor
    enum Symbol {
        static func image(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
            guard let source = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            let configured = source.withSymbolConfiguration(config) ?? source
            configured.isTemplate = true
            return configured
        }

        static func tinted(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> NSImage? {
            guard let source = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            return source.withSymbolConfiguration(config)
        }
    }

    static func label(_ text: String, font: NSFont, color: NSColor = Color.textPrimary) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.cell?.truncatesLastVisibleLine = true
        return field
    }

    static func stack(
        _ views: [NSView],
        orientation: NSUserInterfaceLayoutOrientation = .vertical,
        spacing: CGFloat = Space.x1,
        alignment: NSLayoutConstraint.Attribute = .leading
    ) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = orientation
        stack.spacing = spacing
        stack.alignment = alignment
        stack.distribution = .fill
        return stack
    }

    static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentHuggingPriority(.init(1), for: .vertical)
        return view
    }
}

extension NSView {
    func pin(to view: NSView, insets: NSEdgeInsets = NSEdgeInsets()) {
        if superview !== view {
            view.addSubview(self)
        }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: view.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -insets.bottom)
        ])
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class SurfaceView: NSView {
    var fillColor: NSColor? {
        didSet { needsDisplay = true }
    }
    var borderColor: NSColor? {
        didSet { needsDisplay = true }
    }
    var borderWidth: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    var cornerRadius: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    var hasFloatingShadow: Bool = false {
        didSet { needsDisplay = true }
    }

    init(
        fillColor: NSColor? = nil,
        borderColor: NSColor? = nil,
        borderWidth: CGFloat = 0,
        cornerRadius: CGFloat = 0,
        hasFloatingShadow: Bool = false
    ) {
        self.fillColor = fillColor
        self.borderColor = borderColor
        self.borderWidth = borderWidth
        self.cornerRadius = cornerRadius
        self.hasFloatingShadow = hasFloatingShadow
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = (fillColor ?? .clear).cgColor
            layer.borderColor = borderColor?.cgColor
            layer.borderWidth = borderColor != nil ? borderWidth : 0
            layer.cornerRadius = cornerRadius
            layer.masksToBounds = !hasFloatingShadow
            if hasFloatingShadow {
                layer.shadowColor = NSColor.black.cgColor
                layer.shadowOpacity = 0.14
                layer.shadowRadius = 12
                layer.shadowOffset = NSSize(width: 0, height: -4)
            } else {
                layer.shadowOpacity = 0
            }
        }
    }
}

final class HairlineView: NSView {
    private let orientation: NSUserInterfaceLayoutOrientation

    init(orientation: NSUserInterfaceLayoutOrientation = .horizontal) {
        self.orientation = orientation
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setContentHuggingPriority(.required, for: orientation == .horizontal ? .vertical : .horizontal)
        setContentCompressionResistancePriority(.required, for: orientation == .horizontal ? .vertical : .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override var intrinsicContentSize: NSSize {
        orientation == .horizontal
            ? NSSize(width: NSView.noIntrinsicMetric, height: 1)
            : NSSize(width: 1, height: NSView.noIntrinsicMetric)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = UITheme.Color.border.cgColor
        }
    }
}

final class VerticalListScrollView: NSScrollView {
    private let documentContainer = FlippedView(frame: NSRect(x: 0, y: 0, width: 480, height: 480))
    private let stackView = NSStackView()
    private var emptyView: NSView?

    var rowSpacing: CGFloat {
        get { stackView.spacing }
        set { stackView.spacing = newValue }
    }

    var listInsets: NSEdgeInsets {
        get { stackView.edgeInsets }
        set { stackView.edgeInsets = newValue }
    }

    init(rowSpacing: CGFloat = 0, listInsets: NSEdgeInsets = NSEdgeInsets()) {
        super.init(frame: .zero)
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        scrollerStyle = .overlay
        borderType = .noBorder

        stackView.orientation = .vertical
        stackView.alignment = .width
        stackView.distribution = .fill
        stackView.spacing = rowSpacing
        stackView.edgeInsets = listInsets
        stackView.translatesAutoresizingMaskIntoConstraints = false

        documentContainer.translatesAutoresizingMaskIntoConstraints = true
        documentContainer.addSubview(stackView)
        let trailingConstraint = stackView.trailingAnchor.constraint(equalTo: documentContainer.trailingAnchor)
        trailingConstraint.priority = .init(999)
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: documentContainer.leadingAnchor),
            trailingConstraint,
            stackView.topAnchor.constraint(equalTo: documentContainer.topAnchor)
        ])

        documentView = documentContainer
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        updateDocumentFrame()
    }

    func reload(rows: [NSView], emptyView: NSView? = nil, preserveScroll: Bool = false) {
        let savedY = contentView.bounds.origin.y

        stackView.arrangedSubviews.forEach {
            stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        self.emptyView?.removeFromSuperview()
        self.emptyView = nil

        if rows.isEmpty, let emptyView {
            stackView.isHidden = true
            self.emptyView = emptyView
            emptyView.translatesAutoresizingMaskIntoConstraints = false
            documentContainer.addSubview(emptyView)
            NSLayoutConstraint.activate([
                emptyView.centerXAnchor.constraint(equalTo: documentContainer.centerXAnchor),
                emptyView.centerYAnchor.constraint(equalTo: documentContainer.centerYAnchor),
                emptyView.leadingAnchor.constraint(greaterThanOrEqualTo: documentContainer.leadingAnchor, constant: UITheme.Space.x2),
                emptyView.trailingAnchor.constraint(lessThanOrEqualTo: documentContainer.trailingAnchor, constant: -UITheme.Space.x2)
            ])
        } else {
            stackView.isHidden = false
            for row in rows {
                stackView.addArrangedSubview(row)
            }
        }

        updateDocumentFrame()

        if preserveScroll {
            let maxY = max(0, documentContainer.frame.height - contentView.bounds.height)
            contentView.scroll(to: NSPoint(x: 0, y: min(max(0, savedY), maxY)))
        } else {
            contentView.scroll(to: .zero)
        }
        reflectScrolledClipView(contentView)
    }

    func refreshLayout(preserveScroll: Bool = true) {
        let savedY = contentView.bounds.origin.y
        updateDocumentFrame()
        if preserveScroll {
            let maxY = max(0, documentContainer.frame.height - contentView.bounds.height)
            contentView.scroll(to: NSPoint(x: 0, y: min(max(0, savedY), maxY)))
        } else {
            contentView.scroll(to: .zero)
        }
        reflectScrolledClipView(contentView)
    }

    private func updateDocumentFrame() {
        let viewportSize = contentSize
        let width = viewportSize.width > 1 ? viewportSize.width : max(480, documentContainer.frame.width)
        if abs(documentContainer.frame.width - width) > 0.5 {
            documentContainer.frame.size.width = width
        }
        let contentHeight = stackView.isHidden ? 0 : ceil(stackView.fittingSize.height)
        let targetHeight = max(viewportSize.height, contentHeight)
        if abs(documentContainer.frame.width - width) > 0.5
            || abs(documentContainer.frame.height - targetHeight) > 0.5
            || documentContainer.frame.origin != .zero {
            documentContainer.frame = NSRect(x: 0, y: 0, width: width, height: targetHeight)
        }
    }
}

final class BrandMarkView: NSView {
    private let size: CGFloat

    init(size: CGFloat) {
        self.size = size
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: size, height: size)))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            Self.draw(size: size, in: bounds)
        }
    }

    static func draw(size: CGFloat, in rect: NSRect) {
        let canvas = min(size, rect.width, rect.height)
        let drawRect = NSRect(
            x: rect.midX - canvas / 2,
            y: rect.midY - canvas / 2,
            width: canvas,
            height: canvas
        )
        BarTuckIcon.draw(in: drawRect)
    }
}

final class StatusDotView: NSView {
    var isActive: Bool {
        didSet { updateAppearance() }
    }

    private let dot = SurfaceView(cornerRadius: 4)

    init(isActive: Bool = false) {
        self.isActive = isActive
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: UITheme.Space.x1, height: UITheme.Space.x1)))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        dot.pin(to: self)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: UITheme.Space.x1),
            heightAnchor.constraint(equalToConstant: UITheme.Space.x1)
        ])
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: UITheme.Space.x1, height: UITheme.Space.x1) }

    private func updateAppearance() {
        dot.fillColor = isActive ? UITheme.Color.accent : UITheme.Color.textMuted
    }
}

final class ActionButton: NSView {
    enum Style {
        case primary
        case secondary
        case ghost
    }

    var onClick: (() -> Void)?
    var isEnabled: Bool = true {
        didSet { updateAppearance() }
    }

    var style: Style {
        didSet { updateAppearance() }
    }

    var title: String {
        didSet {
            label.stringValue = title
            invalidateIntrinsicContentSize()
        }
    }

    private let compact: Bool
    private let backgroundView: SurfaceView
    private let label: NSTextField
    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    init(
        title: String,
        style: Style = .secondary,
        symbolName: String? = nil,
        compact: Bool = false,
        onClick: (() -> Void)? = nil
    ) {
        self.title = title
        self.style = style
        self.compact = compact
        self.onClick = onClick
        self.backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
        self.label = UITheme.label(
            title,
            font: compact ? UITheme.Font.captionMedium : UITheme.Font.bodyMedium
        )
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        backgroundView.pin(to: self)

        var arranged: [NSView] = []
        if let symbolName {
            iconView.image = UITheme.Symbol.image(symbolName, pointSize: compact ? 11 : 13, weight: .medium)
            iconView.imageScaling = .scaleProportionallyDown
            iconView.setContentHuggingPriority(.required, for: .horizontal)
            arranged.append(iconView)
        }
        arranged.append(label)

        let row = UITheme.stack(arranged, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)
        let horizontalPadding: CGFloat = compact ? UITheme.Space.x1 : UITheme.Space.x2
        row.pin(to: backgroundView, insets: NSEdgeInsets(top: 0, left: horizontalPadding, bottom: 0, right: horizontalPadding))
        heightAnchor.constraint(equalToConstant: compact ? UITheme.Space.x3 : UITheme.Space.x4).isActive = true

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSymbol(_ symbolName: String?) {
        if let symbolName {
            iconView.image = UITheme.Symbol.image(symbolName, pointSize: compact ? 11 : 13, weight: .medium)
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
        invalidateIntrinsicContentSize()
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
        guard isEnabled else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard isEnabled, wasPressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onClick?()
        }
    }

    private func updateAppearance() {
        alphaValue = isEnabled ? 1.0 : 0.45
        switch style {
        case .primary:
            backgroundView.fillColor = (isHovered || isPressed) ? UITheme.Color.accentHover : UITheme.Color.accent
            backgroundView.borderColor = nil
            backgroundView.borderWidth = 0
            label.textColor = UITheme.Color.accentText
            iconView.contentTintColor = UITheme.Color.accentText
        case .secondary:
            if isPressed {
                backgroundView.fillColor = UITheme.Color.surfaceActive
            } else if isHovered {
                backgroundView.fillColor = UITheme.Color.surfaceHover
            } else {
                backgroundView.fillColor = UITheme.Color.surface
            }
            backgroundView.borderColor = isHovered ? UITheme.Color.borderStrong : UITheme.Color.border
            backgroundView.borderWidth = 1
            label.textColor = UITheme.Color.textPrimary
            iconView.contentTintColor = UITheme.Color.textPrimary
        case .ghost:
            if isPressed {
                backgroundView.fillColor = UITheme.Color.surfaceActive
            } else if isHovered {
                backgroundView.fillColor = UITheme.Color.surfaceHover
            } else {
                backgroundView.fillColor = .clear
            }
            backgroundView.borderColor = nil
            backgroundView.borderWidth = 0
            let color = isHovered ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
            label.textColor = color
            iconView.contentTintColor = color
        }
        setAccessibilityLabel(title)
    }
}

final class IconActionButton: NSView {
    var onClick: (() -> Void)?
    var isEnabled: Bool = true {
        didSet { updateAppearance() }
    }
    var tintColor: NSColor {
        didSet { updateAppearance() }
    }

    private let size: CGFloat
    private let pointSize: CGFloat
    private let backgroundView: SurfaceView
    private let imageView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    init(
        symbolName: String,
        size: CGFloat = UITheme.Space.x4,
        pointSize: CGFloat? = nil,
        tintColor: NSColor = UITheme.Color.textSecondary,
        tooltip: String? = nil,
        onClick: (() -> Void)? = nil
    ) {
        self.size = size
        self.pointSize = pointSize ?? (size >= 32 ? 14 : 11)
        self.tintColor = tintColor
        self.onClick = onClick
        self.backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: size, height: size)))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)

        backgroundView.pin(to: self)

        imageView.image = UITheme.Symbol.image(symbolName, pointSize: self.pointSize, weight: .regular)
        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.addSubview(imageView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            imageView.centerXAnchor.constraint(equalTo: backgroundView.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor)
        ])

        self.toolTip = tooltip
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tooltip ?? symbolName)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    func setSymbol(_ symbolName: String) {
        imageView.image = UITheme.Symbol.image(symbolName, pointSize: pointSize, weight: .regular)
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
        guard isEnabled else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard isEnabled, wasPressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onClick?()
        }
    }

    private func updateAppearance() {
        alphaValue = isEnabled ? 1.0 : 0.35
        if !isEnabled {
            backgroundView.fillColor = .clear
        } else if isPressed {
            backgroundView.fillColor = UITheme.Color.surfaceActive
        } else if isHovered {
            backgroundView.fillColor = UITheme.Color.surfaceHover
        } else {
            backgroundView.fillColor = .clear
        }
        imageView.contentTintColor = (isHovered && isEnabled) ? UITheme.Color.textPrimary : tintColor
    }
}

final class LinearToggleSwitch: NSView {
    var isOn: Bool {
        didSet { updateAppearance() }
    }
    var isEnabled: Bool = true {
        didSet { updateAppearance() }
    }
    var onChange: ((Bool) -> Void)?

    private let track = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let thumb = SurfaceView(fillColor: .white, cornerRadius: 6)
    private var thumbLeadingConstraint: NSLayoutConstraint?
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(isOn: Bool = false, onChange: ((Bool) -> Void)? = nil) {
        self.isOn = isOn
        self.onChange = onChange
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: UITheme.Space.x4, height: UITheme.Space.x2)))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        track.pin(to: self)
        thumb.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(thumb)

        let leading = thumb.leadingAnchor.constraint(equalTo: track.leadingAnchor, constant: isOn ? 18 : 2)
        self.thumbLeadingConstraint = leading

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: UITheme.Space.x4),
            heightAnchor.constraint(equalToConstant: UITheme.Space.x2),
            thumb.widthAnchor.constraint(equalToConstant: 12),
            thumb.heightAnchor.constraint(equalToConstant: 12),
            thumb.centerYAnchor.constraint(equalTo: track.centerYAnchor),
            leading
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: UITheme.Space.x4, height: UITheme.Space.x2) }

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
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            isOn.toggle()
            onChange?(isOn)
        }
    }

    private func updateAppearance() {
        alphaValue = isEnabled ? 1.0 : 0.4
        thumbLeadingConstraint?.constant = isOn ? 18 : 2
        if isOn {
            track.fillColor = isHovered && isEnabled ? UITheme.Color.accentHover : UITheme.Color.accent
            track.borderColor = nil
            track.borderWidth = 0
        } else {
            track.fillColor = isHovered && isEnabled ? UITheme.Color.surfaceHover : UITheme.Color.surfaceActive
            track.borderColor = UITheme.Color.borderStrong
            track.borderWidth = 1
        }
        setAccessibilityValue(isOn)
    }
}

final class LinearSegmentedControl: NSView {
    var selectedIndex: Int {
        didSet { updateSegments() }
    }
    var isEnabled: Bool = true {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.4
            segments.forEach { $0.isEnabled = isEnabled }
        }
    }
    var onChange: ((Int) -> Void)?

    private let track = SurfaceView(
        fillColor: UITheme.Color.surface,
        borderColor: UITheme.Color.border,
        borderWidth: 1,
        cornerRadius: UITheme.Space.x1
    )
    private var segments: [SegmentItemView] = []

    init(items: [String], selectedIndex: Int = 0, compactPadding: Bool = false, onChange: ((Int) -> Void)? = nil) {
        self.selectedIndex = max(0, min(selectedIndex, max(0, items.count - 1)))
        self.onChange = onChange
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)

        track.pin(to: self)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.distribution = .fillEqually
        stack.pin(to: track)

        for (index, title) in items.enumerated() {
            let item = SegmentItemView(title: title, horizontalPadding: compactPadding ? UITheme.Space.x1 : UITheme.Space.x2) { [weak self] in
                guard let self, self.isEnabled, self.selectedIndex != index else { return }
                self.selectedIndex = index
                self.onChange?(index)
            }
            segments.append(item)
            stack.addArrangedSubview(item)
        }

        heightAnchor.constraint(equalToConstant: UITheme.Space.x4).isActive = true
        updateSegments()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateSegments() {
        for (index, segment) in segments.enumerated() {
            segment.isSelected = index == selectedIndex
        }
    }

    private final class SegmentItemView: NSView {
        var isSelected = false {
            didSet { updateAppearance() }
        }
        var isEnabled = true {
            didSet { updateAppearance() }
        }
        private let onSelect: () -> Void
        private let pill = SurfaceView(cornerRadius: UITheme.Space.x1)
        private let label: NSTextField
        private var trackingArea: NSTrackingArea?
        private var isHovered = false

        init(title: String, horizontalPadding: CGFloat, onSelect: @escaping () -> Void) {
            self.onSelect = onSelect
            self.label = UITheme.label(title, font: UITheme.Font.captionMedium)
            super.init(frame: .zero)

            pill.pin(to: self)
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            pill.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: horizontalPadding),
                label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -horizontalPadding),
                label.centerYAnchor.constraint(equalTo: pill.centerYAnchor)
            ])
            setAccessibilityElement(true)
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(title)
            updateAppearance()
        }

        required init?(coder: NSCoder) { fatalError() }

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
            updateAppearance()
        }

        override func mouseDown(with event: NSEvent) {}

        override func mouseUp(with event: NSEvent) {
            guard isEnabled else { return }
            let point = convert(event.locationInWindow, from: nil)
            if bounds.contains(point) {
                onSelect()
            }
        }

        private func updateAppearance() {
            if isSelected {
                pill.fillColor = UITheme.Color.canvas
                pill.borderColor = UITheme.Color.borderStrong
                pill.borderWidth = 1
                label.textColor = UITheme.Color.textPrimary
            } else {
                pill.fillColor = (isHovered && isEnabled) ? UITheme.Color.surfaceHover : .clear
                pill.borderColor = nil
                pill.borderWidth = 0
                label.textColor = (isHovered && isEnabled) ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
            }
        }
    }
}

final class MenuBarSchematicView: NSView {
    var displayMode: TuckDisplayMode = .floatingBar {
        didSet { needsDisplay = true }
    }
    var isHiddenState: Bool = true {
        didSet { needsDisplay = true }
    }
    var tuckedThumbnails: [NSImage] = [] {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawSchematic()
        }
    }

    private func aspectFitRect(for imageSize: NSSize, inside boundingRect: NSRect) -> NSRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return boundingRect }
        let scale = min(boundingRect.width / imageSize.width, boundingRect.height / imageSize.height)
        let drawW = imageSize.width * scale
        let drawH = imageSize.height * scale
        return NSRect(
            x: boundingRect.midX - drawW / 2,
            y: boundingRect.midY - drawH / 2,
            width: drawW,
            height: drawH
        )
    }

    private func drawSchematic() {
        let outerRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: UITheme.Space.x1, yRadius: UITheme.Space.x1)
        UITheme.Color.surface.setFill()
        outerPath.fill()
        UITheme.Color.border.setStroke()
        outerPath.stroke()

        NSGraphicsContext.saveGraphicsState()
        outerPath.addClip()

        // Top menu bar strip (32pt height)
        let barHeight: CGFloat = UITheme.Space.x4
        UITheme.Color.surfaceActive.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: barHeight).fill()
        UITheme.Color.border.setFill()
        NSRect(x: 0, y: barHeight - 1, width: bounds.width, height: 1).fill()

        // Left neutral menu bars (zero fabricated text)
        UITheme.Color.textMuted.withAlphaComponent(0.35).setFill()
        for (idx, width) in [16.0, 24.0, 24.0].enumerated() {
            let x = UITheme.Space.x2 + CGFloat(idx) * UITheme.Space.x4
            NSBezierPath(roundedRect: NSRect(x: x, y: 12, width: width, height: 8), xRadius: 4, yRadius: 4).fill()
        }

        // Right-side fixed system tray dots
        for offset in [UITheme.Space.x3, UITheme.Space.x5] {
            let dotRect = NSRect(x: bounds.width - offset, y: 12, width: 8, height: 8)
            NSBezierPath(roundedRect: dotRect, xRadius: 4, yRadius: 4).fill()
        }

        // BarTuck toggle chevron (arrow-only boundary)
        let toggleX = bounds.width - 80
        let toggleRect = NSRect(x: toggleX, y: 4, width: UITheme.Space.x3, height: UITheme.Space.x3)
        let toggleSymbol = isHiddenState ? "chevron.left" : "chevron.right"
        if let chevron = UITheme.Symbol.tinted(toggleSymbol, pointSize: 14, weight: .semibold, color: UITheme.Color.accent) {
            let sz = chevron.size
            chevron.draw(in: NSRect(x: toggleRect.midX - sz.width / 2, y: toggleRect.midY - sz.height / 2, width: sz.width, height: sz.height))
        }

        // Expanded icons appear directly to the left of the arrow (no dot separator)
        if !isHiddenState {
            let anchorX = toggleX - UITheme.Space.x3
            UITheme.Color.textPrimary.withAlphaComponent(0.35).setFill()
            for idx in 0..<4 {
                let slotRect = NSRect(
                    x: anchorX - CGFloat(idx) * UITheme.Space.x3,
                    y: UITheme.Space.x1,
                    width: UITheme.Space.x2,
                    height: UITheme.Space.x2
                )
                NSBezierPath(roundedRect: slotRect, xRadius: 4, yRadius: 4).fill()
            }
        }

        // Floating tuck bar overlay in floatingBar mode (centered in workspace)
        if displayMode == .floatingBar {
            let floatWidth = min(360, bounds.width - UITheme.Space.x4 * 2)
            let floatHeight: CGFloat = 56
            let floatX = round((bounds.width - floatWidth) / 2)
            let floatY = barHeight + round((bounds.height - barHeight - floatHeight) / 2)
            let floatRect = NSRect(x: floatX, y: floatY, width: floatWidth, height: floatHeight)

            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.14)
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.set()

            let floatPath = NSBezierPath(roundedRect: floatRect, xRadius: UITheme.Space.x1, yRadius: UITheme.Space.x1)
            UITheme.Color.popoverBackground.setFill()
            floatPath.fill()
            NSGraphicsContext.restoreGraphicsState()

            UITheme.Color.borderStrong.setStroke()
            floatPath.stroke()

            if tuckedThumbnails.isEmpty {
                let text = "暂无已收纳图标" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UITheme.Font.caption,
                    .foregroundColor: UITheme.Color.textMuted
                ]
                let size = text.size(withAttributes: attrs)
                text.draw(
                    at: NSPoint(x: floatRect.midX - size.width / 2, y: floatRect.midY - size.height / 2),
                    withAttributes: attrs
                )
            } else {
                let visible = Array(tuckedThumbnails.prefix(6))
                let itemSize: CGFloat = UITheme.Space.x4
                let gap: CGFloat = UITheme.Space.x2
                let totalWidth = CGFloat(visible.count) * itemSize + CGFloat(max(0, visible.count - 1)) * gap
                let startX = floatRect.midX - totalWidth / 2
                let y = floatRect.midY - itemSize / 2
                for (idx, image) in visible.enumerated() {
                    let tileRect = NSRect(x: startX + CGFloat(idx) * (itemSize + gap), y: y, width: itemSize, height: itemSize)
                    let drawRect = aspectFitRect(for: image.size, inside: tileRect)
                    image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                }
            }
        } else {
            let statusText = (isHiddenState ? "已收纳箭头左侧图标" : "已在菜单栏展开全部图标") as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UITheme.Font.caption,
                .foregroundColor: UITheme.Color.textMuted
            ]
            let size = statusText.size(withAttributes: attrs)
            statusText.draw(
                at: NSPoint(x: bounds.midX - size.width / 2, y: barHeight + (bounds.height - barHeight - size.height) / 2),
                withAttributes: attrs
            )
        }

        NSGraphicsContext.restoreGraphicsState()
    }
}
