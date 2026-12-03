/// Which input a lock session blocks.
public enum LockMode: Sendable, Equatable {
    /// Mode K: keyboard blocked, pointer passes.
    case keyboardOnly
    /// Mode A: everything blocked until the deadline.
    case everything
}

/// Coarse class of an input event, derived only from its type (never its contents).
public enum EventClass: Sendable, Equatable {
    /// keyDown, keyUp, flagsChanged.
    case keyboard
    /// System-defined key events: media, brightness, volume, keyboard backlight, eject.
    case systemKey
    /// Power key, sleep, restart and shutdown system events — never blocked (emergency exit).
    case systemPower
    /// Mouse, trackpad, gestures, tablet, and aux mouse-button system events.
    case pointer
    case tapDisabled
    case other
}

/// What the event tap callback must do with an event.
public enum PolicyDecision: Sendable, Equatable {
    case pass
    case block
    case reenableTap
    case endSession
}

/// The block/pass decision for every input event.
public enum EventPolicy {
    /// - Parameters:
    ///   - isActive: whether a lock session is currently installed.
    /// - Returns: the action for the tap callback. Never `block` when `nowNanos >= deadlineNanos`.
    public static func decide(
        mode: LockMode,
        eventClass: EventClass,
        nowNanos: UInt64,
        deadlineNanos: UInt64,
        isActive: Bool
    ) -> PolicyDecision {
        let beforeDeadline = isActive && nowNanos < deadlineNanos

        if eventClass == .tapDisabled {
            return beforeDeadline ? .reenableTap : .endSession
        }
        guard beforeDeadline, eventClass != .systemPower else { return .pass }

        switch mode {
        case .everything:
            return .block
        case .keyboardOnly:
            switch eventClass {
            case .keyboard, .systemKey: return .block
            case .pointer, .other, .tapDisabled, .systemPower: return .pass
            }
        }
    }
}
