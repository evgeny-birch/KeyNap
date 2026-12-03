import Foundation

/// Minimal key-value store used by `Settings`. `UserDefaults` conforms. Tests use an in-memory store for
/// writes and the volatile registration domain of `UserDefaults` for read-path checks, so they persist nothing.
public protocol PreferenceStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: PreferenceStore {}

/// The only two values KeyNap persists. Storage is injected for tests.
public struct Settings {
    static let presetKey = "lastPresetSeconds"
    static let launchAtLoginKey = "launchAtLogin"

    private let store: PreferenceStore

    public init(store: PreferenceStore = UserDefaults.standard) {
        self.store = store
    }

    /// Always one of `Limits.presetsSeconds`; corrupted or missing values fall back to the default.
    public var lastPresetSeconds: Int {
        get {
            // Strict read: only an exact integer is accepted. Strings, fractional numbers and
            // missing values fall back to the default.
            guard let value = store.object(forKey: Self.presetKey) as? Int else { return Limits.defaultPresetSeconds }
            return Limits.validatedPreset(value)
        }
        nonmutating set {
            store.set(Limits.validatedPreset(newValue), forKey: Self.presetKey)
        }
    }

    public var launchAtLogin: Bool {
        get { store.object(forKey: Self.launchAtLoginKey) as? Bool ?? false }
        nonmutating set { store.set(newValue, forKey: Self.launchAtLoginKey) }
    }
}
