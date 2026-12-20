import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var windowCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if Bundle.main.url(forResource: "AppIcon", withExtension: "icns") == nil {
            let iconSize: CGFloat = 512
            NSApp.applicationIconImage = NSImage(size: NSSize(width: iconSize, height: iconSize), flipped: false) { _ in
                BarTuckIcon.draw(in: NSRect(x: 0, y: 0, width: iconSize, height: iconSize))
                return true
            }
        }
        buildMainMenu()
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let closingWindow = notification.object as? NSWindow
            Task { @MainActor [weak self, weak closingWindow] in
                guard let self,
                      let closingWindow,
                      closingWindow === self.mainWindowController?.window else { return }
                await Task.yield()
                guard let mainWindow = self.mainWindowController?.window, !mainWindow.isVisible else { return }
                NSApp.setActivationPolicy(.accessory)
            }
        }

        let manager = MenuBarManager.shared
        manager.onOpenOverview = { [weak self] in
            self?.showMainWindow(tab: .overview)
        }
        manager.onOpenSettings = { [weak self] in
            self?.showMainWindow(tab: .overview)
        }
        manager.start()

        let permissions = PermissionManager.current
        if !permissions.accessibility {
            showMainWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NativeMenuBarVisibility.shared.show()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        PermissionManager.refresh()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc
    private func openMainWindow() {
        showMainWindow(tab: .overview)
    }

    @objc
    private func showAbout() {
        showMainWindow(tab: .about)
    }

    @objc
    private func openSettings() {
        showMainWindow(tab: .overview)
    }

    @objc
    private func toggleTuckFromMenu() {
        MenuBarManager.shared.togglePrimaryAction()
    }

    @objc
    private func resetPositionsFromMenu() {
        MenuBarManager.shared.resetStatusItemPositions()
    }

    private func showMainWindow(tab: MainContentViewController.Tab? = nil) {
        NSApp.setActivationPolicy(.regular)
        MenuBarManager.shared.ensureToggleVisible()
        if mainWindowController == nil {
            mainWindowController = MainWindowController()
        }
        if let tab {
            mainWindowController?.select(tab: tab)
        }
        guard let window = mainWindowController?.window else { return }

        @MainActor
        func focusMainWindow(_ target: NSWindow) {
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            target.makeKeyAndOrderFront(nil)
            target.makeMain()
        }

        window.deminiaturize(nil)
        mainWindowController?.showWindow(nil)
        focusMainWindow(window)
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isVisible else { return }
            focusMainWindow(window)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak window] in
            guard let window, window.isVisible, (!NSApp.isActive || !window.isKeyWindow) else { return }
            focusMainWindow(window)
        }
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let aboutItem = NSMenuItem(title: "关于 BarTuck", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 BarTuck", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        appMenu.items.last?.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 BarTuck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let actionsItem = NSMenuItem()
        let actionsMenu = NSMenu(title: "操作")
        let toggleItem = NSMenuItem(title: "收纳 / 展开图标", action: #selector(toggleTuckFromMenu), keyEquivalent: "d")
        toggleItem.keyEquivalentModifierMask = [.command, .shift]
        toggleItem.target = self
        actionsMenu.addItem(toggleItem)

        actionsMenu.addItem(.separator())

        let resetItem = NSMenuItem(title: "重置状态栏位置", action: #selector(resetPositionsFromMenu), keyEquivalent: "")
        resetItem.target = self
        actionsMenu.addItem(resetItem)

        actionsItem.submenu = actionsMenu
        mainMenu.addItem(actionsItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        editMenu.items.last?.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = mainMenu
    }
}

@main
@MainActor
struct BarTuckApp {
    private static var delegate: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        let appDelegate = AppDelegate()
        delegate = appDelegate
        app.delegate = appDelegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
