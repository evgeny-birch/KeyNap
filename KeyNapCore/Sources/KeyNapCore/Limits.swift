/// Fixed limits. None of these are user-configurable.
public enum Limits {
    /// Allowed "Lock Everything" presets, seconds.
    public static let presetsSeconds: [Int] = [30, 60, 120, 300]
    /// Used when a stored preset is missing or invalid.
    public static let defaultPresetSeconds = 60
    /// Mode A can never exceed this.
    public static let everythingCapSeconds = 300
    /// Mode K failsafe auto-unlock.
    public static let keyboardCapSeconds = 600
    /// Countdown before mode A locks.
    public static let armingSeconds = 3
    /// Hold duration for the unlock button in mode K.
    public static let holdToUnlockSeconds = 1.5
    /// Watchdog fires this long after the deadline.
    public static let watchdogGraceSeconds = 2
    /// How long the "Unlocked" banner stays visible.
    public static let unlockedBannerSeconds = 1.0

    static let nanosPerSecond: UInt64 = 1_000_000_000

    /// Returns `seconds` if it is an allowed preset, otherwise the default.
    public static func validatedPreset(_ seconds: Int) -> Int {
        presetsSeconds.contains(seconds) ? seconds : defaultPresetSeconds
    }

    /// Deadline for a new session. Mode A uses a validated preset (never above the cap);
    /// mode K always uses the keyboard failsafe cap.
    public static func deadline(mode: LockMode, presetSeconds: Int, startNanos: UInt64) -> UInt64 {
        let seconds: Int
        switch mode {
        case .everything: seconds = min(validatedPreset(presetSeconds), everythingCapSeconds)
        case .keyboardOnly: seconds = keyboardCapSeconds
        }
        return startNanos + UInt64(seconds) * nanosPerSecond
    }
}
