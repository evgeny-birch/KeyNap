import Foundation
import Testing
@testable import KeyNapCore

/// In-memory store: tests never touch ~/Library/Preferences.
final class MemoryStore: PreferenceStore {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@Suite("Limits — presets and deadlines")
struct LimitsTests {
    @Test("Allowed presets are kept", arguments: [30, 60, 120, 300])
    func allowedKept(seconds: Int) {
        #expect(Limits.validatedPreset(seconds) == seconds)
    }

    @Test("Invalid presets fall back to 60", arguments: [99999, -1, 0, 45, 301, Int.max, Int.min])
    func invalidFallsBack(seconds: Int) {
        #expect(Limits.validatedPreset(seconds) == 60)
    }

    @Test("Mode A deadline never exceeds start + 300 s", arguments: [30, 60, 120, 300, 99999, -1, Int.max])
    func everythingDeadlineCapped(preset: Int) {
        let start: UInt64 = 1_000
        let d = Limits.deadline(mode: .everything, presetSeconds: preset, startNanos: start)
        #expect(d > start)
        #expect(d <= start + 300 * 1_000_000_000)
    }

    @Test func everythingDeadlineMatchesPreset() {
        #expect(Limits.deadline(mode: .everything, presetSeconds: 30, startNanos: 5) == 5 + 30 * 1_000_000_000)
    }

    @Test("Mode K deadline is always the 10-minute failsafe", arguments: [30, 300, 99999])
    func keyboardDeadline(preset: Int) {
        #expect(Limits.deadline(mode: .keyboardOnly, presetSeconds: preset, startNanos: 0) == 600 * 1_000_000_000)
    }
}

@Suite("Settings — persisted values")
struct SettingsTests {
    @Test func missingPresetIsDefault() {
        let d = MemoryStore()
        #expect(Settings(store: d).lastPresetSeconds == 60)
    }

    @Test("Corrupted stored preset reads back as 60", arguments: [99999, -5, 0, 7])
    func corruptedPreset(raw: Int) {
        let d = MemoryStore()
        d.set(raw, forKey: "lastPresetSeconds")            // simulate corruption below the API
        #expect(Settings(store: d).lastPresetSeconds == 60)
    }

    @Test("Valid preset round-trips through storage", arguments: [30, 120, 300])
    func roundTrip(seconds: Int) {
        let d = MemoryStore()
        Settings(store: d).lastPresetSeconds = seconds
        #expect(d.values["lastPresetSeconds"] as? Int == seconds)   // asserted on storage, not the API
        #expect(Settings(store: d).lastPresetSeconds == seconds)
    }

    @Test func writingInvalidPresetStoresDefault() {
        let d = MemoryStore()
        Settings(store: d).lastPresetSeconds = 99999
        #expect(d.values["lastPresetSeconds"] as? Int == 60)
    }

    @Test("Wrong-type corruption falls back to 60")
    func wrongTypeCorruption() {
        let values: [Any] = ["abc", "300", 300.9, 120.5, true, Data([1, 2]), [30]]
        for v in values {
            let d = MemoryStore()
            d.set(v, forKey: "lastPresetSeconds")
            #expect(Settings(store: d).lastPresetSeconds == 60, "value \(v)")
        }
    }

    @Test("Corrupted settings chained into the effective mode A duration stay within presets")
    func effectiveDurationFromCorruptedSettings() {
        let values: [Any] = [99999, -1, "abc", 300.9, Int.max, 30, 300]
        for v in values {
            let d = MemoryStore()
            d.set(v, forKey: "lastPresetSeconds")
            let start: UInt64 = 7
            let deadline = Limits.deadline(mode: .everything, presetSeconds: Settings(store: d).lastPresetSeconds, startNanos: start)
            let seconds = Int((deadline - start) / 1_000_000_000)
            #expect(Limits.presetsSeconds.contains(seconds), "value \(v) → \(seconds) s")
        }
    }

    @Test func launchAtLoginRoundTrip() {
        let d = MemoryStore()
        #expect(Settings(store: d).launchAtLogin == false)
        Settings(store: d).launchAtLogin = true
        #expect(d.values["launchAtLogin"] as? Bool == true)
    }

    @Test("Only the two documented keys are written")
    func onlyTwoKeys() {
        let d = MemoryStore()
        let s = Settings(store: d)
        s.lastPresetSeconds = 120
        s.launchAtLogin = true
        let keys = Set(d.values.keys)
        #expect(keys == ["lastPresetSeconds", "launchAtLogin"])
    }
}

@Suite("Settings read path through real UserDefaults bridging (volatile registration domain, nothing on disk)")
struct RealDefaultsTests {
    /// Only `register(defaults:)` is used: the registration domain is in-memory, so no plist is ever created.
    /// NOTE: the registration domain is shared by every UserDefaults instance in the process, so exactly ONE test
    /// (`corruptedRealValues`) touches it, and nothing else in this target reads real UserDefaults values.
    /// The "missing value → 60" case is proven with MemoryStore (`missingPresetIsDefault`).
    private func registered(_ value: Any) -> UserDefaults {
        let d = UserDefaults(suiteName: "KeyNapCoreTests.volatile")!
        d.register(defaults: ["lastPresetSeconds": value])
        return d
    }

    /// Expected effective preset per real bridging: exact integers that are presets are kept; NSNumber(true)
    /// bridges to Int 1 (not a preset → 60); 120.0 bridges to Int 120 (a preset → kept); 300.9 does not
    /// bridge to Int (→ 60); strings and data never bridge (→ 60).
    @Test("Corrupted real-UserDefaults values → effective mode A duration is always a preset")
    func corruptedRealValues() {
        let cases: [(Any, Int)] = [
            (99999, 60), (-1, 60), (Int.max, 60), (300.9, 60), (120.0, 120), (true, 60), ("300", 60),
            (Data([1, 2]), 60), (30, 30), (300, 300),
        ]
        for (value, expectedPreset) in cases {
            let settings = Settings(store: registered(value))
            #expect(settings.lastPresetSeconds == expectedPreset, "value \(value)")
            let start: UInt64 = 7
            let deadline = Limits.deadline(mode: .everything, presetSeconds: settings.lastPresetSeconds, startNanos: start)
            let seconds = Int((deadline - start) / 1_000_000_000)
            #expect(Limits.presetsSeconds.contains(seconds), "value \(value) → \(seconds) s")
        }
    }

    @Test("UserDefaults conforms to PreferenceStore (compile-time + identity)")
    func conformance() {
        let store: PreferenceStore = UserDefaults(suiteName: "KeyNapCoreTests.volatile.conf")!
        #expect(store is UserDefaults)
    }
}
