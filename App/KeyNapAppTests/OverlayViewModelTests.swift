import KeyNapCore
import Testing
@testable import KeyNap

private let s: UInt64 = 1_000_000_000

@MainActor
@Suite("Overlay view model")
struct OverlayViewModelTests {
    private func lockedK(at t: UInt64) -> OverlayViewModel {
        let vm = OverlayViewModel()
        vm.apply(.locked(mode: .keyboardOnly, deadlineNanos: t + 600 * s), now: t)
        return vm
    }

    @Test("Hold 1.4 s then release → no unlock, progress resets")
    func shortHold() {
        let vm = lockedK(at: 0)
        vm.holdBegan(now: 10 * s)
        #expect(vm.update(now: 10 * s + 1_400_000_000) == false)
        #expect(vm.holdProgress > 0.9)
        vm.holdEnded(now: 10 * s + 1_400_000_000)
        #expect(vm.holdProgress == 0)
        #expect(vm.update(now: 20 * s) == false)
    }

    @Test("Hold 1.5 s → exactly one holdCompleted")
    func fullHold() {
        let vm = lockedK(at: 0)
        vm.holdBegan(now: 10 * s)
        #expect(vm.update(now: 11 * s) == false)
        #expect(vm.update(now: 11 * s + 500_000_000) == true)
        #expect(vm.update(now: 12 * s) == false)
        vm.holdEnded(now: 12 * s)
        vm.holdBegan(now: 13 * s)
        #expect(vm.update(now: 20 * s) == false)
    }

    @Test("Negative: hold is ignored outside mode K")
    func holdIgnoredInModeA() {
        let vm = OverlayViewModel()
        vm.apply(.locked(mode: .everything, deadlineNanos: 300 * s), now: 0)
        vm.holdBegan(now: 1 * s)
        #expect(vm.update(now: 5 * s) == false)
        #expect(vm.holdProgress == 0)
    }

    @Test("Reduce Motion → stepped progress in quarters")
    func reduceMotion() {
        let vm = lockedK(at: 0)
        vm.reduceMotion = true
        vm.holdBegan(now: 0)
        vm.update(now: 600_000_000)            // 0.4 → 0.25
        #expect(vm.holdProgress == 0.25)
    }

    @Test("Time formatting", arguments: [
        (UInt64(600) * s, "10:00"), (47 * s, "0:47"), (0, "0:00"), (s - 1, "0:01"), (60 * s, "1:00"), (61 * s, "1:01"),
    ])
    func format(nanos: UInt64, text: String) {
        #expect(OverlayViewModel.format(remainingNanos: nanos) == text)
    }

    @Test("Countdown never negative past the deadline")
    func neverNegative() {
        let vm = OverlayViewModel()
        vm.apply(.locked(mode: .everything, deadlineNanos: 30 * s), now: 0)
        vm.update(now: 45 * s)
        #expect(vm.remainingText == "0:00")
        #expect(vm.sessionProgress == 1)
    }

    @Test("Screens per state and Touch ID hint on S4/S5/S6")
    func screensAndHint() {
        let vm = OverlayViewModel()
        let cases: [(SessionState, OverlayViewModel.Screen, Bool)] = [
            (.arming(mode: .everything, presetSeconds: 30, lockAtNanos: 3 * s), .arming, true),
            (.locked(mode: .keyboardOnly, deadlineNanos: 600 * s), .keyboardLocked, true),
            (.locked(mode: .everything, deadlineNanos: 30 * s), .everythingLocked, true),
            (.unlocked(hideAtNanos: s), .unlocked, false),
            (.idle, .hidden, false),
        ]
        for (state, screen, hint) in cases {
            vm.apply(state, now: 0)
            #expect(vm.screen == screen)
            #expect(vm.showsTouchIdHint == hint, "\(screen)")
        }
    }

    @Test("Arming shows whole seconds left, rounding up")
    func armingSeconds() {
        let vm = OverlayViewModel()
        vm.apply(.arming(mode: .everything, presetSeconds: 30, lockAtNanos: 3 * s), now: 0)
        #expect(vm.armingSecondsLeft == 3)
        vm.update(now: 2 * s + 1)
        #expect(vm.armingSecondsLeft == 1)
    }

    @Test("Secure Input banner only while locked and flag set (negative pair)")
    func secureBanner() {
        let vm = lockedK(at: 0)
        #expect(vm.showsSecureInputBanner == false)
        vm.secureInputActive = true
        #expect(vm.showsSecureInputBanner == true)
        vm.apply(.unlocked(hideAtNanos: s), now: 0)
        #expect(vm.showsSecureInputBanner == false)
    }
}
