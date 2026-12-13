import AppKit

@MainActor
final class MainWindowController: NSWindowController {
    private static let autosaveName = "BarTuckMainWindowV3"

    private let content: MainContentViewController

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "BarTuck"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isOpaque = true
        window.backgroundColor = UITheme.Color.canvas
        window.minSize = NSSize(width: 680, height: 480)
        window.isReleasedWhenClosed = false

        content = MainContentViewController()
        window.contentViewController = content
        window.setContentSize(NSSize(width: 760, height: 520))

        if !window.setFrameUsingName(Self.autosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.autosaveName)

        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(tab: MainContentViewController.Tab) {
        content.select(tab)
    }
}

// MARK: - Split container

@MainActor
final class MainContentViewController: NSViewController {
    enum Tab: Int, CaseIterable {
        case overview
        case settings
        case permissions
        case about

        var title: String {
            switch self {
            case .overview: "概览"
            case .settings: "偏好设置"
            case .permissions: "系统权限"
            case .about: "关于"
            }
        }

        var symbolName: String {
            switch self {
            case .overview: "menubar.rectangle"
            case .settings: "slider.horizontal.3"
            case .permissions: "lock.shield"
            case .about: "info.circle"
            }
        }
    }

    private let manager = MenuBarManager.shared
    private let sidebar = SidebarViewController()
    private let detail = FormDetailViewController()

    private var activeTab: Tab = .overview
    private var observers: [NSObjectProtocol] = []
    private var isPermissionPolling = false

    override func loadView() {
        let root = SurfaceView(fillColor: UITheme.Color.canvas)
        root.frame = NSRect(x: 0, y: 0, width: 760, height: 520)

        let divider = HairlineView(orientation: .vertical)
        addChild(sidebar)
        addChild(detail)

        sidebar.view.translatesAutoresizingMaskIntoConstraints = false
        divider.translatesAutoresizingMaskIntoConstraints = false
        detail.view.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(sidebar.view)
        root.addSubview(divider)
        root.addSubview(detail.view)

        NSLayoutConstraint.activate([
            sidebar.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.view.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.view.widthAnchor.constraint(equalToConstant: 200),

            divider.leadingAnchor.constraint(equalTo: sidebar.view.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            detail.view.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            detail.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            detail.view.topAnchor.constraint(equalTo: root.topAnchor),
            detail.view.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = NSSize(width: 760, height: 520)
        wireCallbacks()
        reloadAll(preserveScroll: false)

        observers.append(NotificationCenter.default.addObserver(
            forName: .tuckStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateSidebarStatus()
                if self.activeTab == .overview {
                    self.detail.updateLiveState()
                }
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .hiddenAppsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateSidebarStatus()
                if self.activeTab == .overview {
                    self.detail.updateLiveState()
                } else if self.activeTab == .settings {
                    self.detail.show(tab: .settings, preserveScroll: true)
                }
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .menuBarAppsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateSidebarStatus()
                if self.activeTab == .overview {
                    self.detail.show(tab: .overview, preserveScroll: true)
                } else if self.activeTab == .settings {
                    self.detail.show(tab: .settings, preserveScroll: true)
                }
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .preferencesDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeTab == .overview else { return }
                self.detail.updateLiveState()
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .permissionsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeTab == .overview || self.activeTab == .permissions else { return }
                self.detail.show(tab: self.activeTab, preserveScroll: true)
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeTab == .overview || self.activeTab == .permissions else { return }
                self.detail.show(tab: self.activeTab, preserveScroll: true)
            }
        })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        syncPermissionPolling()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        syncPermissionPolling()
    }

    isolated deinit {
        if isPermissionPolling {
            PermissionManager.endPolling()
        }
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func select(_ tab: Tab) {
        guard activeTab != tab else { return }
        activeTab = tab
        sidebar.setSelected(tab)
        syncPermissionPolling()
        detail.show(tab: tab, preserveScroll: false)
    }

    private func wireCallbacks() {
        sidebar.onSelect = { [weak self] tab in
            self?.select(tab)
        }
    }

    private func updateSidebarStatus() {
        sidebar.updateStatus(
            tuckedCount: manager.hiddenRunningApps.count,
            isTucked: !manager.isExpanded
        )
    }

    private func reloadAll(preserveScroll: Bool) {
        updateSidebarStatus()
        detail.show(tab: activeTab, preserveScroll: preserveScroll)
    }

    private func syncPermissionPolling() {
        let shouldPoll = view.window?.isVisible == true && activeTab == .permissions
        if shouldPoll && !isPermissionPolling {
            isPermissionPolling = true
            PermissionManager.beginPolling()
        } else if !shouldPoll && isPermissionPolling {
            isPermissionPolling = false
            PermissionManager.endPolling()
        }
    }
}
