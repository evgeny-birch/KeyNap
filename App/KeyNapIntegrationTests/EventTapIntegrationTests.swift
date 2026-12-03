@preconcurrency import CoreFoundation
import AppKit
import ApplicationServices
import CoreGraphics
import IOKit.hidsystem
import KeyNapCore
import Synchronization
import XCTest
@testable import KeyNap

/// Real event-tap tests. Require Accessibility for the test host (KeyNap.app).
/// Without it they FAIL with an explicit message — they never skip.
///
/// Safety of the synthetic events:
/// - every event carries a unique per-test marker in `eventSourceUserData`; the observer counts only those;
/// - keys: F19 (unbound) and a modifier-free flagsChanged; system-defined events use unused codes;
/// - clicks and scrolls are aimed at a borderless test window owned by this process, never at the user's other apps.
@MainActor
final class EventTapIntegrationTests: XCTestCase {
    private var service: EventTapService!
    private var observer: MarkerObserver!
    private var target: NSWindow!
    private let marker = Int64.random(in: 1_000_000...Int64.max)
    private static let second: UInt64 = 1_000_000_000

    override func setUp() async throws {
        guard AXIsProcessTrusted() else {
            // A thrown error from setUp is recorded as a FAILURE (never a skip).
            throw MissingPermission()
        }
        // Secure Input hides keystrokes from every listen-only tap, so keyboard assertions would fail as a
        // confusing "0 != 1". Fail loudly with the cause instead (never skip).
        guard !SecureInputMonitor.isActive else { throw SecureInputActive() }
        service = EventTapService()
        observer = try MarkerObserver(marker: marker)
        target = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 120, height: 120),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        target.level = .floating
        target.orderFrontRegardless()
    }

    override func tearDown() async throws {
        // Secure Input switched on mid-test (e.g. a password prompt): name it next to any keyboard failure.
        if SecureInputMonitor.isActive { XCTFail(SecureInputActive.message) }
        service?.stop()
        observer?.stop()
        target?.orderOut(nil)
    }

    private func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    // MARK: - Baseline (negative): without a lock every probe reaches the observer

    func testObserverSeesEveryProbeWithoutLock() {
        postAllProbes()
        settle()
        assertCounts(keyDown: 1, keyUp: 1, flags: 1, moved: 1, click: 1, scroll: 1, media: 1, auxMouse: 1)
    }

    // MARK: - Mode K

    func testModeKBlocksKeyboardButPassesPointer() throws {
        try service.start(mode: .keyboardOnly, deadlineNanos: now() + 20 * Self.second)
        postAllProbes()
        settle()
        assertCounts(keyDown: 0, keyUp: 0, flags: 0, moved: 1, click: 1, scroll: 1, media: 0, auxMouse: 1)
    }

    // MARK: - Mode A

    func testModeABlocksEverything() throws {
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        postAllProbes()
        settle()
        assertCounts(keyDown: 0, keyUp: 0, flags: 0, moved: 0, click: 0, scroll: 0, media: 0, auxMouse: 0)
    }

    // MARK: - Fail-open after the deadline even without stop()

    func testPassesAfterDeadlineWithoutStop() throws {
        try service.start(mode: .everything, deadlineNanos: now() + Self.second / 4)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(service.isRunning, "watchdog must not have fired yet (deadline + 2 s)")
        postAllProbes()
        settle()
        assertCounts(keyDown: 1, keyUp: 1, flags: 1, moved: 1, click: 1, scroll: 1, media: 1, auxMouse: 1)
    }

    func testModeKPassesKeyboardAfterDeadlineWithoutStop() throws {
        try service.start(mode: .keyboardOnly, deadlineNanos: now() + Self.second / 4)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(service.isRunning)
        postAllProbes()
        settle()
        assertCounts(keyDown: 1, keyUp: 1, flags: 1, moved: 1, click: 1, scroll: 1, media: 1, auxMouse: 1)
    }

    // MARK: - Watchdog timing: not before deadline + ~2 s, and by deadline + 2 s (+ tolerance)

    func testWatchdogTimingAndRealTeardown() throws {
        let lost = expectation(description: "onTapLost")
        service.onTapLost = { lost.fulfill() }
        let deadline = now() + Self.second / 5
        try service.start(mode: .everything, deadlineNanos: deadline)
        let session = try XCTUnwrap(service.currentSessionForTesting)
        let tap = try XCTUnwrap(session.tap)

        sleep(untilNanos: deadline + 1_500_000_000)
        XCTAssertTrue(service.isRunning, "watchdog fired before deadline + 1.9 s")
        XCTAssertTrue(CFMachPortIsValid(tap))

        sleep(untilNanos: deadline + 2_300_000_000)
        XCTAssertFalse(service.isRunning, "watchdog did not fire by deadline + 2.3 s")
        let torn = session.teardownNanos.load(ordering: .acquiring)
        XCTAssertGreaterThanOrEqual(torn, deadline + 1_900_000_000)
        XCTAssertLessThanOrEqual(torn, deadline + 2_000_000_000)
        XCTAssertFalse(CFMachPortIsValid(tap), "tap mach port must be invalidated, not just flagged")
        wait(for: [lost], timeout: 1)
    }

    // MARK: - Main thread hung → watchdog still removes the tap

    func testWatchdogFiresWhileMainThreadIsHung() throws {
        let deadline = now() + Self.second * 6 / 10
        try service.start(mode: .everything, deadlineNanos: deadline)
        let session = try XCTUnwrap(service.currentSessionForTesting)
        let tap = try XCTUnwrap(session.tap)
        let m = marker
        let obs = observer!
        // Everything below runs off-main while the main thread is blocked.
        let beforeCount = Mutex<Int?>(nil)
        let postedAfter = Mutex<UInt64?>(nil)
        let portCheck = Mutex<Bool?>(nil)
        // 1) Before the deadline: a key must still be BLOCKED (proves the callback runs on its own thread
        //    while main is hung — a timed-out/stalled tap would let it through).
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { Self.postKeyOffMain(marker: m) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { beforeCount.withLock { $0 = obs.count(.keyDown) } }
        // 2) After the deadline: keys/moves must pass, and arrive before D + 2 s.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.9) {
            postedAfter.withLock { $0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
            Self.postKeyOffMain(marker: m); Self.postMoveOffMain(marker: m)
        }
        // 3) After the watchdog bound: port must be invalid.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.75) { portCheck.withLock { $0 = CFMachPortIsValid(tap) } }
        sleep(untilNanos: deadline + 2_300_000_000)       // hang the main thread past D + 2 s

        XCTAssertEqual(beforeCount.withLock { $0 }, 0, "key leaked before the deadline while main was hung")
        let afterPost = try XCTUnwrap(postedAfter.withLock { $0 })
        XCTAssertGreaterThan(afterPost, deadline, "probe was not posted after the deadline")
        let keyAt = try XCTUnwrap(observer.firstArrival(.keyDown), "key did not arrive after the deadline")
        let moveAt = try XCTUnwrap(observer.firstArrival(.mouseMoved), "move did not arrive after the deadline")
        XCTAssertLessThanOrEqual(keyAt, deadline + 2_000_000_000, "input not back by D + 2 s")
        XCTAssertLessThanOrEqual(moveAt, deadline + 2_000_000_000, "input not back by D + 2 s")
        XCTAssertEqual(portCheck.withLock { $0 }, false, "tap still valid after the watchdog bound while main was hung")
        // Bound: teardown recorded in [D + 1.9 s, D + 2 s].
        let torn = session.teardownNanos.load(ordering: .acquiring)
        XCTAssertGreaterThanOrEqual(torn, deadline + 1_900_000_000, "watchdog fired too early")
        XCTAssertLessThanOrEqual(torn, deadline + 2_000_000_000, "watchdog fired after D + 2 s with main hung")
    }

    // MARK: - Re-enable before the deadline, end session after it

    func testTapDisabledIsReenabledBeforeDeadline() throws {
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        let session = try XCTUnwrap(service.currentSessionForTesting)
        let tap = try XCTUnwrap(session.tap)
        CGEvent.tapEnable(tap: tap, enable: false)
        // No intermediate "is disabled" assertion: real input may legitimately re-enable it via the callback.
        let d = EventTapService.handle(session: session, rawType: CGEventType.tapDisabledByTimeout.rawValue,
                                       subtype: nil, nowNanos: now())
        XCTAssertEqual(d, .reenableTap)
        XCTAssertTrue(CGEvent.tapIsEnabled(tap: tap), "tap must be re-enabled")
        postAllProbes(); settle()
        XCTAssertEqual(observer.count(.keyDown), 0, "re-enabled tap must block again")
    }

    func testTapDisabledAfterDeadlineEndsSession() throws {
        let lost = expectation(description: "onTapLost")
        service.onTapLost = { lost.fulfill() }
        let deadline = now() + Self.second / 10
        try service.start(mode: .everything, deadlineNanos: deadline)
        let session = try XCTUnwrap(service.currentSessionForTesting)
        let tap = try XCTUnwrap(session.tap)
        sleep(untilNanos: deadline + 100_000_000)
        let d = EventTapService.handle(session: session, rawType: CGEventType.tapDisabledByUserInput.rawValue,
                                       subtype: nil, nowNanos: now())
        XCTAssertEqual(d, .endSession)
        wait(for: [lost], timeout: 1)
        XCTAssertFalse(service.isRunning)
        XCTAssertFalse(CFMachPortIsValid(tap))
    }

    func testUnreadableSystemSubtypePassesInBothModes() throws {
        for mode in [LockMode.everything, .keyboardOnly] {
            try service.start(mode: mode, deadlineNanos: now() + 20 * Self.second)
            let session = try XCTUnwrap(service.currentSessionForTesting)
            XCTAssertEqual(EventTapService.handle(session: session, rawType: 14, subtype: nil, nowNanos: now()), .pass, "\(mode)")
            // Negative: a readable media-key subtype is still blocked.
            XCTAssertEqual(EventTapService.handle(session: session, rawType: 14, subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),
                                                  nowNanos: now()), .block, "\(mode)")
            service.stop()
        }
    }

    /// Does macOS deliver a tap-disabled notification through the REAL C callback when the tap is disabled?
    func testRealCallbackReceivesDisableAndReenables() throws {
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        let session = try XCTUnwrap(service.currentSessionForTesting)
        let tap = try XCTUnwrap(session.tap)
        CGEvent.tapEnable(tap: tap, enable: false)
        postKey()                                           // give the tap a reason to run
        settle()
        XCTAssertGreaterThan(session.disabledEventsSeen.load(ordering: .relaxed), 0,
                             "no tap-disabled notification reached the real callback")
        XCTAssertTrue(CGEvent.tapIsEnabled(tap: tap), "real callback did not re-enable the tap")
    }

    // MARK: - Caps Lock / NSEvent off-main crash guards

    /// Pins the undocumented CGEvent field: built on the MAIN thread via NSEvent (safe there), read via the field.
    func testSubtypeFieldMatchesNSEventSubtype() {
        for sub: Int16 in [1, 7, 8, 10, 11, 12, 13, 42, 210] {
            let ns = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, subtype: sub, data1: 0x1234, data2: 0)!
            let cg = ns.cgEvent!
            XCTAssertEqual(EventTapService.systemSubtype(of: cg), sub, "CGEvent field 99 no longer carries the subtype")
            XCTAssertEqual(NSEvent(cgEvent: cg)?.subtype.rawValue, sub)
        }
    }

    /// Rule 6 is reachable from a real event: a type-14 event with subtype 0 (field reads 0) → nil → passes.
    func testZeroSubtypeReadsAsUnreadableAndPasses() throws {
        let ns = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                    windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!
        XCTAssertNil(EventTapService.systemSubtype(of: ns.cgEvent!))
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        postSystemDefined(subtype: 0, data1: 0)
        postSystemDefined(subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data1: (0x7F << 16) | (0x0A << 8))
        settle()
        XCTAssertEqual(observer.systemCount(subtype: 0), 1, "unreadable (0) subtype must pass in mode A (rule 6)")
        XCTAssertEqual(observer.systemCount(subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS)), 0, "negative: media key still blocked")
    }

    /// Caps Lock press/release through a live mode A tap must not crash the process (it did, via NSEvent off-main).
    func testCapsLockDuringLockDoesNotCrash() throws {
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        let capsLock: CGKeyCode = 0x39
        for down in [true, false] {
            let e = mark(CGEvent(keyboardEventSource: nil, virtualKey: capsLock, keyDown: down))
            e.type = .flagsChanged
            e.flags = down ? .maskAlphaShift : []
            e.post(tap: .cghidEventTap)
        }
        // A system-defined event (the type that used to go through NSEvent) right after Caps Lock.
        postSystemDefined(subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data1: (0x7F << 16) | (0x0A << 8))
        settle()
        XCTAssertTrue(service.isRunning, "service must survive Caps Lock")
        XCTAssertEqual(observer.count(.flagsChanged), 0, "Caps Lock leaked through mode A")
    }

    /// SIGTERM to a locked process whose main thread is hung → handler runs off-main, tap removed,
    /// process exits with status 0, input returns.
    func testSigtermWithHungMainExitsCleanlyAndRestoresInput() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
        child.environment = ["KEYNAP_DEBUG_SELFLOCK_SECONDS": "20", "KEYNAP_DEBUG_SIGTERM": "1", "KEYNAP_DEBUG_HANG_MAIN": "1"]
        let out = Pipe()
        child.standardOutput = out
        let output = Mutex("")
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = String(decoding: h.availableData, as: UTF8.self)
            output.withLock { $0 += chunk }
        }
        try child.run()
        defer {
            out.fileHandleForReading.readabilityHandler = nil
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
        let readUntil = now() + 10 * Self.second
        while !output.withLock({ $0.contains("LOCKED") || $0.contains("TAP_FAILED") }) && now() < readUntil {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(output.withLock { $0.contains("LOCKED") })
        postKey(); settle()
        XCTAssertEqual(observer.count(.keyDown), 0, "child's tap must block before SIGTERM")

        kill(child.processIdentifier, SIGTERM)
        let exitBy = now() + 2 * Self.second
        while child.isRunning && now() < exitBy { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertFalse(child.isRunning, "child did not exit on SIGTERM with a hung main thread")
        XCTAssertEqual(child.terminationReason, .exit, "child crashed instead of exiting (isolation trap?)")
        XCTAssertEqual(child.terminationStatus, 0)
        postKey(); settle()
        XCTAssertEqual(observer.count(.keyDown), 1, "input must return after SIGTERM")
    }

    /// "Lock Everything" through the PRODUCTION path: the real AppDelegate starts "Lock Everything" via the coordinator,
    /// then `kill -TERM` → `installSigtermHandler` → tap removed → exit status 0 → input returns.
    func testSigtermThroughProductionAppPath() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
        child.environment = ["KEYNAP_DEBUG_APP_SELFLOCK": "1"]
        let out = Pipe()
        child.standardOutput = out
        let output = Mutex("")
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = String(decoding: h.availableData, as: UTF8.self)
            output.withLock { $0 += chunk }
        }
        try child.run()
        defer {
            out.fileHandleForReading.readabilityHandler = nil
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
        let readUntil = now() + 15 * Self.second
        while !output.withLock({ $0.contains("APP_LOCK") }) && now() < readUntil { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(output.withLock { $0.contains("APP_LOCKED") }, "app did not lock via the coordinator: \(output.withLock { $0 })")
        postKey(); settle()
        XCTAssertEqual(observer.count(.keyDown), 0, "app's lock must block before SIGTERM")

        kill(child.processIdentifier, SIGTERM)
        let exitBy = now() + 2 * Self.second
        while child.isRunning && now() < exitBy { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertFalse(child.isRunning, "app did not exit on SIGTERM")
        XCTAssertEqual(child.terminationReason, .exit, "app crashed on SIGTERM")
        XCTAssertEqual(child.terminationStatus, 0)
        postKey(); settle()
        XCTAssertEqual(observer.count(.keyDown), 1, "input must return after SIGTERM")
    }

    // MARK: - Generation safety: a stale end request cannot stop a newer session

    func testStaleEndRequestDoesNotStopNewSession() throws {
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        let old = try XCTUnwrap(service.currentSessionForTesting)
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        let fresh = try XCTUnwrap(service.currentSessionForTesting)
        XCTAssertNotEqual(old.generation, fresh.generation)
        old.requestEnd()                                   // e.g. an old callback asking to end
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(service.isRunning, "stale end request stopped the new session")
        postAllProbes(); settle()
        XCTAssertEqual(observer.count(.keyDown), 0)
    }

    // MARK: - Deadline clamp: a huge/corrupted deadline can never disable the watchdog

    func testMissingPermissionMessageRendersInBothForms() {
        let e: Error = MissingPermission()
        XCTAssertTrue(e.localizedDescription.contains("require Accessibility permission for the test runner"))
        XCTAssertTrue(String(describing: e).contains("require Accessibility permission for the test runner"))
    }

    func testHugeDeadlineIsClampedToTheModeCap() throws {
        for (mode, cap) in [(LockMode.everything, UInt64(300)), (.keyboardOnly, 600)] {
            let start = now()
            try service.start(mode: mode, deadlineNanos: .max)
            let session = try XCTUnwrap(service.currentSessionForTesting)
            XCTAssertLessThanOrEqual(session.deadlineNanos, now() + cap * Self.second, "\(mode)")
            XCTAssertGreaterThanOrEqual(session.deadlineNanos, start + cap * Self.second, "\(mode)")
            service.stop()
        }
        XCTAssertEqual(EventTapService.clampedDeadline(.max, mode: .everything, now: 5), 5 + 300 * Self.second)
        XCTAssertEqual(EventTapService.clampedDeadline(.max, mode: .keyboardOnly, now: 5), 5 + 600 * Self.second)
        XCTAssertEqual(EventTapService.clampedDeadline(10, mode: .everything, now: 5), 10)   // negative: small deadlines untouched
    }

    // MARK: - Real parallel teardown: stop(), endSession and watchdog racing

    func testConcurrentTeardownNotifiesAtMostOnceAndReleasesSession() throws {
        for round in 0..<15 {
            let lostCount = Mutex(0)
            service.onTapLost = { lostCount.withLock { $0 += 1 } }
            // Deadline so the watchdog fires during the race window.
            let deadline = now() + Self.second / 20
            try service.start(mode: .everything, deadlineNanos: deadline)
            weak let weakSession = service.currentSessionForTesting
            let tap: CFMachPort
            do {    // strong references to the session live only inside this scope
            let session = try XCTUnwrap(weakSession)
            tap = try XCTUnwrap(session.tap)

            let group = DispatchGroup()
            let fireAt = DispatchTime(uptimeNanoseconds: deadline + EventTapService.watchdogOffsetNanos)   // same instant as the watchdog
            let svc = service!
            for i in 0..<8 {
                group.enter()
                DispatchQueue.global().asyncAfter(deadline: fireAt) {
                    if i % 2 == 0 { svc.stop() } else { session.requestEnd() }
                    group.leave()
                }
            }
            sleep(untilNanos: deadline + EventTapService.watchdogOffsetNanos)
            XCTAssertEqual(group.wait(timeout: .now() + 3), .success)
            }       // end of strong-reference scope
            spinMain(seconds: 0.4)                                  // let main-queue onTapLost blocks run

            XCTAssertFalse(service.isRunning, "round \(round)")
            XCTAssertFalse(CFMachPortIsValid(tap), "round \(round)")
            XCTAssertLessThanOrEqual(lostCount.withLock { $0 }, 1, "onTapLost fired more than once (round \(round))")

            // The callback's +1 reference must be released once the tap thread's run loop exits.
            let releasedBy = now() + Self.second
            while weakSession != nil && now() < releasedBy { Thread.sleep(forTimeInterval: 0.02) }
            XCTAssertNil(weakSession, "TapSession leaked after teardown (round \(round))")
        }
    }

    func testStaleTapLostDoesNotReachOwnerAfterRestart() throws {
        let lostCount = Mutex(0)
        service.onTapLost = { lostCount.withLock { $0 += 1 } }
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        let old = try XCTUnwrap(service.currentSessionForTesting)
        old.requestEnd()                                     // queued on the control queue
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)   // new session before delivery
        spinMain(seconds: 0.4)
        XCTAssertTrue(service.isRunning)
        XCTAssertEqual(lostCount.withLock { $0 }, 0, "stale tap-lost reached the owner while a new session runs")
    }

    // MARK: - isHealthy on a real port invalidated outside end()

    func testIsHealthyReflectsExternallyInvalidatedPort() throws {
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        XCTAssertTrue(service.isHealthy)                    // negative first
        let tap = try XCTUnwrap(service.currentSessionForTesting?.tap)
        CFMachPortInvalidate(tap)                           // what the system would do
        XCTAssertFalse(service.isHealthy)
    }

    // MARK: - stop() removes blocking immediately; deinit tears down too

    func testStopRestoresInput() throws {
        let lost = Mutex(0)
        service.onTapLost = { lost.withLock { $0 += 1 } }
        try service.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        service.stop()
        spinMain(seconds: 0.3)
        XCTAssertEqual(lost.withLock { $0 }, 0, "a plain stop() must not report tap-lost (would cut the Unlocked banner)")
        postAllProbes(); settle()
        assertCounts(keyDown: 1, keyUp: 1, flags: 1, moved: 1, click: 1, scroll: 1, media: 1, auxMouse: 1)
    }

    func testDeinitTearsDownTap() throws {
        var local: EventTapService? = EventTapService()
        try local!.start(mode: .everything, deadlineNanos: now() + 20 * Self.second)
        let tap = try XCTUnwrap(local!.currentSessionForTesting?.tap)
        local = nil
        XCTAssertFalse(CFMachPortIsValid(tap), "releasing the service must invalidate its tap")
        postAllProbes(); settle()
        XCTAssertEqual(observer.count(.keyDown), 1)
    }

    // MARK: - kill -9 of the process holding the tap → input returns within 1 s

    func testKillNineRestoresInputWithinOneSecond() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
        child.environment = ["KEYNAP_DEBUG_SELFLOCK_SECONDS": "20"]
        let out = Pipe()
        child.standardOutput = out
        let output = Mutex("")
        out.fileHandleForReading.readabilityHandler = { h in       // non-blocking: never hangs the test
            let chunk = String(decoding: h.availableData, as: UTF8.self)
            output.withLock { $0 += chunk }
        }
        try child.run()
        defer {
            out.fileHandleForReading.readabilityHandler = nil
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }

        var line = ""
        let readUntil = now() + 10 * Self.second
        while !line.contains("LOCKED") && !line.contains("TAP_FAILED") && now() < readUntil {
            Thread.sleep(forTimeInterval: 0.05)
            line = output.withLock { $0 }
        }
        XCTAssertTrue(line.contains("LOCKED"), "child did not lock: \(line)")

        postKey(); settle()
        XCTAssertEqual(observer.count(.keyDown), 0, "child's tap must block before kill -9")

        kill(child.processIdentifier, SIGKILL)
        let killedAt = now()
        var seenAt: UInt64?
        while now() < killedAt + Self.second {             // poll: post every 50 ms, stop at first arrival
            postKey()
            Thread.sleep(forTimeInterval: 0.05)
            if observer.count(.keyDown) > 0 { seenAt = now(); break }
        }
        XCTAssertNotNil(seenAt, "input did not return within 1 s of kill -9")
        let firstKey = try XCTUnwrap(observer.firstArrival(.keyDown))
        XCTAssertLessThanOrEqual(firstKey, killedAt + Self.second, "first key arrived later than 1 s after kill -9")
    }

    // MARK: - Probes

    private func mark(_ e: CGEvent?) -> CGEvent {
        let e = e!
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        return e
    }

    private var targetCenterCG: CGPoint {
        let f = target.frame
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: f.midX, y: primaryHeight - f.midY)   // AppKit → Quartz coordinates
    }

    private func postKey() {
        let f19: CGKeyCode = 0x50
        mark(CGEvent(keyboardEventSource: nil, virtualKey: f19, keyDown: true)).post(tap: .cghidEventTap)
        mark(CGEvent(keyboardEventSource: nil, virtualKey: f19, keyDown: false)).post(tap: .cghidEventTap)
    }

    private func postAllProbes() {
        postKey()
        let flags = mark(CGEvent(source: nil))
        flags.type = .flagsChanged
        flags.flags = []
        flags.post(tap: .cghidEventTap)

        let here = CGEvent(source: nil)?.location ?? .zero
        mark(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: here, mouseButton: .left))
            .post(tap: .cghidEventTap)

        let p = targetCenterCG
        mark(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left))
            .post(tap: .cghidEventTap)
        mark(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left))
            .post(tap: .cghidEventTap)

        let scroll = mark(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        scroll.location = p
        scroll.post(tap: .cghidEventTap)

        // System-defined: media key (subtype 8) with an unused key code; aux mouse buttons (subtype 7) with no changes.
        postSystemDefined(subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data1: (0x7F << 16) | (0x0A << 8))
        postSystemDefined(subtype: Int16(NX_SUBTYPE_AUX_MOUSE_BUTTONS), data1: 0)
    }

    private func postSystemDefined(subtype: Int16, data1: Int) {
        let ns = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                    windowNumber: 0, context: nil, subtype: subtype, data1: data1, data2: Int(subtype))
        mark(ns?.cgEvent).post(tap: .cghidEventTap)
    }

    private func assertCounts(keyDown: Int, keyUp: Int, flags: Int, moved: Int, click: Int, scroll: Int,
                              media: Int, auxMouse: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(observer.count(.keyDown), keyDown, "keyDown", file: file, line: line)
        XCTAssertEqual(observer.count(.keyUp), keyUp, "keyUp", file: file, line: line)
        XCTAssertEqual(observer.count(.flagsChanged), flags, "flagsChanged", file: file, line: line)
        XCTAssertEqual(observer.count(.mouseMoved), moved, "mouseMoved", file: file, line: line)
        XCTAssertEqual(observer.count(.leftMouseDown), click, "leftMouseDown", file: file, line: line)
        XCTAssertEqual(observer.count(.scrollWheel), scroll, "scrollWheel", file: file, line: line)
        XCTAssertEqual(observer.systemCount(subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS)), media, "media key (14/8)", file: file, line: line)
        XCTAssertEqual(observer.systemCount(subtype: Int16(NX_SUBTYPE_AUX_MOUSE_BUTTONS)), auxMouse, "aux mouse (14/7)", file: file, line: line)
    }

    private func settle() { Thread.sleep(forTimeInterval: 0.4) }

    /// Runs the main run loop so main-queue blocks (e.g. onTapLost) execute.
    private func spinMain(seconds: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    nonisolated private static func postKeyOffMain(marker: Int64) {
        let f19: CGKeyCode = 0x50
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: f19, keyDown: down)!
            e.setIntegerValueField(.eventSourceUserData, value: marker)
            e.post(tap: .cghidEventTap)
        }
    }

    nonisolated private static func postMoveOffMain(marker: Int64) {
        let here = CGEvent(source: nil)?.location ?? .zero
        let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: here, mouseButton: .left)!
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }

    private func sleep(untilNanos t: UInt64) {
        let n = now()
        if t > n { Thread.sleep(forTimeInterval: Double(t - n) / 1e9) }
    }
}

/// Thrown from setUp when the test host lacks Accessibility. Both renderings XCTest may use
/// (`description` and `localizedDescription`) carry the exact required message.
struct MissingPermission: LocalizedError, CustomStringConvertible {
    static let message = "KeyNapIntegrationTests require Accessibility permission for the test runner (KeyNap.app)"
    var description: String { Self.message }
    var errorDescription: String? { Self.message }
}

struct SecureInputActive: LocalizedError {
    static let message = "Secure Input is on (a password field or System Settings auth sheet holds it) — keystrokes are hidden from taps. Close it and re-run."
    var errorDescription: String? { Self.message }
}

/// Listen-only tap at the session level (after our HID-level tap) that counts marked events.
/// System-defined events are counted per subtype, read via the pinned CGEvent subtype field.
/// Lifetime mirrors production: the callback holds a +1 reference released only after the run loop exits.
final class MarkerObserver: @unchecked Sendable {
    private let counts = Mutex<[UInt32: Int]>([:])
    private let firstArrival = Mutex<[UInt32: UInt64]>([:])
    private let systemCounts = Mutex<[Int16: Int]>([:])
    private let marker: Int64
    private let tapBox = Mutex<CFMachPort?>(nil)
    private let runLoopBox = Mutex<CFRunLoop?>(nil)

    init(marker: Int64) throws {
        self.marker = marker
        let retainedSelf = Unmanaged.passRetained(self)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask.max,
            callback: { _, type, event, info in
                let me = Unmanaged<MarkerObserver>.fromOpaque(info!).takeUnretainedValue()
                guard event.getIntegerValueField(.eventSourceUserData) == me.marker else { return Unmanaged.passUnretained(event) }
                if type.rawValue == 14 {
                    // No NSEvent off-main (it crashes on Caps Lock); the field is pinned by testSubtypeFieldMatchesNSEventSubtype.
                    let sub = EventTapService.systemSubtype(of: event) ?? 0
                    me.systemCounts.withLock { $0[sub, default: 0] += 1 }
                } else {
                    me.counts.withLock { $0[type.rawValue, default: 0] += 1 }
                    let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                    me.firstArrival.withLock { if $0[type.rawValue] == nil { $0[type.rawValue] = t } }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: retainedSelf.toOpaque()
        ) else {
            retainedSelf.release()
            throw NSError(domain: "MarkerObserver", code: 1, userInfo: [NSLocalizedDescriptionKey: "observer tapCreate failed"])
        }
        tapBox.withLock { $0 = tap }
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self, retainedSelf] in
            let rl = CFRunLoopGetCurrent()!
            self?.runLoopBox.withLock { $0 = rl }
            CFRunLoopAddSource(rl, src, .commonModes)
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(rl, src, .commonModes)
            retainedSelf.release()            // callback can no longer run: drop its +1
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func count(_ type: CGEventType) -> Int { counts.withLock { $0[type.rawValue, default: 0] } }
    /// Monotonic time the first marked event of `type` reached the observer, if any.
    func firstArrival(_ type: CGEventType) -> UInt64? { firstArrival.withLock { $0[type.rawValue] } }
    func systemCount(subtype: Int16) -> Int { systemCounts.withLock { $0[subtype, default: 0] } }

    func stop() {
        if let tap = tapBox.withLock({ $0 }) { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let rl = runLoopBox.withLock({ $0 }) { CFRunLoopStop(rl) }
    }
}
