import Foundation
import KeyNapCore
import Observation

/// Pure presentation state for overlays S4–S7. Time is always passed in (monotonic nanos).
@MainActor
@Observable
final class OverlayViewModel {
    enum Screen: Equatable {
        case hidden
        case keyboardLocked      // S4 (+ secure input banner variant)
        case arming              // S5
        case everythingLocked    // S6
        case unlocked            // S7
    }

    private(set) var screen: Screen = .hidden
    /// "m:ss" remaining until the deadline (S4 auto-unlock line, S6 big countdown).
    private(set) var remainingText = "0:00"
    /// Whole seconds left in arming (S5 big number).
    private(set) var armingSecondsLeft = 0
    /// 0…1 fraction of the session elapsed (S6 ring).
    private(set) var sessionProgress = 0.0
    /// 0…1 progress of the hold-to-unlock button (S4).
    private(set) var holdProgress = 0.0
    var secureInputActive = false
    var reduceMotion = false

    var showsTouchIdHint: Bool { screen == .keyboardLocked || screen == .arming || screen == .everythingLocked }
    var showsSecureInputBanner: Bool { secureInputActive && (screen == .keyboardLocked || screen == .everythingLocked) }

    @ObservationIgnored private var state: SessionState = .idle
    @ObservationIgnored private var sessionStartNanos: UInt64 = 0
    @ObservationIgnored private var holdStartNanos: UInt64?
    @ObservationIgnored private var holdFired = false
    private static let second: UInt64 = 1_000_000_000

    /// Called when the session state changes.
    func apply(_ newState: SessionState, now: UInt64) {
        if case .locked = newState, !isLocked(state) { sessionStartNanos = now }
        state = newState
        holdStartNanos = nil
        holdFired = false
        holdProgress = 0
        switch newState {
        case .idle: screen = .hidden
        case .arming: screen = .arming
        case .locked(.keyboardOnly, _): screen = .keyboardLocked
        case .locked(.everything, _): screen = .everythingLocked
        case .unlocked: screen = .unlocked
        }
        _ = update(now: now)
    }

    func holdBegan(now: UInt64) {
        guard screen == .keyboardLocked, holdStartNanos == nil, !holdFired else { return }
        holdStartNanos = now
    }

    /// Releasing before the hold completes resets progress.
    func holdEnded(now: UInt64) {
        holdStartNanos = nil
        if !holdFired { holdProgress = 0 }
    }

    /// Refreshes derived values. Returns `true` exactly once when the hold completes → send `.holdCompleted`.
    @discardableResult
    func update(now: UInt64) -> Bool {
        switch state {
        case .arming(_, _, let lockAt):
            let left = lockAt > now ? lockAt - now : 0
            armingSecondsLeft = Int((left + Self.second - 1) / Self.second)
        case .locked(_, let deadline):
            remainingText = Self.format(remainingNanos: deadline > now ? deadline - now : 0)
            let total = deadline > sessionStartNanos ? deadline - sessionStartNanos : 1
            let elapsed = now > sessionStartNanos ? now - sessionStartNanos : 0
            sessionProgress = min(1, Double(elapsed) / Double(total))
        case .idle, .unlocked:
            break
        }
        guard let start = holdStartNanos, !holdFired else { return false }
        let raw = min(1, Double(now - start) / (Limits.holdToUnlockSeconds * Double(Self.second)))
        holdProgress = reduceMotion ? (raw * 4).rounded(.down) / 4 : raw
        if raw >= 1 {
            holdFired = true
            holdStartNanos = nil
            holdProgress = 1
            return true
        }
        return false
    }

    /// "m:ss", rounding up so the display reads 1:00 at start and 0:00 only at the deadline.
    static func format(remainingNanos: UInt64) -> String {
        let seconds = Int((remainingNanos + second - 1) / second)
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    private func isLocked(_ s: SessionState) -> Bool { if case .locked = s { return true } else { return false } }
}
