import AppKit

final class MainWindowController: NSWindowController {
    private static let autosaveName = "BarTuckMainWindow"

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "BarTuck"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = UITheme.Color.canvas
        window.minSize = NSSize(width: 640, height: 520)
        window.isReleasedWhenClosed = false
        window.contentViewController = MainContentViewController()
        if !window.setFrameUsingName(Self.autosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.autosaveName)
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class MainContentViewController: NSViewController {
    enum Tab: Int, CaseIterable {
        case overview
        case settings
        case permissions

        var title: String {
            switch self {
            case .overview: "概览"
            case .settings: "偏好设置"
            case .permissions: "系统权限"
            }
        }

        var symbolName: String {
            switch self {
            case .overview: "menubar.rectangle"
            case .settings: "slider.horizontal.3"
            case .permissions: "lock.shield"
            }
        }
    }

    private let preferences = PreferencesStore.shared
    private let manager = MenuBarManager.shared

    private var activeTab: Tab = .overview
    private var navButtons: [SidebarNavItem] = []

    private let sidebarStatusDot = StatusDotView(isActive: false)
    private let sidebarStatusLabel = UITheme.label("", font: UITheme.Font.captionMedium, color: UITheme.Color.textSecondary)
    private lazy var sidebarQuickToggle = IconActionButton(
        symbolName: "chevron.left",
        size: UITheme.Space.x4,
        pointSize: 14,
        tintColor: UITheme.Color.textSecondary,
        tooltip: "收纳 / 展开"
    ) { [weak self] in
        self?.handlePrimaryToolbarAction()
    }

    private let workspaceTitleLabel = UITheme.label("", font: UITheme.Font.heading, color: UITheme.Color.textPrimary)
    private lazy var primaryActionButton = ActionButton(title: "立即收纳", style: .primary) { [weak self] in
        self?.handlePrimaryToolbarAction()
    }
    private let workspaceScrollView = VerticalListScrollView(
        rowSpacing: UITheme.Space.x3,
        listInsets: NSEdgeInsets(
            top: UITheme.Space.x3,
            left: UITheme.Space.x3,
            bottom: UITheme.Space.x3,
            right: UITheme.Space.x3
        )
    )

    private var observers: [NSObjectProtocol] = []
    private var isPermissionPolling = false
    private var isViewVisible = false

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = SurfaceView(fillColor: UITheme.Color.canvas)
        root.frame = NSRect(x: 0, y: 0, width: 720, height: 560)
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        reloadAll(preserveScroll: false)

        observers.append(NotificationCenter.default.addObserver(
            forName: .tuckStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadAll(preserveScroll: true) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .preferencesDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadAll(preserveScroll: true) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .permissionsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadAll(preserveScroll: true) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadAll(preserveScroll: true) }
        })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        isViewVisible = true
        syncPermissionPolling()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        isViewVisible = false
        syncPermissionPolling()
    }

    isolated deinit {
        if isPermissionPolling {
            PermissionManager.endPolling()
        }
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func syncPermissionPolling() {
        let shouldPoll = isViewVisible && activeTab == .permissions
        if shouldPoll && !isPermissionPolling {
            isPermissionPolling = true
            PermissionManager.beginPolling()
        } else if !shouldPoll && isPermissionPolling {
            isPermissionPolling = false
            PermissionManager.endPolling()
        }
    }

    private func buildInterface() {
        let sidebar = makeSidebar()
        let workspace = makeWorkspace()

        let splitRow = UITheme.stack(
            [sidebar, HairlineView(orientation: .vertical), workspace],
            orientation: .horizontal,
            spacing: 0,
            alignment: .top
        )
        splitRow.pin(to: view)
        NSLayoutConstraint.activate([
            sidebar.heightAnchor.constraint(equalTo: splitRow.heightAnchor),
            workspace.heightAnchor.constraint(equalTo: splitRow.heightAnchor)
        ])
    }

    private func makeSidebar() -> NSView {
        let sidebar = SurfaceView(fillColor: UITheme.Color.surface)
        sidebar.widthAnchor.constraint(equalToConstant: 200).isActive = true

        let brand = BrandMarkView(size: UITheme.Space.x5)
        NSLayoutConstraint.activate([
            brand.widthAnchor.constraint(equalToConstant: UITheme.Space.x5),
            brand.heightAnchor.constraint(equalToConstant: UITheme.Space.x5)
        ])
        let title = UITheme.label("BarTuck", font: UITheme.Font.title, color: UITheme.Color.textPrimary)
        let brandRow = UITheme.stack([brand, title, UITheme.spacer()], orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)
        let brandContainer = NSView()
        brandRow.pin(
            to: brandContainer,
            insets: NSEdgeInsets(
                top: UITheme.Space.x6,
                left: UITheme.Space.x2,
                bottom: UITheme.Space.x3,
                right: UITheme.Space.x2
            )
        )

        navButtons = Tab.allCases.map { tab in
            SidebarNavItem(tab: tab) { [weak self] in
                self?.selectTab(tab)
            }
        }
        let navStack = UITheme.stack(navButtons, orientation: .vertical, spacing: UITheme.Space.x1, alignment: .width)
        let navContainer = NSView()
        navStack.pin(
            to: navContainer,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )

        let statusRow = UITheme.stack(
            [sidebarStatusDot, sidebarStatusLabel, UITheme.spacer(), sidebarQuickToggle],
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
            [
                brandContainer,
                navContainer,
                UITheme.spacer(),
                HairlineView(orientation: .horizontal),
                statusContainer
            ],
            orientation: .vertical,
            spacing: 0,
            alignment: .width
        )
        root.pin(to: sidebar)
        return sidebar
    }

    private func makeWorkspace() -> NSView {
        let workspace = SurfaceView(fillColor: UITheme.Color.canvas)

        let topBarRow = UITheme.stack(
            [workspaceTitleLabel, UITheme.spacer(), primaryActionButton],
            orientation: .horizontal,
            spacing: UITheme.Space.x2,
            alignment: .centerY
        )
        let topBar = NSView()
        topBarRow.pin(
            to: topBar,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x3, bottom: 0, right: UITheme.Space.x3)
        )
        topBar.heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true

        let root = UITheme.stack(
            [topBar, HairlineView(orientation: .horizontal), workspaceScrollView],
            orientation: .vertical,
            spacing: 0,
            alignment: .width
        )
        root.pin(to: workspace)
        return workspace
    }

    private func selectTab(_ tab: Tab) {
        guard activeTab != tab else { return }
        activeTab = tab
        syncPermissionPolling()
        reloadAll(preserveScroll: false)
    }

    private func reloadAll(preserveScroll: Bool) {
        let permissions = PermissionManager.current
        let missingPermission = !permissions.accessibility || !permissions.screenRecording

        for item in navButtons {
            item.isSelected = item.tab == activeTab
            item.showsAlertDot = (item.tab == .permissions) && missingPermission
        }

        sidebarStatusDot.isActive = manager.isHidden
        sidebarStatusLabel.stringValue = manager.isHidden ? "已收纳" : "已展开"
        sidebarQuickToggle.setSymbol(manager.isHidden ? "chevron.right" : "chevron.left")

        workspaceTitleLabel.stringValue = activeTab.title
        if manager.isHidden {
            primaryActionButton.title = preferences.displayMode == .floatingBar ? "打开浮窗栏" : "立即展开"
        } else {
            primaryActionButton.title = "立即收纳"
        }

        let rows: [NSView]
        switch activeTab {
        case .overview:
            workspaceScrollView.rowSpacing = UITheme.Space.x3
            rows = buildOverviewRows(permissions: permissions)
        case .settings:
            workspaceScrollView.rowSpacing = 0
            rows = buildSettingsRows()
        case .permissions:
            workspaceScrollView.rowSpacing = 0
            rows = buildPermissionRows(permissions: permissions)
        }
        workspaceScrollView.reload(rows: rows, preserveScroll: preserveScroll)
    }

    // MARK: - Overview Tab

    private func buildOverviewRows(permissions: PermissionState) -> [NSView] {
        var rows: [NSView] = []

        let schematic = MenuBarSchematicView()
        schematic.displayMode = preferences.displayMode
        schematic.isHiddenState = manager.isHidden
        schematic.tuckedThumbnails = manager.lastCapturedItems.compactMap(\.previewImage)
        schematic.translatesAutoresizingMaskIntoConstraints = false
        schematic.heightAnchor.constraint(equalToConstant: 160).isActive = true
        rows.append(schematic)

        let modeLabel = UITheme.label("展开方式", font: UITheme.Font.bodyMedium, color: UITheme.Color.textPrimary)
        let modeControl = LinearSegmentedControl(
            items: TuckDisplayMode.allCases.map(\.title),
            selectedIndex: preferences.displayMode == .floatingBar ? 0 : 1
        ) { [weak self] index in
            self?.preferences.displayMode = index == 0 ? .floatingBar : .inlineExpand
        }
        let refreshButton = ActionButton(
            title: manager.isCapturing ? "刷新中…" : "刷新图标",
            style: .secondary,
            symbolName: "arrow.clockwise"
        ) { [weak self] in
            guard let self else { return }
            Task {
                await self.manager.refreshCapturedItems()
            }
        }
        refreshButton.isEnabled = !manager.isCapturing

        let controlsRow = UITheme.stack(
            [modeLabel, modeControl, UITheme.spacer(), refreshButton],
            orientation: .horizontal,
            spacing: UITheme.Space.x2,
            alignment: .centerY
        )
        rows.append(controlsRow)

        let items = manager.lastCapturedItems
        let listHeader = UITheme.stack(
            [
                UITheme.label("已收纳图标", font: UITheme.Font.heading, color: UITheme.Color.textPrimary),
                UITheme.spacer(),
                UITheme.label("\(items.count)", font: UITheme.Font.captionTabular, color: UITheme.Color.textMuted)
            ],
            orientation: .horizontal,
            spacing: UITheme.Space.x1,
            alignment: .centerY
        )

        var sectionChildren: [NSView] = [listHeader]
        if !permissions.accessibility {
            let promptLabel = UITheme.label("尚未授予辅助功能权限", font: UITheme.Font.body, color: UITheme.Color.textSecondary)
            let grantButton = ActionButton(title: "前往授权", style: .secondary, compact: true) {
                PermissionManager.requestAccessibility()
                PermissionDragWindowController.accessibility.show()
            }
            let row = UITheme.stack(
                [promptLabel, UITheme.spacer(), grantButton],
                orientation: .horizontal,
                spacing: UITheme.Space.x2,
                alignment: .centerY
            )
            row.heightAnchor.constraint(equalToConstant: UITheme.Space.x5).isActive = true
            sectionChildren.append(row)
        } else if items.isEmpty {
            let emptyLabel = UITheme.label(
                "暂无已收纳图标，按住 ⌘ 将图标拖至箭头左侧",
                font: UITheme.Font.body,
                color: UITheme.Color.textMuted
            )
            let emptyContainer = NSView()
            emptyLabel.pin(
                to: emptyContainer,
                insets: NSEdgeInsets(top: UITheme.Space.x2, left: 0, bottom: UITheme.Space.x2, right: 0)
            )
            sectionChildren.append(emptyContainer)
        } else {
            let itemRows = items.map { item in
                OverviewItemRow(item: item) { [weak self] in
                    self?.manager.activateTuckedItem(item, rightClick: false)
                }
            }
            sectionChildren.append(UITheme.stack(itemRows, orientation: .vertical, spacing: 0, alignment: .width))
        }

        let sectionStack = UITheme.stack(sectionChildren, orientation: .vertical, spacing: UITheme.Space.x1, alignment: .width)
        rows.append(sectionStack)
        return rows
    }

    // MARK: - Settings Tab

    private func buildSettingsRows() -> [NSView] {
        let modeControl = LinearSegmentedControl(
            items: TuckDisplayMode.allCases.map(\.title),
            selectedIndex: preferences.displayMode == .floatingBar ? 0 : 1
        ) { [weak self] index in
            self?.preferences.displayMode = index == 0 ? .floatingBar : .inlineExpand
        }

        let hideOnLaunchSwitch = LinearToggleSwitch(isOn: preferences.hideOnLaunch) { [weak self] value in
            self?.preferences.hideOnLaunch = value
        }

        let autoHideSwitch = LinearToggleSwitch(isOn: preferences.autoHideEnabled) { [weak self] value in
            self?.preferences.autoHideEnabled = value
        }

        let delayIndex = PreferencesStore.autoHideDelayOptions.firstIndex(of: preferences.autoHideDelay) ?? 1
        let delayControl = LinearSegmentedControl(
            items: PreferencesStore.autoHideDelayOptions.map { "\($0)s" },
            selectedIndex: delayIndex,
            compactPadding: true
        ) { [weak self] index in
            let options = PreferencesStore.autoHideDelayOptions
            guard index >= 0, index < options.count else { return }
            self?.preferences.autoHideDelay = options[index]
        }
        delayControl.isEnabled = preferences.autoHideEnabled

        let hideAllSwitch = LinearToggleSwitch(isOn: preferences.hideToggleWhenTucked) { [weak self] value in
            self?.preferences.hideToggleWhenTucked = value
        }
        hideAllSwitch.isEnabled = preferences.hotKeyPreset != .disabled

        let hotKeyIndex = HotKeyPreset.allCases.firstIndex(of: preferences.hotKeyPreset) ?? 0
        let hotKeyControl = LinearSegmentedControl(
            items: HotKeyPreset.allCases.map(\.title),
            selectedIndex: hotKeyIndex,
            compactPadding: true
        ) { [weak self] index in
            let all = HotKeyPreset.allCases
            guard index >= 0, index < all.count else { return }
            self?.preferences.hotKeyPreset = all[index]
        }

        let resetPositionsButton = ActionButton(title: "重置位置", style: .secondary) { [weak self] in
            self?.manager.resetStatusItemPositions()
        }

        let rows: [NSView] = [
            makeSettingRow(title: "展开方式", control: modeControl),
            HairlineView(orientation: .horizontal),
            makeSettingRow(title: "启动时自动收纳", control: hideOnLaunchSwitch),
            HairlineView(orientation: .horizontal),
            makeSettingRow(title: "展开后自动收纳", control: autoHideSwitch),
            HairlineView(orientation: .horizontal),
            makeSettingRow(title: "自动收纳延迟", control: delayControl),
            HairlineView(orientation: .horizontal),
            makeSettingRow(title: "收纳时隐藏所有图标", control: hideAllSwitch),
            HairlineView(orientation: .horizontal),
            makeSettingRow(title: "全局快捷键", control: hotKeyControl),
            HairlineView(orientation: .horizontal),
            makeSettingRow(title: "状态栏图标位置", control: resetPositionsButton)
        ]
        return rows
    }

    // MARK: - Permissions Tab

    private func buildPermissionRows(permissions: PermissionState) -> [NSView] {
        let axDot = StatusDotView(isActive: permissions.accessibility)
        let axState = UITheme.label(
            permissions.accessibility ? "已授权" : "未授权",
            font: UITheme.Font.captionMedium,
            color: permissions.accessibility ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
        )
        var axTrailing: [NSView] = [axDot, axState]
        if !permissions.accessibility {
            axTrailing.append(ActionButton(title: "前往设置", style: .secondary, compact: true) {
                PermissionManager.openAccessibilitySettings()
                PermissionDragWindowController.accessibility.show()
            })
        }
        let axControls = UITheme.stack(axTrailing, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)

        let scDot = StatusDotView(isActive: permissions.screenRecording)
        let scState = UITheme.label(
            permissions.screenRecording ? "已授权" : "未授权",
            font: UITheme.Font.captionMedium,
            color: permissions.screenRecording ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
        )
        var scTrailing: [NSView] = [scDot, scState]
        if !permissions.screenRecording {
            scTrailing.append(ActionButton(title: "前往设置", style: .secondary, compact: true) {
                PermissionManager.openScreenRecordingSettings()
                PermissionDragWindowController.screenRecording.show()
            })
        }
        let scControls = UITheme.stack(scTrailing, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)

        let refreshButton = ActionButton(title: "刷新状态", style: .secondary, symbolName: "arrow.clockwise") { [weak self] in
            self?.reloadAll(preserveScroll: true)
        }
        let refreshContainer = NSView()
        let refreshRow = UITheme.stack([refreshButton, UITheme.spacer()], orientation: .horizontal, spacing: 0, alignment: .centerY)
        refreshRow.pin(
            to: refreshContainer,
            insets: NSEdgeInsets(top: UITheme.Space.x2, left: 0, bottom: 0, right: 0)
        )

        return [
            makeSettingRow(title: "辅助功能（读取与代理点击状态栏图标）", control: axControls),
            HairlineView(orientation: .horizontal),
            makeSettingRow(title: "屏幕录制（捕获状态栏图标外观）", control: scControls),
            HairlineView(orientation: .horizontal),
            refreshContainer
        ]
    }

    private func makeSettingRow(title: String, control: NSView) -> NSView {
        let label = UITheme.label(title, font: UITheme.Font.body, color: UITheme.Color.textPrimary)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = UITheme.stack(
            [label, UITheme.spacer(), control],
            orientation: .horizontal,
            spacing: UITheme.Space.x2,
            alignment: .centerY
        )
        row.heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true
        return row
    }

    private func handlePrimaryToolbarAction() {
        if manager.isHidden {
            manager.togglePrimaryAction()
        } else {
            manager.hideIcons()
        }
    }
}

private final class SidebarNavItem: NSView {
    let tab: MainContentViewController.Tab
    var isSelected = false {
        didSet { updateAppearance() }
    }
    var showsAlertDot = false {
        didSet { alertDot.isHidden = !showsAlertDot }
    }

    private let onSelect: () -> Void
    private let backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let alertDot = StatusDotView(isActive: true)
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(tab: MainContentViewController.Tab, onSelect: @escaping () -> Void) {
        self.tab = tab
        self.onSelect = onSelect
        self.titleLabel = UITheme.label(tab.title, font: UITheme.Font.bodyMedium)
        super.init(frame: .zero)

        backgroundView.pin(to: self)
        iconView.image = UITheme.Symbol.image(tab.symbolName, pointSize: 16, weight: .regular)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: UITheme.Space.x3),
            iconView.heightAnchor.constraint(equalToConstant: UITheme.Space.x3)
        ])
        alertDot.isHidden = true

        let row = UITheme.stack(
            [iconView, titleLabel, UITheme.spacer(), alertDot],
            orientation: .horizontal,
            spacing: UITheme.Space.x1,
            alignment: .centerY
        )
        row.pin(
            to: backgroundView,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )
        heightAnchor.constraint(equalToConstant: UITheme.Space.x5).isActive = true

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
        if bounds.contains(point) {
            onSelect()
        }
    }

    private func updateAppearance() {
        if isSelected {
            backgroundView.fillColor = UITheme.Color.surfaceActive
            iconView.contentTintColor = UITheme.Color.accent
            titleLabel.textColor = UITheme.Color.textPrimary
        } else {
            backgroundView.fillColor = isHovered ? UITheme.Color.surfaceHover : .clear
            iconView.contentTintColor = isHovered ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
            titleLabel.textColor = isHovered ? UITheme.Color.textPrimary : UITheme.Color.textSecondary
        }
    }
}

private final class OverviewItemRow: NSView {
    private let onActivate: () -> Void
    private let backgroundView = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let launchButton: IconActionButton
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(item: TuckedMenuBarItem, onActivate: @escaping () -> Void) {
        self.onActivate = onActivate
        self.launchButton = IconActionButton(
            symbolName: "arrow.up.right",
            size: UITheme.Space.x4,
            pointSize: 14,
            tintColor: UITheme.Color.textSecondary,
            tooltip: "触发图标",
            onClick: onActivate
        )
        super.init(frame: .zero)

        backgroundView.pin(to: self)

        let iconView = NSImageView()
        if let appIcon = item.appIcon {
            iconView.image = appIcon
            iconView.imageScaling = .scaleProportionallyUpOrDown
        } else if let captured = item.capturedImage {
            iconView.image = captured
            iconView.imageScaling = .scaleProportionallyDown
        } else {
            iconView.image = UITheme.Symbol.image("app", pointSize: 16, weight: .regular)
            iconView.contentTintColor = UITheme.Color.textPrimary
        }
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: UITheme.Space.x4),
            iconView.heightAnchor.constraint(equalToConstant: UITheme.Space.x4)
        ])

        let appLabel = UITheme.label(item.appName, font: UITheme.Font.bodyMedium, color: UITheme.Color.textPrimary)
        appLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var rowViews: [NSView] = [iconView, appLabel]
        if item.title != item.appName {
            let subLabel = UITheme.label(item.title, font: UITheme.Font.caption, color: UITheme.Color.textMuted)
            subLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            rowViews.append(subLabel)
        }
        rowViews.append(UITheme.spacer())
        rowViews.append(launchButton)

        let row = UITheme.stack(rowViews, orientation: .horizontal, spacing: UITheme.Space.x2, alignment: .centerY)
        row.pin(
            to: backgroundView,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )
        heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true
        launchButton.alphaValue = 0.0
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
        backgroundView.fillColor = UITheme.Color.surfaceHover
        launchButton.alphaValue = 1.0
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        backgroundView.fillColor = .clear
        launchButton.alphaValue = 0.0
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onActivate()
        }
    }
}
