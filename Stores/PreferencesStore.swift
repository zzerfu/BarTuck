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
        static let hiddenBundles = "tuckHiddenBundles"
        static let knownMenuBarApps = "tuckKnownMenuBarApps"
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

    /// Bundle identifiers switched ON to be hidden when BarTuck is collapsed.
    private(set) var hiddenBundleIdentifiers: Set<String>

    /// Persistent map of discovered menu-bar apps (bundleIdentifier -> last known display name).
    private(set) var knownMenuBarApps: [String: String]

    /// True once the user (or first-run migration) has persisted a switch selection.
    var hasInitializedHiddenBundles: Bool {
        defaults.object(forKey: Keys.hiddenBundles) != nil
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.displayMode: TuckDisplayMode.inlineExpand.rawValue,
            Keys.hideOnLaunch: true,
            Keys.autoHideEnabled: true,
            Keys.autoHideDelay: 10,
            Keys.hideToggleWhenTucked: false,
            Keys.hotKeyPreset: HotKeyPreset.cmdShiftB.rawValue
        ])

        self.displayMode = TuckDisplayMode(rawValue: defaults.string(forKey: Keys.displayMode) ?? "") ?? .inlineExpand
        self.hideOnLaunch = defaults.bool(forKey: Keys.hideOnLaunch)
        self.autoHideEnabled = defaults.bool(forKey: Keys.autoHideEnabled)
        let savedDelay = defaults.integer(forKey: Keys.autoHideDelay)
        self.autoHideDelay = Self.autoHideDelayOptions.contains(savedDelay) ? savedDelay : 10
        let savedHotKey = HotKeyPreset(rawValue: defaults.string(forKey: Keys.hotKeyPreset) ?? "") ?? .cmdShiftB
        self.hotKeyPreset = savedHotKey
        self.hideToggleWhenTucked = savedHotKey == .disabled ? false : defaults.bool(forKey: Keys.hideToggleWhenTucked)

        let storedHidden = defaults.stringArray(forKey: Keys.hiddenBundles) ?? []
        self.hiddenBundleIdentifiers = Set(storedHidden)
        self.knownMenuBarApps = (defaults.dictionary(forKey: Keys.knownMenuBarApps) as? [String: String]) ?? [:]
    }

    func isBundleHidden(_ bundleIdentifier: String) -> Bool {
        hiddenBundleIdentifiers.contains(bundleIdentifier)
    }

    @discardableResult
    func setBundleHidden(_ hidden: Bool, for bundleIdentifier: String, notify: Bool = true) -> Bool {
        guard !bundleIdentifier.isEmpty else { return false }
        let changed: Bool
        if hidden {
            changed = hiddenBundleIdentifiers.insert(bundleIdentifier).inserted
        } else {
            changed = hiddenBundleIdentifiers.remove(bundleIdentifier) != nil
        }
        guard changed || !hasInitializedHiddenBundles else { return false }
        defaults.set(hiddenBundleIdentifiers.sorted(), forKey: Keys.hiddenBundles)
        if notify {
            NotificationCenter.default.post(name: .hiddenAppsDidChange, object: bundleIdentifier)
        }
        return true
    }

    func seedHiddenBundlesIfNeeded(_ bundles: Set<String>) {
        guard !hasInitializedHiddenBundles else { return }
        hiddenBundleIdentifiers = bundles
        defaults.set(hiddenBundleIdentifiers.sorted(), forKey: Keys.hiddenBundles)
    }

    @discardableResult
    func recordKnownMenuBarApps(_ apps: [String: String]) -> Bool {
        var changed = false
        for (bundleID, name) in apps where !bundleID.isEmpty {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveName = trimmed.isEmpty ? bundleID : trimmed
            if knownMenuBarApps[bundleID] != effectiveName {
                knownMenuBarApps[bundleID] = effectiveName
                changed = true
            }
        }
        if changed {
            defaults.set(knownMenuBarApps, forKey: Keys.knownMenuBarApps)
        }
        return changed
    }

    func removeKnownMenuBarApp(_ bundleIdentifier: String) {
        let removedKnown = knownMenuBarApps.removeValue(forKey: bundleIdentifier) != nil
        let removedHidden = hiddenBundleIdentifiers.remove(bundleIdentifier) != nil
        if removedKnown {
            defaults.set(knownMenuBarApps, forKey: Keys.knownMenuBarApps)
        }
        if removedHidden {
            defaults.set(hiddenBundleIdentifiers.sorted(), forKey: Keys.hiddenBundles)
        }
        if removedKnown || removedHidden {
            NotificationCenter.default.post(name: .hiddenAppsDidChange, object: bundleIdentifier)
        }
    }

    func resetAllHiddenBundles() {
        let hadHidden = !hiddenBundleIdentifiers.isEmpty
        hiddenBundleIdentifiers.removeAll()
        defaults.set([String](), forKey: Keys.hiddenBundles)
        if hadHidden {
            NotificationCenter.default.post(name: .hiddenAppsDidChange, object: nil)
        }
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .preferencesDidChange, object: nil)
    }
}
