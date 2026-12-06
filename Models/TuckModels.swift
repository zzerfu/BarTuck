import AppKit
import ApplicationServices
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

@MainActor
struct TuckedMenuBarItem: Identifiable {
    let id: String
    let pid: pid_t
    let appName: String
    let bundleIdentifier: String?
    let title: String
    let frame: CGRect
    let appIcon: NSImage?
    var capturedImage: NSImage?
    let axElement: AXUIElement?
    /// macOS folded this item away behind the overflow chevron or the notch.
    var isSystemFolded: Bool = false

    var displayImage: NSImage? {
        capturedImage ?? appIcon
    }

    var previewImage: NSImage? {
        appIcon ?? capturedImage
    }

    var isNowPlaying: Bool {
        id.contains("com.apple.menuextra.now-playing")
            || title == "播放中"
            || title == "正在播放"
            || title.caseInsensitiveCompare("Now Playing") == .orderedSame
    }
}

struct PermissionState: Equatable, Sendable {
    let accessibility: Bool
    let screenRecording: Bool
}

extension Notification.Name {
    static let preferencesDidChange = Notification.Name("BarTuckPreferencesDidChange")
    static let tuckStateDidChange = Notification.Name("BarTuckStateDidChange")
    static let toggleBarTuck = Notification.Name("BarTuckToggle")
    static let openBarTuckSettings = Notification.Name("BarTuckOpenSettings")
    static let permissionsDidChange = Notification.Name("BarTuckPermissionsDidChange")
}
