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
        static let cardFill = dynamic(
            light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.74),
            dark: NSColor(srgbRed: 0.137, green: 0.145, blue: 0.165, alpha: 0.62)
        )
        static let rowHover = dynamic(
            light: NSColor.black.withAlphaComponent(0.035),
            dark: NSColor.white.withAlphaComponent(0.055)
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
        static let x7: CGFloat = 56
        static let x8: CGFloat = 64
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

    /// Remaps clashing edge-exposed achromatic glyphs in captured menu bar icons so
    /// white-on-light or dark-on-dark captures remain crisp without altering chromatic accents
    /// or interior highlights inside colorful icons.
    static func adaptCapturedMenuBarIcon(_ image: NSImage, for appearance: NSAppearance) -> NSImage {
        let isDarkBackground = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return image
        }
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 2, h >= 2 else { return image }

        let bpr = w * 4
        var pixels = [UInt8](repeating: 0, count: h * bpr)
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bpr,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let count = w * h
        var cls = [UInt8](repeating: 0, count: count)
        var clashCount = 0

        for y in 0..<h {
            let row = y * bpr
            for x in 0..<w {
                let idx = y * w + x
                let off = row + x * 4
                let a = pixels[off + 3]
                if a < 4 { continue }
                let af = Float(a) / 255.0
                let r = min(1.0, (Float(pixels[off]) / 255.0) / af)
                let g = min(1.0, (Float(pixels[off + 1]) / 255.0) / af)
                let b = min(1.0, (Float(pixels[off + 2]) / 255.0) / af)
                let chroma = max(r, max(g, b)) - min(r, min(g, b))
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                if chroma < 0.16 && (isDarkBackground ? (luma < 0.38) : (luma > 0.62)) {
                    cls[idx] = 1
                    clashCount += 1
                } else {
                    cls[idx] = 2
                }
            }
        }

        guard clashCount > 0 else { return image }

        var visited = [Bool](repeating: false, count: count)
        var shouldRemap = [Bool](repeating: false, count: count)
        var queue = [Int]()
        queue.reserveCapacity(256)

        for start in 0..<count where cls[start] == 1 && !visited[start] {
            queue.removeAll(keepingCapacity: true)
            var component = [Int]()
            visited[start] = true
            queue.append(start)
            var head = 0
            var borderTransparent = 0
            var borderNonClash = 0

            while head < queue.count {
                let cur = queue[head]
                head += 1
                component.append(cur)
                let cx = cur % w
                let cy = cur / w

                for dy in -1...1 {
                    for dx in -1...1 {
                        if dx == 0 && dy == 0 { continue }
                        let nx = cx + dx
                        let ny = cy + dy
                        if nx < 0 || nx >= w || ny < 0 || ny >= h {
                            borderTransparent += 1
                            continue
                        }
                        let nidx = ny * w + nx
                        let nc = cls[nidx]
                        if nc == 1 {
                            if !visited[nidx] {
                                visited[nidx] = true
                                queue.append(nidx)
                            }
                        } else if nc == 0 || pixels[nidx * 4 + 3] < 16 {
                            borderTransparent += 1
                        } else {
                            borderNonClash += 1
                        }
                    }
                }
            }

            let total = borderTransparent + borderNonClash
            if total > 0 && Float(borderTransparent) / Float(total) >= 0.55 {
                for idx in component {
                    shouldRemap[idx] = true
                }
            }
        }

        let targetR: Float = isDarkBackground ? 0.949 : 0.086
        let targetG: Float = isDarkBackground ? 0.953 : 0.094
        let targetB: Float = isDarkBackground ? 0.965 : 0.114

        var changed = false
        for idx in 0..<count where shouldRemap[idx] {
            let off = idx * 4
            let a = pixels[off + 3]
            let af = Float(a) / 255.0
            let r = min(1.0, (Float(pixels[off]) / 255.0) / af)
            let g = min(1.0, (Float(pixels[off + 1]) / 255.0) / af)
            let b = min(1.0, (Float(pixels[off + 2]) / 255.0) / af)
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let inv = 1.0 - luma
            let nr = isDarkBackground ? max(targetR * 0.85, min(1.0, inv)) : min(0.38, max(targetR, inv))
            let ng = isDarkBackground ? max(targetG * 0.85, min(1.0, inv)) : min(0.40, max(targetG, inv))
            let nb = isDarkBackground ? max(targetB * 0.85, min(1.0, inv)) : min(0.44, max(targetB, inv))

            pixels[off] = UInt8(max(0, min(255, (nr * af * 255.0).rounded())))
            pixels[off + 1] = UInt8(max(0, min(255, (ng * af * 255.0).rounded())))
            pixels[off + 2] = UInt8(max(0, min(255, (nb * af * 255.0).rounded())))
            changed = true
        }

        guard changed, let adaptedCG = ctx.makeImage() else { return image }
        return NSImage(cgImage: adaptedCG, size: image.size)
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

    /// Vertical stack whose children always fill the stack's width.
    static func column(_ views: [NSView], spacing: CGFloat = Space.x1) -> NSStackView {
        let stack = stack(views, orientation: .vertical, spacing: spacing, alignment: .leading)
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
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

@MainActor
protocol HoverTrackable: NSView {
    func setHovered(_ hovered: Bool)
}

final class VerticalListScrollView: NSScrollView {
    private let documentContainer = FlippedView(frame: NSRect(x: 0, y: 0, width: 480, height: 480))
    private let stackView = NSStackView()
    private var emptyView: NSView?
    private var hoverTrackingArea: NSTrackingArea?
    private weak var observedWindow: NSWindow?

    var rowSpacing: CGFloat {
        get { stackView.spacing }
        set { stackView.spacing = newValue }
    }

    var listInsets: NSEdgeInsets {
        get { stackView.edgeInsets }
        set { stackView.edgeInsets = newValue }
    }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    init(rowSpacing: CGFloat = 0, listInsets: NSEdgeInsets = NSEdgeInsets(), maxContentWidth: CGFloat? = nil) {
        super.init(frame: .zero)
        super.scrollerStyle = .overlay
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        borderType = .noBorder

        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.distribution = .fill
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets()
        stackView.spacing = rowSpacing
        stackView.edgeInsets = listInsets
        stackView.translatesAutoresizingMaskIntoConstraints = false

        documentContainer.translatesAutoresizingMaskIntoConstraints = true
        documentContainer.addSubview(stackView)
        if let maxContentWidth {
            let preferredWidth = stackView.widthAnchor.constraint(equalTo: documentContainer.widthAnchor)
            preferredWidth.priority = .init(900)
            NSLayoutConstraint.activate([
                stackView.centerXAnchor.constraint(equalTo: documentContainer.centerXAnchor),
                stackView.widthAnchor.constraint(lessThanOrEqualToConstant: maxContentWidth),
                stackView.leadingAnchor.constraint(greaterThanOrEqualTo: documentContainer.leadingAnchor),
                stackView.trailingAnchor.constraint(lessThanOrEqualTo: documentContainer.trailingAnchor),
                preferredWidth,
                stackView.topAnchor.constraint(equalTo: documentContainer.topAnchor)
            ])
        } else {
            let trailingConstraint = stackView.trailingAnchor.constraint(equalTo: documentContainer.trailingAnchor)
            trailingConstraint.priority = .init(999)
            NSLayoutConstraint.activate([
                stackView.leadingAnchor.constraint(equalTo: documentContainer.leadingAnchor),
                trailingConstraint,
                stackView.topAnchor.constraint(equalTo: documentContainer.topAnchor)
            ])
        }

        documentView = documentContainer

        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollHoverChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: contentView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollHoverChange(_:)),
            name: NSScrollView.didEndLiveScrollNotification,
            object: self
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let observedWindow {
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didResignKeyNotification,
                object: observedWindow
            )
            self.observedWindow = nil
        }
        if newWindow == nil {
            clearHoverStates()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        super.scrollerStyle = .overlay
        if let window {
            observedWindow = window
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowDidResignKey(_:)),
                name: NSWindow.didResignKeyNotification,
                object: window
            )
        }
    }

    override func layout() {
        super.layout()
        updateDocumentFrame()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
            self.hoverTrackingArea = nil
        }
        let area = NSTrackingArea(
            rect: contentView.frame,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        syncHoverStates()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        syncHoverStates()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHoverStates()
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        syncHoverStates()
    }

    @objc private func handleScrollHoverChange(_ notification: Notification) {
        syncHoverStates()
    }

    @objc private func handleWindowDidResignKey(_ notification: Notification) {
        clearHoverStates()
    }

    func syncHoverStates() {
        guard let window, window.isVisible else {
            clearHoverStates()
            return
        }
        let screenPoint = NSEvent.mouseLocation
        guard NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber else {
            clearHoverStates()
            return
        }
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let clipPoint = contentView.convert(windowPoint, from: nil)
        guard contentView.bounds.contains(clipPoint) else {
            clearHoverStates()
            return
        }
        syncHover(in: documentContainer, windowPoint: windowPoint)
    }

    func clearHoverStates() {
        clearHover(in: documentContainer)
    }

    private func syncHover(in view: NSView, windowPoint: NSPoint) {
        if let trackable = view as? HoverTrackable {
            let localPoint = view.convert(windowPoint, from: nil)
            let activeRect = view.bounds.intersection(view.visibleRect)
            trackable.setHovered(!view.isHiddenOrHasHiddenAncestor && !activeRect.isNull && activeRect.contains(localPoint))
        }
        for child in view.subviews {
            syncHover(in: child, windowPoint: windowPoint)
        }
    }

    private func clearHover(in view: NSView) {
        if let trackable = view as? HoverTrackable {
            trackable.setHovered(false)
        }
        for child in view.subviews {
            clearHover(in: child)
        }
    }

    func reload(rows: [NSView], emptyView: NSView? = nil, preserveScroll: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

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
            let insets = stackView.edgeInsets
            for row in rows {
                stackView.addArrangedSubview(row)
                row.translatesAutoresizingMaskIntoConstraints = false
                row.widthAnchor.constraint(
                    equalTo: stackView.widthAnchor,
                    constant: -(insets.left + insets.right)
                ).isActive = true
            }
        }

        updateDocumentFrame()
        tile()

        if preserveScroll {
            let maxY = max(0, documentContainer.frame.height - contentView.bounds.height)
            contentView.scroll(to: NSPoint(x: 0, y: min(max(0, savedY), maxY)))
        } else {
            contentView.scroll(to: .zero)
        }
        reflectScrolledClipView(contentView)
        syncHoverStates()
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
        syncHoverStates()
    }

    private func updateDocumentFrame() {
        let viewportSize = contentSize
        let width = viewportSize.width > 1 ? viewportSize.width : max(480, documentContainer.frame.width)
        if abs(documentContainer.frame.width - width) > 0.5 {
            documentContainer.frame.size.width = width
        }
        documentContainer.layoutSubtreeIfNeeded()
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

// MARK: - Controls

/// Flat Linear-style push button without gradients or drop shadows.
@MainActor
final class ActionButton: NSView, HoverTrackable {
    enum Style {
        case primary
        case secondary
        case ghost
    }

    var onClick: (() -> Void)?
    var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            setAccessibilityEnabled(isEnabled)
            updateAppearance()
        }
    }
    var style: Style {
        didSet { updateAppearance() }
    }
    var title: String {
        didSet {
            titleLabel.stringValue = title
            setAccessibilityTitle(title)
            setAccessibilityLabel(title)
            invalidateIntrinsicContentSize()
        }
    }

    private let compact: Bool
    private let backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let contentStack: NSStackView
    private var symbolName: String?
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
        self.symbolName = symbolName
        self.onClick = onClick
        self.titleLabel = UITheme.label(title, font: compact ? UITheme.Font.captionMedium : UITheme.Font.bodyMedium)
        self.contentStack = UITheme.stack([], orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)
        super.init(frame: .zero)

        backgroundView.pin(to: self)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        if let symbolName, let image = Self.symbol(symbolName, compact: compact) {
            iconView.image = image
            iconView.isHidden = false
        } else {
            iconView.isHidden = true
        }

        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.addSubview(contentStack)

        let height = compact ? UITheme.Space.x3 : UITheme.Space.x4
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            contentStack.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor, constant: UITheme.Space.x2),
            contentStack.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor, constant: -UITheme.Space.x2),
            contentStack.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityTitle(title)
        setAccessibilityLabel(title)
        setAccessibilityEnabled(isEnabled)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let height = compact ? UITheme.Space.x3 : UITheme.Space.x4
        let contentWidth = contentStack.fittingSize.width
        return NSSize(width: ceil(contentWidth + UITheme.Space.x2 * 2), height: height)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    func setSymbol(_ symbolName: String?) {
        self.symbolName = symbolName
        if let symbolName, let image = Self.symbol(symbolName, compact: compact) {
            iconView.image = image
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
        invalidateIntrinsicContentSize()
        updateAppearance()
    }

    func setHovered(_ hovered: Bool) {
        let effective = hovered && isEnabled
        if !effective { isPressed = false }
        guard isHovered != effective else { return }
        isHovered = effective
        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        if enclosingScrollView is VerticalListScrollView { return }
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
        if let list = enclosingScrollView as? VerticalListScrollView {
            list.syncHoverStates()
            return
        }
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        if let list = enclosingScrollView as? VerticalListScrollView {
            list.syncHoverStates()
            return
        }
        isPressed = false
        setHovered(false)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if isPressed != inside {
            isPressed = inside
            updateAppearance()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        let point = convert(event.locationInWindow, from: nil)
        isHovered = isEnabled && bounds.contains(point)
        updateAppearance()
        if isEnabled, wasPressed, bounds.contains(point) {
            onClick?()
        }
    }

    private static func symbol(_ name: String, compact: Bool) -> NSImage? {
        UITheme.Symbol.image(name, pointSize: compact ? 11 : 13, weight: .medium)
    }

    private func updateAppearance() {
        alphaValue = isEnabled ? 1.0 : 0.45
        switch style {
        case .primary:
            backgroundView.borderColor = nil
            backgroundView.borderWidth = 0
            backgroundView.fillColor = (isHovered || isPressed) ? UITheme.Color.accentHover : UITheme.Color.accent
            titleLabel.textColor = UITheme.Color.accentText
            iconView.contentTintColor = UITheme.Color.accentText

        case .secondary:
            backgroundView.borderColor = UITheme.Color.borderStrong
            backgroundView.borderWidth = 1
            if isPressed {
                backgroundView.fillColor = UITheme.Color.surfaceActive
            } else if isHovered {
                backgroundView.fillColor = UITheme.Color.surfaceHover
            } else {
                backgroundView.fillColor = UITheme.Color.surface
            }
            titleLabel.textColor = UITheme.Color.textPrimary
            iconView.contentTintColor = (isHovered || isPressed) ? UITheme.Color.textPrimary : UITheme.Color.textSecondary

        case .ghost:
            backgroundView.borderColor = nil
            backgroundView.borderWidth = 0
            if isPressed {
                backgroundView.fillColor = UITheme.Color.surfaceActive
            } else if isHovered {
                backgroundView.fillColor = UITheme.Color.rowHover
            } else {
                backgroundView.fillColor = .clear
            }
            let fg = (isHovered || isPressed) ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
            titleLabel.textColor = fg
            iconView.contentTintColor = fg
        }
    }
}

/// Borderless icon-only push button, used for header and row accessories.
@MainActor
final class IconActionButton: NSView, HoverTrackable {
    var onClick: (() -> Void)?
    var isEnabled: Bool = true {
        didSet {
            button.isEnabled = isEnabled
            if !isEnabled {
                setHovered(false)
            }
        }
    }
    var tintColor: NSColor {
        didSet { button.contentTintColor = tintColor }
    }

    private let size: CGFloat
    private let pointSize: CGFloat
    private let backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let button = NSButton()
    private var symbolName: String
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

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
        self.symbolName = symbolName
        self.onClick = onClick
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: size, height: size)))

        backgroundView.pin(to: self)

        button.isBordered = false
        button.bezelStyle = .push
        button.imagePosition = .imageOnly
        button.contentTintColor = tintColor
        button.toolTip = tooltip
        button.image = Self.symbol(symbolName, pointSize: self.pointSize)
        button.target = self
        button.action = #selector(handleTap)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: size),
            button.heightAnchor.constraint(equalToConstant: size)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    func setHovered(_ hovered: Bool) {
        let effective = hovered && isEnabled
        guard isHovered != effective else { return }
        isHovered = effective
        backgroundView.fillColor = effective ? UITheme.Color.rowHover : .clear
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        if enclosingScrollView is VerticalListScrollView { return }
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
        if let list = enclosingScrollView as? VerticalListScrollView {
            list.syncHoverStates()
            return
        }
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        if let list = enclosingScrollView as? VerticalListScrollView {
            list.syncHoverStates()
            return
        }
        setHovered(false)
    }

    func setSymbol(_ symbolName: String) {
        self.symbolName = symbolName
        button.image = Self.symbol(symbolName, pointSize: pointSize)
    }

    private static func symbol(_ name: String, pointSize: CGFloat) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        return image?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        )
    }

    @objc private func handleTap() {
        onClick?()
    }
}

/// `NSSwitch` in a container so the row layout can keep treating it as a plain view.
@MainActor
final class LinearToggleSwitch: NSView {
    var isOn: Bool {
        get { control.state == .on }
        set { control.state = newValue ? .on : .off }
    }
    var isEnabled: Bool = true {
        didSet { control.isEnabled = isEnabled }
    }
    var onChange: ((Bool) -> Void)?

    private let control = NSSwitch()

    init(isOn: Bool = false, onChange: ((Bool) -> Void)? = nil) {
        self.onChange = onChange
        super.init(frame: .zero)
        control.state = isOn ? .on : .off
        control.controlSize = .small
        control.target = self
        control.action = #selector(handleChange)
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        control.pin(to: self)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { control.intrinsicContentSize }

    @objc private func handleChange() {
        onChange?(control.state == .on)
    }
}

/// Borderless inline list picker matching macOS System Settings row pop-up style.
@MainActor
final class LinearPopUpButton: NSView, HoverTrackable {
    var selectedIndex: Int {
        get { button.indexOfSelectedItem }
        set {
            guard button.numberOfItems > 0 else { return }
            button.selectItem(at: max(0, min(newValue, button.numberOfItems - 1)))
            button.sizeToFit()
            invalidateIntrinsicContentSize()
        }
    }
    var isEnabled: Bool = true {
        didSet {
            button.isEnabled = isEnabled
            if !isEnabled {
                setHovered(false)
            }
        }
    }
    var onChange: ((Int) -> Void)?

    private let backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let button = NSPopUpButton(frame: .zero, pullsDown: false)
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(items: [String], selectedIndex: Int = 0, onChange: ((Int) -> Void)? = nil) {
        self.onChange = onChange
        super.init(frame: .zero)

        backgroundView.pin(to: self)

        button.isBordered = false
        button.controlSize = .regular
        button.font = UITheme.Font.body
        button.alignment = .right
        button.autoenablesItems = false
        button.addItems(withTitles: items)
        if !items.isEmpty {
            button.selectItem(at: max(0, min(selectedIndex, items.count - 1)))
        }
        button.target = self
        button.action = #selector(handleChange)
        button.sizeToFit()
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: UITheme.Space.x4),
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UITheme.Space.x1),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: button.intrinsicContentSize.width + UITheme.Space.x1, height: UITheme.Space.x4)
    }

    func setHovered(_ hovered: Bool) {
        let effective = hovered && isEnabled
        guard isHovered != effective else { return }
        isHovered = effective
        backgroundView.fillColor = effective ? UITheme.Color.rowHover : .clear
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        if enclosingScrollView is VerticalListScrollView { return }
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
        if let list = enclosingScrollView as? VerticalListScrollView {
            list.syncHoverStates()
            return
        }
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        if let list = enclosingScrollView as? VerticalListScrollView {
            list.syncHoverStates()
            return
        }
        setHovered(false)
    }

    @objc private func handleChange() {
        button.sizeToFit()
        invalidateIntrinsicContentSize()
        onChange?(button.indexOfSelectedItem)
        (enclosingScrollView as? VerticalListScrollView)?.syncHoverStates()
    }
}

final class MenuBarSchematicView: NSView {
    struct Thumbnail {
        let image: NSImage
        let isCaptured: Bool
    }

    var displayMode: TuckDisplayMode = .inlineExpand {
        didSet { needsDisplay = true }
    }
    var isHiddenState: Bool = true {
        didSet { needsDisplay = true }
    }
    var hiddenCount: Int = 0 {
        didSet { needsDisplay = true }
    }
    var tuckedThumbnails: [Thumbnail] = [] {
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
            let floatHeight: CGFloat = UITheme.Space.x6
            let floatX = round((bounds.width - floatWidth) / 2)
            let floatY = barHeight + round((bounds.height - barHeight - floatHeight) / 2)
            let floatRect = NSRect(x: floatX, y: floatY, width: floatWidth, height: floatHeight).insetBy(dx: 0.5, dy: 0.5)

            let floatPath = NSBezierPath(roundedRect: floatRect, xRadius: UITheme.Space.x1, yRadius: UITheme.Space.x1)
            UITheme.Color.popoverBackground.setFill()
            floatPath.fill()
            UITheme.Color.borderStrong.setStroke()
            floatPath.stroke()

            if tuckedThumbnails.isEmpty {
                let text = "未选择隐藏图标" as NSString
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
                let targetHeight: CGFloat = UITheme.Space.x2
                let maxItemWidth: CGFloat = UITheme.Space.x8
                let gap: CGFloat = UITheme.Space.x2
                let maxTotalWidth = max(0, floatRect.width - UITheme.Space.x4)

                var fitted: [(image: NSImage, size: NSSize)] = []
                var usedWidth: CGFloat = 0
                for thumb in tuckedThumbnails {
                    let image = thumb.isCaptured
                        ? UITheme.adaptCapturedMenuBarIcon(thumb.image, for: effectiveAppearance)
                        : thumb.image
                    guard image.size.width > 0, image.size.height > 0 else { continue }
                    let heightScale = targetHeight / image.size.height
                    let rawW = image.size.width * heightScale
                    let scale = rawW > maxItemWidth ? (maxItemWidth / image.size.width) : heightScale
                    let drawSize = NSSize(
                        width: round(image.size.width * scale),
                        height: round(image.size.height * scale)
                    )
                    let step = (fitted.isEmpty ? 0 : gap) + drawSize.width
                    guard usedWidth + step <= maxTotalWidth else { break }
                    usedWidth += step
                    fitted.append((image, drawSize))
                }

                var curX = round(floatRect.midX - usedWidth / 2)
                for entry in fitted {
                    let drawRect = NSRect(
                        x: round(curX),
                        y: round(floatRect.midY - entry.size.height / 2),
                        width: entry.size.width,
                        height: entry.size.height
                    )
                    entry.image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                    curX += entry.size.width + gap
                }
            }
        } else {
            let statusText: NSString
            if isHiddenState {
                statusText = (hiddenCount > 0 ? "已隐藏 \(hiddenCount) 个图标" : "未选择隐藏图标") as NSString
            } else {
                statusText = "已在菜单栏展开全部图标" as NSString
            }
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
