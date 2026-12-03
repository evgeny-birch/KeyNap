import Testing
@testable import KeyNapCore

private let s: UInt64 = 1_000_000_000
private let abortInputs: [SessionInput] = [.systemWillSleep, .screenLocked, .sessionResignedActive, .tapLost, .quit]
private let allInputs: [SessionInput] = [
    .startKeyboardOnly, .startEverything(presetSeconds: 30), .cancel, .tick, .holdCompleted,
] + abortInputs

/// Builds a machine in a given state by replaying valid inputs.
private func machine(in target: String, clock: FakeClock) -> SessionMachine {
    var m = SessionMachine()
    switch target {
    case "idle": break
    case "arming": _ = m.handle(.startEverything(presetSeconds: 30), now: clock.nowNanos())
    case "lockedK": _ = m.handle(.startKeyboardOnly, now: clock.nowNanos())
    case "lockedA":
        _ = m.handle(.startEverything(presetSeconds: 30), now: clock.nowNanos())
        clock.advance(seconds: 3)
        _ = m.handle(.tick, now: clock.nowNanos())
    case "unlocked":
        _ = m.handle(.startKeyboardOnly, now: clock.nowNanos())
        _ = m.handle(.holdCompleted, now: clock.nowNanos())
    default: Issue.record("unknown state \(target)")
    }
    return m
}

@Suite("SessionMachine — every arrow of the state diagram")
struct TransitionTests {
    @Test func idleToLockedKeyboard() {
        var m = SessionMachine()
        let e = m.handle(.startKeyboardOnly, now: 5 * s)
        let d = 5 * s + 600 * s
        #expect(m.state == .locked(mode: .keyboardOnly, deadlineNanos: d))
        #expect(e == [.installTap(mode: .keyboardOnly, deadlineNanos: d), .showOverlay(m.state)])
    }

    @Test func idleToArmingWithValidatedPreset() {
        var m = SessionMachine()
        let e = m.handle(.startEverything(presetSeconds: 99999), now: 5 * s)
        #expect(m.state == .arming(mode: .everything, presetSeconds: 60, lockAtNanos: 8 * s))
        #expect(e == [.showOverlay(m.state)])
    }

    @Test func armingCancel() {
        let c = FakeClock(); var m = machine(in: "arming", clock: c)
        #expect(m.handle(.cancel, now: c.nowNanos()) == [.hideOverlay])
        #expect(m.state == .idle)
    }

    @Test("Arming locks only after 3 s (with negative before)")
    func armingToLocked() {
        let c = FakeClock(); var m = machine(in: "arming", clock: c)
        c.advance(seconds: 2.9)
        #expect(m.handle(.tick, now: c.nowNanos()) == [])
        #expect(m.state == .arming(mode: .everything, presetSeconds: 30, lockAtNanos: c.nowNanos() + UInt64(0.1 * Double(s))))
        let lockAt = c.nowNanos() + UInt64(0.1 * Double(s))
        #expect(m.handle(.tick, now: lockAt - 1) == [])            // exact boundary: 1 ns early is still arming
        #expect(m.state == .arming(mode: .everything, presetSeconds: 30, lockAtNanos: lockAt))
        c.advance(seconds: 0.1)
        let e = m.handle(.tick, now: c.nowNanos())
        let d = c.nowNanos() + 30 * s
        #expect(m.state == .locked(mode: .everything, deadlineNanos: d))
        #expect(e == [.installTap(mode: .everything, deadlineNanos: d), .showOverlay(m.state)])
    }

    @Test("Late arming tick (main-thread stall): the full preset starts when the lock actually begins")
    func lateArmingTickAnchorsDeadlineToLockStart() {
        let c = FakeClock(); var m = machine(in: "arming", clock: c)
        c.advance(seconds: 5)                                     // tick arrives 2 s after lockAt
        let lockedAt = c.nowNanos()
        _ = m.handle(.tick, now: lockedAt)
        #expect(m.state == .locked(mode: .everything, deadlineNanos: lockedAt + 30 * s))
    }

    @Test("Mode A unlocks exactly at the deadline (negative 1 ns before)")
    func lockedAToUnlockedByDeadline() {
        let c = FakeClock(); var m = machine(in: "lockedA", clock: c)
        guard case .locked(_, let d) = m.state else { Issue.record("not locked"); return }
        #expect(m.handle(.tick, now: d - 1) == [])
        let e = m.handle(.tick, now: d)
        #expect(m.state == .unlocked(hideAtNanos: d + s))
        #expect(e == [.removeTap, .showOverlay(m.state)])
    }

    @Test func lockedKUnlockedByHold() {
        let c = FakeClock(); var m = machine(in: "lockedK", clock: c)
        let e = m.handle(.holdCompleted, now: c.nowNanos())
        #expect(m.state == .unlocked(hideAtNanos: c.nowNanos() + s))
        #expect(e == [.removeTap, .showOverlay(m.state)])
    }

    @Test("Mode K unlocks at the 10-minute cap with the Unlocked banner (negative 1 ns before)")
    func lockedKUnlockedByCap() {
        let c = FakeClock(); var m = machine(in: "lockedK", clock: c)
        let start = c.nowNanos()
        #expect(m.handle(.tick, now: start + 600 * s - 1) == [])
        #expect(m.state == .locked(mode: .keyboardOnly, deadlineNanos: start + 600 * s))
        let e = m.handle(.tick, now: start + 600 * s)
        #expect(m.state == .unlocked(hideAtNanos: start + 601 * s))
        #expect(e == [.removeTap, .showOverlay(m.state)])
    }

    @Test("Full S-1 flow: arming → locked(A) → deadline → Unlocked → idle")
    func fullModeAFlow() {
        let c = FakeClock(); var m = SessionMachine()
        var effects: [SessionEffect] = []
        effects += m.handle(.startEverything(presetSeconds: 30), now: c.nowNanos())
        c.advance(seconds: 3); effects += m.handle(.tick, now: c.nowNanos())
        c.advance(seconds: 30); effects += m.handle(.tick, now: c.nowNanos())
        c.advance(seconds: 1); effects += m.handle(.tick, now: c.nowNanos())
        #expect(m.state == .idle)
        let kinds = effects.map { e -> String in
            switch e { case .installTap: "install"; case .removeTap: "remove"; case .showOverlay: "show"; case .hideOverlay: "hide" }
        }
        #expect(kinds == ["show", "install", "show", "remove", "show", "hide"])
    }

    @Test("Unlocked banner hides after 1 s (negative before)")
    func unlockedToIdle() {
        let c = FakeClock(); var m = machine(in: "unlocked", clock: c)
        guard case .unlocked(let hideAt) = m.state else { Issue.record("not unlocked"); return }
        c.advance(seconds: 0.9)
        #expect(m.handle(.tick, now: c.nowNanos()) == [])
        #expect(m.handle(.tick, now: hideAt - 1) == [])            // exact boundary
        #expect(m.state == .unlocked(hideAtNanos: hideAt))
        c.advance(seconds: 0.1)
        #expect(m.handle(.tick, now: c.nowNanos()) == [.hideOverlay])
        #expect(m.state == .idle)
    }

    @Test("Abort inputs end the session with no Unlocked banner", arguments: abortInputs)
    func abortFromEachState(input: SessionInput) {
        for (name, expected) in [("arming", [SessionEffect.hideOverlay]),
                                 ("lockedK", [.removeTap, .hideOverlay]),
                                 ("lockedA", [.removeTap, .hideOverlay]),
                                 ("unlocked", [.hideOverlay])] {
            let c = FakeClock(); var m = machine(in: name, clock: c)
            #expect(m.handle(input, now: c.nowNanos()) == expected, "\(input) from \(name)")
            #expect(m.state == .idle)
        }
    }
}

@Suite("SessionMachine — invalid inputs are no-ops")
struct InvalidInputTests {
    /// Inputs that ARE valid per state; everything else must be a no-op (when time has not elapsed).
    static let valid: [String: [SessionInput]] = [
        "idle": [.startKeyboardOnly, .startEverything(presetSeconds: 30)],
        "arming": [.cancel] + abortInputs,
        "lockedK": [.holdCompleted] + abortInputs,
        "lockedA": abortInputs,
        "unlocked": abortInputs,
    ]

    @Test(arguments: ["idle", "arming", "lockedK", "lockedA", "unlocked"])
    func invalidInputsDoNothing(stateName: String) {
        for input in allInputs where !(Self.valid[stateName]!.contains(input)) {
            let c = FakeClock(); var m = machine(in: stateName, clock: c)
            let before = m.state
            #expect(m.handle(input, now: c.nowNanos()) == [], "\(input) in \(stateName)")
            #expect(m.state == before, "\(input) changed \(stateName)")
        }
    }

    @Test("holdCompleted in mode A has no effect")
    func holdInModeA() {
        let c = FakeClock(); var m = machine(in: "lockedA", clock: c)
        let before = m.state
        #expect(m.handle(.holdCompleted, now: c.nowNanos()) == [])
        #expect(m.state == before)
    }
}

@Suite("SessionMachine — install/remove pairing")
struct PairingTests {
    /// Deterministic xorshift so failures are reproducible.
    struct RNG: RandomNumberGenerator {
        var x: UInt64
        mutating func next() -> UInt64 { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return x }
    }

    @Test("Random input sequences: every installTap is followed by exactly one removeTap", arguments: 1...200)
    func pairing(seed: Int) {
        var rng = RNG(x: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1)
        let c = FakeClock(); var m = SessionMachine()
        var installed = false
        var installs = 0
        for _ in 0..<60 {
            if Bool.random(using: &rng) { c.advance(seconds: Double(Int.random(in: 0...700, using: &rng))) }
            let input = allInputs.randomElement(using: &rng)!
            for effect in m.handle(input, now: c.nowNanos()) {
                switch effect {
                case .installTap:
                    #expect(!installed, "double install (seed \(seed))")
                    installed = true; installs += 1
                case .removeTap:
                    #expect(installed, "remove without install (seed \(seed))")
                    installed = false
                default: break
                }
            }
            // Invariant: the tap exists only while locked.
            if case .locked = m.state { #expect(installed) } else { #expect(!installed, "tap alive in \(m.state)") }
        }
        // Close out: quit always leaves no tap.
        for effect in m.handle(.quit, now: c.nowNanos()) where effect == .removeTap { installed = false }
        #expect(!installed, "tap left installed after quit (seed \(seed), installs \(installs))")
        #expect(m.state == .idle)
    }
}
