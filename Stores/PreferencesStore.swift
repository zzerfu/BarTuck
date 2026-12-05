import Foundation

@MainActor
final class PreferencesStore {
    static let shared = PreferencesStore()
    static let autoHideDelayOptions = [5, 10, 15, 30, 60]

    private enum Keys {
        static let displayMode = "tuckDisplayMode"
        static let hideOnLaunch = "tuckHideOnLaunch"
        static let autoHideEnabled = "tuckAutoHideEnabled"
        static let autoHideDelay = "tuckAutoHideDelay"
        static let hideToggleWhenTucked = "tuckHideToggleWhenTucked"
        static let hotKeyPreset = "tuckHotKeyPreset"
    }

    private let defaults: UserDefaults

    var displayMode: TuckDisplayMode {
        didSet {
            guard displayMode != oldValue else { return }
            defaults.set(displayMode.rawValue, forKey: Keys.displayMode)
            notifyChanged()
        }
    }

    var hideOnLaunch: Bool {
        didSet {
            guard hideOnLaunch != oldValue else { return }
            defaults.set(hideOnLaunch, forKey: Keys.hideOnLaunch)
            notifyChanged()
        }
    }

    var autoHideEnabled: Bool {
        didSet {
            guard autoHideEnabled != oldValue else { return }
            defaults.set(autoHideEnabled, forKey: Keys.autoHideEnabled)
            notifyChanged()
        }
    }

    var autoHideDelay: Int {
        didSet {
            let clamped = Self.autoHideDelayOptions.contains(autoHideDelay) ? autoHideDelay : 10
            if clamped != autoHideDelay {
                autoHideDelay = clamped
                return
            }
            guard autoHideDelay != oldValue else { return }
            defaults.set(autoHideDelay, forKey: Keys.autoHideDelay)
            notifyChanged()
        }
    }

    var hideToggleWhenTucked: Bool {
        didSet {
            let effective = hotKeyPreset == .disabled ? false : hideToggleWhenTucked
            if effective != hideToggleWhenTucked {
                hideToggleWhenTucked = effective
                return
            }
            guard hideToggleWhenTucked != oldValue else { return }
            defaults.set(hideToggleWhenTucked, forKey: Keys.hideToggleWhenTucked)
            notifyChanged()
        }
    }

    var hotKeyPreset: HotKeyPreset {
        didSet {
            guard hotKeyPreset != oldValue else { return }
            defaults.set(hotKeyPreset.rawValue, forKey: Keys.hotKeyPreset)
            if hotKeyPreset == .disabled && hideToggleWhenTucked {
                hideToggleWhenTucked = false
            }
            notifyChanged()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.displayMode: TuckDisplayMode.floatingBar.rawValue,
            Keys.hideOnLaunch: true,
            Keys.autoHideEnabled: true,
            Keys.autoHideDelay: 10,
            Keys.hideToggleWhenTucked: false,
            Keys.hotKeyPreset: HotKeyPreset.cmdShiftB.rawValue
        ])

        self.displayMode = TuckDisplayMode(rawValue: defaults.string(forKey: Keys.displayMode) ?? "") ?? .floatingBar
        self.hideOnLaunch = defaults.bool(forKey: Keys.hideOnLaunch)
        self.autoHideEnabled = defaults.bool(forKey: Keys.autoHideEnabled)
        let savedDelay = defaults.integer(forKey: Keys.autoHideDelay)
        self.autoHideDelay = Self.autoHideDelayOptions.contains(savedDelay) ? savedDelay : 10
        let savedHotKey = HotKeyPreset(rawValue: defaults.string(forKey: Keys.hotKeyPreset) ?? "") ?? .cmdShiftB
        self.hotKeyPreset = savedHotKey
        self.hideToggleWhenTucked = savedHotKey == .disabled ? false : defaults.bool(forKey: Keys.hideToggleWhenTucked)
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .preferencesDidChange, object: nil)
    }
}
