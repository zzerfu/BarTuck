import AppKit
import Carbon.HIToolbox
import Foundation

enum TuckDisplayMode: String, CaseIterable, Sendable {
    case floatingBar
    case inlineExpand

    var title: String {
        switch self {
        case .floatingBar: "浮窗栏"
        case .inlineExpand: "菜单栏"
        }
    }
}

enum HotKeyPreset: String, CaseIterable, Sendable {
    case cmdShiftB
    case cmdShiftH
    case optionSpace
    case disabled

    var title: String {
        switch self {
        case .cmdShiftB: "⌘⇧B"
        case .cmdShiftH: "⌘⇧H"
        case .optionSpace: "⌥Space"
        case .disabled: "关闭"
        }
    }

    var keyCode: UInt32? {
        switch self {
        case .cmdShiftB: UInt32(kVK_ANSI_B)
        case .cmdShiftH: UInt32(kVK_ANSI_H)
        case .optionSpace: UInt32(kVK_Space)
        case .disabled: nil
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .cmdShiftB, .cmdShiftH: UInt32(cmdKey | shiftKey)
        case .optionSpace: UInt32(optionKey)
        case .disabled: 0
        }
    }
}

/// One menu-bar app tracked by BarTuck for switch-based hide/show control.
struct MenuBarAppEntry: Identifiable, Equatable {
    let bundleIdentifier: String
    let name: String
    let pid: pid_t?
    let icon: NSImage
    var capturedIcon: NSImage?
    var isHidden: Bool
    var isRunning: Bool
    var runsOutsideApplicationsFolder: Bool = false

    var id: String { bundleIdentifier }

    static func == (lhs: MenuBarAppEntry, rhs: MenuBarAppEntry) -> Bool {
        lhs.bundleIdentifier == rhs.bundleIdentifier
            && lhs.name == rhs.name
            && lhs.pid == rhs.pid
            && (lhs.capturedIcon != nil) == (rhs.capturedIcon != nil)
            && lhs.isHidden == rhs.isHidden
            && lhs.isRunning == rhs.isRunning
            && lhs.runsOutsideApplicationsFolder == rhs.runsOutsideApplicationsFolder
    }
}

struct PermissionState: Equatable, Sendable {
    let accessibility: Bool
    let screenRecording: Bool
}

extension Notification.Name {
    static let preferencesDidChange = Notification.Name("BarTuckPreferencesDidChange")
    static let hiddenAppsDidChange = Notification.Name("BarTuckHiddenAppsDidChange")
    static let menuBarAppsDidChange = Notification.Name("BarTuckMenuBarAppsDidChange")
    static let tuckStateDidChange = Notification.Name("BarTuckStateDidChange")
    static let toggleBarTuck = Notification.Name("BarTuckToggle")
    static let openBarTuckSettings = Notification.Name("BarTuckOpenSettings")
    static let permissionsDidChange = Notification.Name("BarTuckPermissionsDidChange")
}
