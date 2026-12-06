import AppKit

/// Flat Linear-style sidebar: brand header, navigation list, quiet status footer.
@MainActor
final class SidebarViewController: NSViewController {
    var onSelect: ((MainContentViewController.Tab) -> Void)?

    private var rows: [SidebarRowView] = []
    private let statusDot = StatusDotView(isActive: false)
    private let statusLabel = UITheme.label("", font: UITheme.Font.captionMedium, color: UITheme.Color.textSecondary)
    private var selectedTab: MainContentViewController.Tab = .overview

    override func loadView() {
        view = SurfaceView(fillColor: UITheme.Color.surface)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        updateStatus(tuckedCount: 0, isTucked: false)
        setSelected(selectedTab)
    }

    func setSelected(_ tab: MainContentViewController.Tab) {
        selectedTab = tab
        rows.forEach { $0.isSelected = ($0.tab == tab) }
    }

    func updateStatus(tuckedCount: Int, isTucked: Bool) {
        statusDot.isActive = isTucked
        if isTucked {
            statusLabel.stringValue = tuckedCount > 0 ? "已收纳 \(tuckedCount) 项" : "已收纳"
        } else {
            statusLabel.stringValue = "已展开"
        }
    }

    private func buildInterface() {
        let brand = BrandMarkView(size: UITheme.Space.x3)
        NSLayoutConstraint.activate([
            brand.widthAnchor.constraint(equalToConstant: UITheme.Space.x3),
            brand.heightAnchor.constraint(equalToConstant: UITheme.Space.x3)
        ])
        let brandTitle = UITheme.label("BarTuck", font: UITheme.Font.heading, color: UITheme.Color.textPrimary)
        let brandRow = UITheme.stack(
            [brand, brandTitle, UITheme.spacer()],
            orientation: .horizontal,
            spacing: UITheme.Space.x1,
            alignment: .centerY
        )
        let brandContainer = NSView()
        brandRow.pin(
            to: brandContainer,
            insets: NSEdgeInsets(
                top: UITheme.Space.x5,
                left: UITheme.Space.x2,
                bottom: UITheme.Space.x3,
                right: UITheme.Space.x2
            )
        )

        rows = MainContentViewController.Tab.allCases.map { tab in
            SidebarRowView(tab: tab) { [weak self] in
                self?.onSelect?(tab)
            }
        }
        let navStack = UITheme.column(rows, spacing: UITheme.Space.x1)
        let navContainer = NSView()
        navStack.pin(
            to: navContainer,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )

        let statusRow = UITheme.stack(
            [statusDot, statusLabel, UITheme.spacer()],
            orientation: .horizontal,
            spacing: UITheme.Space.x1,
            alignment: .centerY
        )
        let statusContainer = NSView()
        statusRow.pin(
            to: statusContainer,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x2, bottom: 0, right: UITheme.Space.x2)
        )
        statusContainer.heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true

        let root = UITheme.stack(
            [brandContainer, navContainer, UITheme.spacer(), HairlineView(orientation: .horizontal), statusContainer],
            orientation: .vertical,
            spacing: 0,
            alignment: .width
        )
        root.pin(to: view)
    }
}

@MainActor
private final class SidebarRowView: NSView {
    let tab: MainContentViewController.Tab
    var isSelected = false {
        didSet { updateAppearance() }
    }

    private let onSelect: () -> Void
    private let background = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(tab: MainContentViewController.Tab, onSelect: @escaping () -> Void) {
        self.tab = tab
        self.onSelect = onSelect
        self.titleLabel = UITheme.label(tab.title, font: UITheme.Font.bodyMedium)
        super.init(frame: .zero)

        background.pin(to: self)
        iconView.image = UITheme.Symbol.image(tab.symbolName, pointSize: 14, weight: .regular)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: UITheme.Space.x2),
            iconView.heightAnchor.constraint(equalToConstant: UITheme.Space.x2)
        ])

        let row = UITheme.stack(
            [iconView, titleLabel, UITheme.spacer()],
            orientation: .horizontal,
            spacing: UITheme.Space.x1,
            alignment: .centerY
        )
        row.pin(
            to: background,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )
        heightAnchor.constraint(equalToConstant: UITheme.Space.x4).isActive = true

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tab.title)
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
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) { onSelect() }
    }

    private func updateAppearance() {
        if isSelected {
            background.fillColor = UITheme.Color.accentSubtle
            iconView.contentTintColor = UITheme.Color.accent
            titleLabel.textColor = UITheme.Color.textPrimary
        } else {
            background.fillColor = isHovered ? UITheme.Color.rowHover : .clear
            iconView.contentTintColor = isHovered ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
            titleLabel.textColor = isHovered ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
        }
    }
}
