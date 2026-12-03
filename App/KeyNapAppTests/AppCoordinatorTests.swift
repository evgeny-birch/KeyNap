import AppKit
import KeyNapCore
import Synchronization
import Testing
@testable import KeyNap

private let s: UInt64 = 1_000_000_000

final class StepClock: MonotonicClock {
    private let v = Mutex<UInt64>(1_000 * 1_000_000_000)
    func nowNanos() -> UInt64 { v.withLock { $0 } }
    func advance(_ seconds: Double) { v.withLock { $0 += UInt64(seconds * 1e9) } }
}

/// One log shared by all fakes so tests can assert the ORDER across tap and overlay effects.
@MainActor final class EffectLog { var entries: [String] = [] }

@MainActor final class FakeTap: TapControlling {
    let log: EffectLog
    init(log: EffectLog) { self.log = log }
    var calls: [String] = [] { didSet { if let last = calls.last, calls.count > oldValue.count { log.entries.append("tap." + last) } } }
    var failStart = false
    var isHealthy = true
    var onTapLost: @MainActor () -> Void = {}
    func start(mode: LockMode, deadlineNanos: UInt64) throws {
        if failStart { calls.append("start-failed"); throw EventTapService.StartError.tapCreateFailed }
        calls.append("start(\(mode))")
    }
    func stop() { calls.append("stop") }
}

@MainActor final class FakeOverlay: OverlayPresenting {
    let log: EffectLog
    init(log: EffectLog) { self.log = log }
    let model = OverlayViewModel()
    var calls: [String] = [] { didSet { if let last = calls.last, calls.count > oldValue.count { log.entries.append("overlay." + last) } } }
    func show() { calls.append("show(\(model.screen))") }
    func hide() { calls.append("hide") }
}

@MainActor final class FakePermission: PermissionChecking {
    var isTrusted: Bool
    var prompts = 0
    init(_ t: Bool) { isTrusted = t }
    func requestSystemPrompt() -> Bool { prompts += 1; return isTrusted }
}

@MainActor
@Suite("AppCoordinator")
struct AppCoordinatorTests {
    let log = EffectLog()
    let tap: FakeTap, overlay: FakeOverlay
    let clock = StepClock()
    init() { tap = FakeTap(log: log); overlay = FakeOverlay(log: log) }

    func make(trusted: Bool = true) -> (AppCoordinator, FakePermission) {
        let p = FakePermission(trusted)
        return (AppCoordinator(tap: tap, overlay: overlay, permission: p, clock: clock, secureInput: { false }), p)
    }

    @Test("Mode A full flow routes effects in order")
    func modeAFlow() {
        let (c, _) = make()
        c.send(.startEverything(presetSeconds: 30))
        #expect(overlay.calls == ["show(arming)"])
        #expect(tap.calls.isEmpty)                       // input still works while arming
        clock.advance(3); c.tick()
        #expect(tap.calls == ["start(everything)"])
        #expect(overlay.calls.last == "show(everythingLocked)")
        clock.advance(30); c.tick()
        #expect(tap.calls == ["start(everything)", "stop"])
        #expect(overlay.calls.last == "show(unlocked)")
        clock.advance(1); c.tick()
        #expect(overlay.calls.last == "hide")
        #expect(!c.isSessionActive)
        // Global order across tap and overlay (install before showing locked; remove before "Unlocked").
        #expect(log.entries == ["overlay.show(arming)", "tap.start(everything)", "overlay.show(everythingLocked)",
                                "tap.stop", "overlay.show(unlocked)", "overlay.hide"])
    }

    @Test("Mode K: hold 1.5 s via overlay unlocks")
    func modeKHold() {
        let (c, _) = make()
        c.send(.startKeyboardOnly)
        #expect(tap.calls == ["start(keyboardOnly)"])
        c.holdBegan()
        clock.advance(1.4); c.tick()
        #expect(tap.calls == ["start(keyboardOnly)"])    // negative: not yet
        clock.advance(0.1); c.tick()
        #expect(tap.calls == ["start(keyboardOnly)", "stop"])
        #expect(overlay.calls.last == "show(unlocked)")
        #expect(log.entries == ["tap.start(keyboardOnly)", "overlay.show(keyboardLocked)", "tap.stop", "overlay.show(unlocked)"])
    }

    @Test("No permission → no start, system prompt + onboarding")
    func noPermission() {
        let (c, p) = make(trusted: false)
        var onboarding = 0
        c.onPermissionMissing = { onboarding += 1 }
        c.send(.startKeyboardOnly)
        #expect(tap.calls.isEmpty)
        #expect(overlay.calls.isEmpty)
        #expect(p.prompts == 1)
        #expect(onboarding == 1)
        #expect(!c.isSessionActive)
    }

    @Test("Mode A: tap install failure after arming ends the session, notifies the user, never shows a lock")
    func modeATapStartFailure() {
        let (c, _) = make()
        var failed = 0
        c.onLockFailed = { failed += 1 }
        tap.failStart = true
        c.send(.startEverything(presetSeconds: 30))
        clock.advance(3); c.tick()
        #expect(!c.isSessionActive)
        #expect(failed == 1)
        #expect(log.entries == ["overlay.show(arming)", "tap.start-failed", "tap.stop", "overlay.hide"])
        #expect(!overlay.calls.contains("show(everythingLocked)"))
    }

    @Test("Tap creation failure ends the session — never shows a fake lock")
    func tapStartFailure() {
        let (c, _) = make()
        var failed = 0
        c.onLockFailed = { failed += 1 }
        tap.failStart = true
        c.send(.startKeyboardOnly)
        #expect(failed == 1)
        #expect(tap.calls == ["start-failed", "stop"])   // defensive idempotent stop after a failed start
        #expect(overlay.calls.last == "hide")
        #expect(!c.isSessionActive)
    }

    @Test("Tap lost (watchdog / endSession) ends the session without the Unlocked banner", arguments: [
        SessionInput.tapLost, .systemWillSleep, .screenLocked, .sessionResignedActive, .quit,
    ])
    func abortInputs(input: SessionInput) {
        let (c, _) = make()
        c.send(.startKeyboardOnly)
        c.send(input)
        #expect(tap.calls == ["start(keyboardOnly)", "stop"])
        #expect(overlay.calls.last == "hide")
        #expect(!overlay.calls.contains("show(unlocked)"))
        #expect(log.entries == ["tap.start(keyboardOnly)", "overlay.show(keyboardLocked)", "tap.stop", "overlay.hide"])
    }

    @Test("Cancel during arming hides the overlay and never touches the tap")
    func cancelDuringArming() {
        let (c, _) = make()
        c.send(.startEverything(presetSeconds: 30))
        c.send(.cancel)
        #expect(log.entries == ["overlay.show(arming)", "overlay.hide"])
        #expect(!c.isSessionActive)
        clock.advance(5); c.tick()
        #expect(tap.calls.isEmpty, "no install after a cancelled arming")
    }

    @Test("Abort inputs during arming hide the overlay without installing the tap", arguments: [
        SessionInput.systemWillSleep, .screenLocked, .sessionResignedActive, .quit,
    ])
    func abortDuringArming(input: SessionInput) {
        let (c, _) = make()
        c.send(.startEverything(presetSeconds: 30))
        c.send(input)
        clock.advance(5); c.tick()
        #expect(log.entries == ["overlay.show(arming)", "overlay.hide"])
        #expect(tap.calls.isEmpty)
        #expect(!c.isSessionActive)
    }

    @Test("Abort inputs from mode A locked remove the tap before hiding, no Unlocked banner", arguments: [
        SessionInput.tapLost, .systemWillSleep, .screenLocked, .sessionResignedActive, .quit,
    ])
    func abortFromModeALocked(input: SessionInput) {
        let (c, _) = make()
        c.send(.startEverything(presetSeconds: 30))
        clock.advance(3); c.tick()
        c.send(input)
        #expect(log.entries == ["overlay.show(arming)", "tap.start(everything)", "overlay.show(everythingLocked)",
                                "tap.stop", "overlay.hide"])
        #expect(!c.isSessionActive)
    }

    @Test("Unhealthy tap (invalidated by the system) ends the session on the next tick; healthy does not")
    func unhealthyTap() {
        let (c, _) = make()
        c.send(.startKeyboardOnly)
        c.tick()
        #expect(c.isSessionActive)                       // negative: healthy tap keeps the session
        tap.isHealthy = false
        c.tick()
        #expect(!c.isSessionActive)
        #expect(tap.calls.last == "stop")
    }

    @Test("Hold works while the button is physically held: the ticker fires in event-tracking run-loop mode")
    func tickerRunsDuringMouseTracking() {
        let (c, _) = make()
        c.send(.startKeyboardOnly)
        #expect(c.tickerForTesting != nil)
        // Simulate the hold: while a mouse button is down, AppKit spins the main run loop in .eventTracking.
        // Only the REAL ticker (not a direct tick() call) can complete the hold here.
        c.holdBegan()
        clock.advance(1.6)
        let end = Date(timeIntervalSinceNow: 0.6)
        while Date() < end && tap.calls.count < 2 {          // run(mode:before:) runs the loop only once per call
            RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.05))
        }
        #expect(tap.calls == ["start(keyboardOnly)", "stop"], "ticker did not fire in .eventTracking mode — hold-to-unlock cannot progress")
    }

    @Test("onTapLost from the service is wired to .tapLost")
    func onTapLostWired() {
        let (c, _) = make()
        c.send(.startEverything(presetSeconds: 30))
        clock.advance(3); c.tick()
        tap.onTapLost()
        #expect(!c.isSessionActive)
        #expect(tap.calls.last == "stop")
    }
}

@MainActor
@Suite("SystemEventsObserver")
struct SystemEventsObserverTests {
    @Test("Each system notification maps to its session input", arguments: [
        ("workspace", NSWorkspace.willSleepNotification.rawValue, SessionInput.systemWillSleep),
        ("workspace", NSWorkspace.screensDidSleepNotification.rawValue, .systemWillSleep),
        ("workspace", NSWorkspace.sessionDidResignActiveNotification.rawValue, .sessionResignedActive),
        ("distributed", "com.apple.screenIsLocked", .screenLocked),
    ])
    func mapping(center: String, name: String, expected: SessionInput) async {
        let ws = NotificationCenter(), dist = NotificationCenter()
        var got: [SessionInput] = []
        let obs = SystemEventsObserver(workspace: ws, distributed: dist) { got.append($0) }
        (center == "workspace" ? ws : dist).post(name: Notification.Name(name), object: nil)
        await Task.yield()
        #expect(got == [expected])
        obs.invalidate()
    }

    @Test("Negative: unrelated notifications and the wrong center produce nothing")
    func negative() async {
        let ws = NotificationCenter(), dist = NotificationCenter()
        var got: [SessionInput] = []
        let obs = SystemEventsObserver(workspace: ws, distributed: dist) { got.append($0) }
        ws.post(name: NSWorkspace.didWakeNotification, object: nil)
        ws.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)   // wrong center
        dist.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        await Task.yield()
        #expect(got.isEmpty)
        obs.invalidate()
    }
}
