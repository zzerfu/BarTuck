import AppKit

/// Right-hand detail pane: fixed 56pt header bar above flat Linear-style content.
@MainActor
final class FormDetailViewController: NSViewController {
    private let preferences = PreferencesStore.shared
    private let manager = MenuBarManager.shared

    private let headerTitleLabel = UITheme.label("", font: UITheme.Font.title, color: UITheme.Color.textPrimary)
    private let headerTrailingStack = UITheme.stack([], orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)

    private let scrollView = VerticalListScrollView(
        rowSpacing: UITheme.Space.x4,
        listInsets: NSEdgeInsets(
            top: UITheme.Space.x3,
            left: UITheme.Space.x4,
            bottom: UITheme.Space.x4,
            right: UITheme.Space.x4
        ),
        maxContentWidth: 624
    )

    private var tab: MainContentViewController.Tab = .overview

    override func loadView() {
        let root = SurfaceView(fillColor: UITheme.Color.canvas)

        let headerContainer = NSView()
        let headerRow = UITheme.stack(
            [headerTitleLabel, UITheme.spacer(), headerTrailingStack],
            orientation: .horizontal,
            spacing: UITheme.Space.x1,
            alignment: .centerY
        )
        headerRow.pin(
            to: headerContainer,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x4, bottom: 0, right: UITheme.Space.x4)
        )
        headerContainer.heightAnchor.constraint(equalToConstant: UITheme.Space.x7).isActive = true

        let divider = HairlineView(orientation: .horizontal)

        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        divider.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(headerContainer)
        root.addSubview(divider)
        root.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            headerContainer.topAnchor.constraint(equalTo: root.topAnchor),

            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            divider.topAnchor.constraint(equalTo: headerContainer.bottomAnchor),

            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reload(preserveScroll: false)
    }

    func show(tab: MainContentViewController.Tab, preserveScroll: Bool) {
        self.tab = tab
        guard isViewLoaded else { return }
        reload(preserveScroll: preserveScroll)
    }

    func reload(preserveScroll: Bool) {
        guard isViewLoaded else { return }
        updateHeader()
        let rows: [NSView]
        switch tab {
        case .overview: rows = buildOverview()
        case .settings: rows = buildSettings()
        case .permissions: rows = buildPermissions()
        case .about: rows = buildAbout()
        }
        scrollView.reload(rows: rows, preserveScroll: preserveScroll)
    }

    // MARK: - Header

    private func updateHeader() {
        headerTitleLabel.stringValue = tab.title
        headerTrailingStack.arrangedSubviews.forEach {
            headerTrailingStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        switch tab {
        case .overview:
            let refreshButton = IconActionButton(
                symbolName: "arrow.clockwise",
                size: UITheme.Space.x4,
                pointSize: 13,
                tintColor: UITheme.Color.textSecondary,
                tooltip: "刷新图标"
            ) { [weak self] in
                Task { @MainActor in
                    await self?.manager.refreshCapturedItems()
                    self?.reload(preserveScroll: true)
                }
            }
            let primaryButton = ActionButton(
                title: manager.isExpanded ? "收纳图标" : "展开图标",
                style: .secondary
            ) { [weak self] in
                self?.handlePrimaryAction()
            }
            headerTrailingStack.addArrangedSubview(refreshButton)
            headerTrailingStack.addArrangedSubview(primaryButton)

        case .permissions:
            let refreshButton = IconActionButton(
                symbolName: "arrow.clockwise",
                size: UITheme.Space.x4,
                pointSize: 13,
                tintColor: UITheme.Color.textSecondary,
                tooltip: "刷新授权状态"
            ) { [weak self] in
                PermissionManager.refresh()
                self?.reload(preserveScroll: true)
            }
            headerTrailingStack.addArrangedSubview(refreshButton)

        case .settings, .about:
            break
        }
    }

    // MARK: - Overview

    private func buildOverview() -> [NSView] {
        let permissions = PermissionManager.current
        let items = manager.lastCapturedItems

        let schematic = MenuBarSchematicView()
        schematic.displayMode = preferences.displayMode
        schematic.isHiddenState = manager.isHidden
        schematic.tuckedThumbnails = items.prefix(8).compactMap { item in
            if let captured = item.capturedImage {
                return MenuBarSchematicView.Thumbnail(image: captured, isCaptured: true)
            }
            if let appIcon = item.appIcon {
                return MenuBarSchematicView.Thumbnail(image: appIcon, isCaptured: false)
            }
            if item.isNowPlaying,
               let symbol = UITheme.Symbol.tinted("play.circle", pointSize: 16, weight: .regular, color: UITheme.Color.textPrimary) {
                return MenuBarSchematicView.Thumbnail(image: symbol, isCaptured: false)
            }
            return nil
        }
        let schematicContainer = NSView()
        schematic.pin(to: schematicContainer)
        schematicContainer.heightAnchor.constraint(equalToConstant: 96).isActive = true

        let modeControl = LinearPopUpButton(
            items: TuckDisplayMode.allCases.map(\.title),
            selectedIndex: preferences.displayMode == .floatingBar ? 0 : 1
        ) { [weak self] index in
            self?.preferences.displayMode = index == 0 ? .floatingBar : .inlineExpand
        }
        let modeSection = FormSectionView(rows: [
            FormRowView(title: "展开方式", control: modeControl)
        ])
        let previewBlock = UITheme.column([schematicContainer, modeSection], spacing: UITheme.Space.x2)

        let itemRows: [NSView]
        if !permissions.accessibility {
            itemRows = [
                FormRowView(
                    title: "需要辅助功能权限",
                    control: ActionButton(title: "去授权", style: .primary, compact: true) {
                        PermissionManager.requestAccessibility()
                        PermissionDragWindowController.accessibility.show()
                    }
                )
            ]
        } else if items.isEmpty {
            itemRows = [
                FormRowView(title: "暂无已收纳图标", value: "按住 ⌘ 拖至箭头左侧")
            ]
        } else {
            itemRows = items.map { item in
                TuckedItemRowView(item: item) { [weak self] in
                    self?.manager.activateTuckedItem(item, rightClick: false)
                }
            }
        }

        let itemsSection = FormSectionView(
            title: "已收纳图标",
            trailingText: items.isEmpty ? nil : "\(items.count)",
            rows: itemRows
        )

        return [previewBlock, itemsSection]
    }

    // MARK: - Settings

    private func buildSettings() -> [NSView] {
        let hideOnLaunchSwitch = LinearToggleSwitch(isOn: preferences.hideOnLaunch) { [weak self] value in
            self?.preferences.hideOnLaunch = value
        }
        let autoHideSwitch = LinearToggleSwitch(isOn: preferences.autoHideEnabled)

        let delayIndex = PreferencesStore.autoHideDelayOptions.firstIndex(of: preferences.autoHideDelay) ?? 1
        let delayControl = LinearPopUpButton(
            items: PreferencesStore.autoHideDelayOptions.map { "\($0) 秒" },
            selectedIndex: delayIndex
        ) { [weak self] index in
            let options = PreferencesStore.autoHideDelayOptions
            guard index >= 0, index < options.count else { return }
            self?.preferences.autoHideDelay = options[index]
        }
        delayControl.isEnabled = preferences.autoHideEnabled
        autoHideSwitch.onChange = { [weak self, weak delayControl] value in
            self?.preferences.autoHideEnabled = value
            delayControl?.isEnabled = value
        }

        let hideAllSwitch = LinearToggleSwitch(isOn: preferences.hideToggleWhenTucked) { [weak self] value in
            self?.preferences.hideToggleWhenTucked = value
        }
        hideAllSwitch.isEnabled = preferences.hotKeyPreset != .disabled

        let hotKeyIndex = HotKeyPreset.allCases.firstIndex(of: preferences.hotKeyPreset) ?? 0
        let hotKeyControl = LinearPopUpButton(
            items: HotKeyPreset.allCases.map(\.title),
            selectedIndex: hotKeyIndex
        ) { [weak self, weak hideAllSwitch] index in
            let all = HotKeyPreset.allCases
            guard index >= 0, index < all.count else { return }
            let preset = all[index]
            self?.preferences.hotKeyPreset = preset
            let enabled = preset != .disabled
            hideAllSwitch?.isEnabled = enabled
            if !enabled {
                hideAllSwitch?.isOn = false
            }
        }

        let resetButton = ActionButton(title: "重置", style: .secondary, compact: true) { [weak self] in
            self?.manager.resetStatusItemPositions()
        }

        let behaviorSection = FormSectionView(
            title: "收纳",
            rows: [
                FormRowView(title: "启动时自动收纳", control: hideOnLaunchSwitch),
                FormRowView(title: "展开后自动收纳", control: autoHideSwitch),
                FormRowView(title: "自动收纳延迟", control: delayControl)
            ]
        )

        let menuBarSection = FormSectionView(
            title: "菜单栏",
            rows: [
                FormRowView(title: "收纳时隐藏箭头", control: hideAllSwitch),
                FormRowView(title: "全局快捷键", control: hotKeyControl),
                FormRowView(title: "重置状态栏位置", control: resetButton)
            ]
        )

        return [behaviorSection, menuBarSection]
    }

    // MARK: - Permissions

    private func buildPermissions() -> [NSView] {
        let permissions = PermissionManager.current

        let axDot = StatusDotView(isActive: permissions.accessibility)
        let axState = UITheme.label(
            permissions.accessibility ? "已授权" : "未授权",
            font: UITheme.Font.captionMedium,
            color: permissions.accessibility ? UITheme.Color.textPrimary : UITheme.Color.textMuted
        )
        var axTrailing: [NSView] = [axDot, axState]
        if !permissions.accessibility {
            axTrailing.append(ActionButton(title: "去授权", style: .secondary, compact: true) {
                PermissionManager.openAccessibilitySettings()
                PermissionDragWindowController.accessibility.show()
            })
        }
        let axRow = FormRowView(
            title: "辅助功能",
            leadingSymbol: "hand.raised",
            control: UITheme.stack(axTrailing, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)
        )

        let scDot = StatusDotView(isActive: permissions.screenRecording)
        let scState = UITheme.label(
            permissions.screenRecording ? "已授权" : "未授权",
            font: UITheme.Font.captionMedium,
            color: permissions.screenRecording ? UITheme.Color.textPrimary : UITheme.Color.textMuted
        )
        var scTrailing: [NSView] = [scDot, scState]
        if !permissions.screenRecording {
            scTrailing.append(ActionButton(title: "去授权", style: .secondary, compact: true) {
                PermissionManager.openScreenRecordingSettings()
                PermissionDragWindowController.screenRecording.show()
            })
        }
        let scRow = FormRowView(
            title: "屏幕录制",
            leadingSymbol: "record.circle",
            control: UITheme.stack(scTrailing, orientation: .horizontal, spacing: UITheme.Space.x1, alignment: .centerY)
        )

        var sections: [NSView] = [
            FormSectionView(title: "授权项", rows: [axRow, scRow])
        ]

        if !permissions.accessibility || !permissions.screenRecording {
            let note = UITheme.label("修改授权后需重启应用生效", font: UITheme.Font.caption, color: UITheme.Color.textMuted)
            let noteContainer = NSView()
            note.pin(
                to: noteContainer,
                insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
            )
            sections.append(noteContainer)
        }

        return sections
    }

    // MARK: - About

    private func buildAbout() -> [NSView] {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0.2"
        let build = info?["CFBundleVersion"] as? String ?? "3"

        let icon = BrandMarkView(size: UITheme.Space.x7)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: UITheme.Space.x7),
            icon.heightAnchor.constraint(equalToConstant: UITheme.Space.x7)
        ])
        let name = UITheme.label("BarTuck", font: UITheme.Font.title, color: UITheme.Color.textPrimary)
        let versionLine = UITheme.label("v\(version) (\(build))", font: UITheme.Font.captionTabular, color: UITheme.Color.textSecondary)
        let textStack = UITheme.stack([name, versionLine], orientation: .vertical, spacing: UITheme.Space.x1, alignment: .leading)
        let heroRow = UITheme.stack([icon, textStack, UITheme.spacer()], orientation: .horizontal, spacing: UITheme.Space.x2, alignment: .centerY)
        let heroContainer = NSView()
        heroRow.pin(
            to: heroContainer,
            insets: NSEdgeInsets(top: UITheme.Space.x1, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )

        let repo = "https://github.com/zzerfu/BarTuck"
        func open(_ url: String) {
            guard let target = URL(string: url) else { return }
            NSWorkspace.shared.open(target)
        }

        let linksSection = FormSectionView(
            title: "链接",
            rows: [
                FormRowView(title: "GitHub", value: "github.com/zzerfu/BarTuck", trailingSymbol: "arrow.up.right") { open(repo) },
                FormRowView(title: "问题反馈", value: "Issues", trailingSymbol: "arrow.up.right") { open(repo + "/issues") }
            ]
        )

        let footerLabel = UITheme.label("Copyright (c) 2026 zzerfu", font: UITheme.Font.caption, color: UITheme.Color.textMuted)
        let footerContainer = NSView()
        footerLabel.pin(
            to: footerContainer,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )

        return [heroContainer, linksSection, footerContainer]
    }

    // MARK: - Actions

    private func handlePrimaryAction() {
        if !manager.isHidden {
            manager.hideIcons()
        } else if manager.isFloatingBarVisible {
            manager.dismissFloatingBar()
        } else if Date().timeIntervalSince(manager.lastFloatingBarDismissAt) <= 0.35 {
            return
        } else {
            manager.togglePrimaryAction()
        }
    }
}

// MARK: - Tucked item row

@MainActor
private final class TuckedItemRowView: NSView, HoverTrackable {
    private let onActivate: () -> Void
    private let background = SurfaceView(cornerRadius: UITheme.Space.x1)
    private let iconView = NSImageView()
    private let capturedFallbackImage: NSImage?
    private var lastAdaptedDark: Bool?
    private let launchButton: IconActionButton
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(item: TuckedMenuBarItem, onActivate: @escaping () -> Void) {
        self.onActivate = onActivate
        self.capturedFallbackImage = item.appIcon == nil ? item.capturedImage : nil
        self.launchButton = IconActionButton(
            symbolName: "arrow.up.right",
            size: UITheme.Space.x3,
            pointSize: 12,
            tintColor: UITheme.Color.textSecondary,
            tooltip: "触发图标",
            onClick: onActivate
        )
        super.init(frame: .zero)

        background.pin(to: self)

        if let appIcon = item.appIcon {
            iconView.image = appIcon
            iconView.imageScaling = .scaleProportionallyUpOrDown
        } else if capturedFallbackImage != nil {
            iconView.imageScaling = .scaleProportionallyDown
            refreshFallbackImageIfNeeded()
        } else {
            iconView.image = UITheme.Symbol.image(
                item.isNowPlaying ? "play.circle" : "menubar.rectangle",
                pointSize: 16,
                weight: .regular
            )
            iconView.contentTintColor = UITheme.Color.textPrimary
        }
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: UITheme.Space.x3),
            iconView.heightAnchor.constraint(equalToConstant: UITheme.Space.x3)
        ])

        let nameLabel = UITheme.label(item.appName, font: UITheme.Font.bodyMedium, color: UITheme.Color.textPrimary)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var arranged: [NSView] = [iconView, nameLabel]
        if item.title != item.appName {
            let detailLabel = UITheme.label(item.title, font: UITheme.Font.caption, color: UITheme.Color.textMuted)
            detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            arranged.append(detailLabel)
        }
        arranged.append(UITheme.spacer())
        arranged.append(launchButton)

        let row = UITheme.stack(arranged, orientation: .horizontal, spacing: UITheme.Space.x2, alignment: .centerY)
        row.pin(
            to: background,
            insets: NSEdgeInsets(top: 0, left: UITheme.Space.x1, bottom: 0, right: UITheme.Space.x1)
        )
        heightAnchor.constraint(equalToConstant: UITheme.Space.x6).isActive = true
        launchButton.alphaValue = 0.0
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshFallbackImageIfNeeded()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFallbackImageIfNeeded()
    }

    private func refreshFallbackImageIfNeeded() {
        guard let capturedFallbackImage else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard lastAdaptedDark != isDark else { return }
        lastAdaptedDark = isDark
        iconView.image = UITheme.adaptCapturedMenuBarIcon(capturedFallbackImage, for: effectiveAppearance)
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        background.fillColor = hovered ? UITheme.Color.rowHover : .clear
        launchButton.alphaValue = hovered ? 1.0 : 0.0
        if !hovered {
            launchButton.setHovered(false)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        if enclosingScrollView is VerticalListScrollView { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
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
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) { onActivate() }
    }
}
