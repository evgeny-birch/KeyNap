/// Lock session lifecycle (state diagram).
public enum SessionState: Sendable, Equatable {
    case idle
    case arming(mode: LockMode, presetSeconds: Int, lockAtNanos: UInt64)
    case locked(mode: LockMode, deadlineNanos: UInt64)
    case unlocked(hideAtNanos: UInt64)
}

/// Everything that can happen to a session.
public enum SessionInput: Sendable, Equatable {
    case startKeyboardOnly
    case startEverything(presetSeconds: Int)
    case cancel
    /// Periodic clock tick from the UI timer; drives arming → locked, locked → unlocked, unlocked → idle.
    case tick
    /// The overlay's hold-to-unlock button was held long enough (mode K only).
    case holdCompleted
    case systemWillSleep
    case screenLocked
    case sessionResignedActive
    case tapLost
    case quit
}

/// Side effects the app layer must perform, in order.
public enum SessionEffect: Sendable, Equatable {
    case installTap(mode: LockMode, deadlineNanos: UInt64)
    case removeTap
    case showOverlay(SessionState)
    case hideOverlay
}

/// Pure state machine. Holds no timers and reads no clock: `now` is always passed in.
public struct SessionMachine: Sendable {
    public private(set) var state: SessionState = .idle

    public init() {}

    private static func nanos(_ seconds: Double) -> UInt64 { UInt64(seconds * 1_000_000_000) }

    /// Applies `input` at monotonic time `now` and returns the effects to perform.
    /// Invalid inputs for the current state return `[]` and leave the state unchanged.
    public mutating func handle(_ input: SessionInput, now: UInt64) -> [SessionEffect] {
        switch (state, input) {

        // Start
        case (.idle, .startKeyboardOnly):
            return lock(mode: .keyboardOnly, presetSeconds: Limits.keyboardCapSeconds, now: now)

        case (.idle, .startEverything(let preset)):
            state = .arming(mode: .everything,
                            presetSeconds: Limits.validatedPreset(preset),
                            lockAtNanos: now + Self.nanos(Double(Limits.armingSeconds)))
            return [.showOverlay(state)]

        // Arming
        case (.arming, .cancel):
            state = .idle
            return [.hideOverlay]

        case (.arming(let mode, let preset, let lockAt), .tick) where now >= lockAt:
            return lock(mode: mode, presetSeconds: preset, now: now)

        // Locked → unlocked
        case (.locked(_, let deadline), .tick) where now >= deadline:
            return unlock(now: now)

        case (.locked(.keyboardOnly, _), .holdCompleted):
            return unlock(now: now)

        // Unlocked banner → idle
        case (.unlocked(let hideAt), .tick) where now >= hideAt:
            state = .idle
            return [.hideOverlay]

        // Abort paths: end immediately, no "Unlocked" banner.
        case (.arming, .systemWillSleep), (.arming, .screenLocked), (.arming, .sessionResignedActive),
             (.arming, .tapLost), (.arming, .quit),
             (.unlocked, .systemWillSleep), (.unlocked, .screenLocked), (.unlocked, .sessionResignedActive),
             (.unlocked, .tapLost), (.unlocked, .quit):
            state = .idle
            return [.hideOverlay]

        case (.locked, .systemWillSleep), (.locked, .screenLocked), (.locked, .sessionResignedActive),
             (.locked, .tapLost), (.locked, .quit):
            state = .idle
            return [.removeTap, .hideOverlay]

        default:
            return []
        }
    }

    private mutating func lock(mode: LockMode, presetSeconds: Int, now: UInt64) -> [SessionEffect] {
        let deadline = Limits.deadline(mode: mode, presetSeconds: presetSeconds, startNanos: now)
        state = .locked(mode: mode, deadlineNanos: deadline)
        return [.installTap(mode: mode, deadlineNanos: deadline), .showOverlay(state)]
    }

    private mutating func unlock(now: UInt64) -> [SessionEffect] {
        state = .unlocked(hideAtNanos: now + Self.nanos(Limits.unlockedBannerSeconds))
        return [.removeTap, .showOverlay(state)]
    }
}
