import AppKit

// MARK: - Section

/// Flat Linear-style section: quiet caption header above hairline-separated rows on canvas.
@MainActor
final class FormSectionView: NSView {
    private(set) var trailingLabel: NSTextField?

    init(title: String? = nil, trailingText: String? = nil, rows: [NSView]) {
        super.init(frame: .zero)

        var children: [NSView] = []

        if title != nil || trailingText != nil {
            var headerViews: [NSView] = []
            if let title {
                headerViews.append(UITheme.label(title, font: UITheme.Font.captionMedium, color: UITheme.Color.textMuted))
            }
            headerViews.append(UITheme.spacer())
            if let trailingText {
                let label = UITheme.label(trailingText, font: UITheme.Font.captionTabular, color: UITheme.Color.textMuted)
                trailingLabel = label
                headerViews.append(label)
            }
            let headerRow = UITheme.stack(headerViews, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)
            let headerContainer = NSView()
            headerRow.pin(
                to: headerContainer,
                insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
            )
            children.append(headerContainer)
        }

        if !rows.isEmpty {
            var listChildren: [NSView] = [HairlineView(orientation: .horizontal)]
            for (index, row) in rows.enumerated() {
                if index > 0 {
                    listChildren.append(HairlineView(orientation: .horizontal))
                }
                listChildren.append(row)
            }
            listChildren.append(HairlineView(orientation: .horizontal))
            children.append(UITheme.column(listChildren, spacing: 0))
        }

        let stack = UITheme.column(children, spacing: UITheme.Space.x1)
        stack.pin(to: self)
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Row

@MainActor
final class FormRowView: NSView, HoverTrackable {
    private let background = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let onClick: (() -> Void)?
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(
        title: String,
        leadingSymbol: String? = nil,
        value: String? = nil,
        control: NSView? = nil,
        trailingSymbol: String? = nil,
        onClick: (() -> Void)? = nil
    ) {
        self.onClick = onClick
        super.init(frame: .zero)

        background.pin(to: self)

        var arranged: [NSView] = []
        if let leadingSymbol {
            let iconView = NSImageView()
            iconView.image = UITheme.Symbol.image(leadingSymbol, pointSize: 14, weight: .regular)
            iconView.contentTintColor = UITheme.Color.textSecondary
            iconView.imageScaling = .scaleProportionallyDown
            iconView.setContentHuggingPriority(.required, for: .horizontal)
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: UITheme.Space.x2),
                iconView.heightAnchor.constraint(equalToConstant: UITheme.Space.x2)
            ])
            arranged.append(iconView)
        }

        let titleLabel = UITheme.label(title, font: UITheme.Font.body, color: UITheme.Color.textPrimary)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        arranged.append(titleLabel)
        arranged.append(UITheme.spacer())

        if let value {
            let valueLabel = UITheme.label(value, font: UITheme.Font.caption, color: UITheme.Color.textMuted)
            valueLabel.alignment = .right
            valueLabel.lineBreakMode = .byTruncatingMiddle
            valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            arranged.append(valueLabel)
        }
        if let control {
            arranged.append(control)
        }
        if let trailingSymbol {
            let trailingIcon = NSImageView()
            trailingIcon.image = UITheme.Symbol.image(trailingSymbol, pointSize: 11, weight: .semibold)
            trailingIcon.contentTintColor = UITheme.Color.textMuted
            trailingIcon.setContentHuggingPriority(.required, for: .horizontal)
            arranged.append(trailingIcon)
        }

        let row = UITheme.stack(arranged, orientation: .horizontal, spacing: UITheme.Space.x2, alignment: .centerY)
        row.pin(
            to: background,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )
        heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true

        if onClick != nil {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(title)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setHovered(_ hovered: Bool) {
        let effective = hovered && onClick != nil
        guard isHovered != effective else { return }
        isHovered = effective
        background.fillColor = effective ? UITheme.Color.rowHover : .clear
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        guard onClick != nil, !(enclosingScrollView is VerticalListScrollView) else { return }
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

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard let onClick else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) { onClick() }
    }
}
