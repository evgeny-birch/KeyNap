import Darwin
import CoreGraphics
import IOKit.hidsystem
import Testing
@testable import KeyNapCore

private let allModes: [LockMode] = [.keyboardOnly, .everything]
private let deadline: UInt64 = 10_000_000_000

/// Expected decision from the oracle class (TestSupport.swift).
private func expected(mode: LockMode, cls: EventClass, beforeDeadline: Bool) -> PolicyDecision {
    if cls == .tapDisabled { return beforeDeadline ? .reenableTap : .endSession }
    guard beforeDeadline, cls != .systemPower else { return .pass }
    switch mode {
    case .everything: return .block
    case .keyboardOnly: return (cls == .keyboard || cls == .systemKey) ? .block : .pass
    }
}

@Suite("EventPolicy over every (type, subtype) × mode × deadline boundary")
struct RawTypeMatrixTests {
    @Test(arguments: allModes, [deadline - 1, deadline, deadline + 1, deadline + 60_000_000_000])
    func exactDecision(mode: LockMode, now: UInt64) {
        for (raw, sub) in allEventInputs {
            let d = EventPolicy.decide(mode: mode, eventClass: EventClassifier.classify(rawType: raw, systemSubtype: sub),
                                       nowNanos: now, deadlineNanos: deadline, isActive: true)
            #expect(d == expected(mode: mode, cls: oracleClass(raw: raw, subtype: sub), beforeDeadline: now < deadline),
                    "raw \(raw) sub \(String(describing: sub)), mode \(mode), now-deadline \(Int64(bitPattern: now &- deadline))")
        }
    }

    @Test("Inactive session: never block, tap-disabled ends session", arguments: allModes)
    func inactive(mode: LockMode) {
        for (raw, sub) in allEventInputs {
            let d = EventPolicy.decide(mode: mode, eventClass: EventClassifier.classify(rawType: raw, systemSubtype: sub),
                                       nowNanos: 0, deadlineNanos: deadline, isActive: false)
            #expect(d == (oracleTapDisabled.contains(raw) ? .endSession : .pass), "raw \(raw)")
        }
    }

    @Test("Emergency exit: power/sleep/restart system events pass in both modes before the deadline", arguments: allModes)
    func powerAlwaysPasses(mode: LockMode) {
        for sub in oraclePowerSubtypes {
            let cls = EventClassifier.classify(rawType: oracleSystemDefined, systemSubtype: sub)
            #expect(EventPolicy.decide(mode: mode, eventClass: cls, nowNanos: 0, deadlineNanos: deadline, isActive: true) == .pass)
        }
    }

    @Test("Mode K: aux mouse-button system events pass (trackpad clicks must work); media keys block")
    func modeKSystemSubtypes() {
        let mouse = EventClassifier.classify(rawType: oracleSystemDefined, systemSubtype: Int16(NX_SUBTYPE_AUX_MOUSE_BUTTONS))
        let media = EventClassifier.classify(rawType: oracleSystemDefined, systemSubtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS))
        #expect(EventPolicy.decide(mode: .keyboardOnly, eventClass: mouse, nowNanos: 0, deadlineNanos: deadline, isActive: true) == .pass)
        #expect(EventPolicy.decide(mode: .keyboardOnly, eventClass: media, nowNanos: 0, deadlineNanos: deadline, isActive: true) == .block)
        #expect(EventPolicy.decide(mode: .everything, eventClass: mouse, nowNanos: 0, deadlineNanos: deadline, isActive: true) == .block)
    }
}

@Suite("EventClassifier vs SDK oracle")
struct ClassifierTests {
    @Test("Every (type, subtype) maps to the class derived from SDK constants")
    func fullMapping() {
        for (raw, sub) in allEventInputs {
            #expect(EventClassifier.classify(rawType: raw, systemSubtype: sub) == oracleClass(raw: raw, subtype: sub),
                    "raw \(raw) sub \(String(describing: sub))")
        }
    }

    @Test("Implementation subtype constants equal the IOKit NX_SUBTYPE_* values")
    func subtypeConstants() {
        typealias S = EventClassifier.SystemSubtype
        #expect(S.powerKey == Int16(NX_SUBTYPE_POWER_KEY))
        #expect(S.auxMouseButtons == Int16(NX_SUBTYPE_AUX_MOUSE_BUTTONS))
        #expect(S.auxControlButtons == Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS))
        #expect(S.ejectKey == Int16(NX_SUBTYPE_EJECT_KEY))
        #expect(S.sleepEvent == Int16(NX_SUBTYPE_SLEEP_EVENT))
        #expect(S.restartEvent == Int16(NX_SUBTYPE_RESTART_EVENT))
        #expect(S.shutdownEvent == Int16(NX_SUBTYPE_SHUTDOWN_EVENT))
    }

    @Test("The callback's CGEventType raw values classify correctly via the single entry point")
    func cgEventTypeRawValues() {
        #expect(EventClassifier.classify(rawType: CGEventType.keyDown.rawValue, systemSubtype: nil) == .keyboard)
        #expect(EventClassifier.classify(rawType: CGEventType.mouseMoved.rawValue, systemSubtype: nil) == .pointer)
        #expect(EventClassifier.classify(rawType: CGEventType.tapDisabledByTimeout.rawValue, systemSubtype: nil) == .tapDisabled)
        #expect(EventClassifier.classify(rawType: CGEventType.null.rawValue, systemSubtype: nil) == .other)
        // Rule 6: type 14 with an unreadable subtype is never blocked (it might be power / Touch ID)…
        #expect(EventClassifier.classify(rawType: 14, systemSubtype: nil) == .systemPower)
        for mode in [LockMode.everything, .keyboardOnly] {
            #expect(EventPolicy.decide(mode: mode, eventClass: EventClassifier.classify(rawType: 14, systemSubtype: nil),
                                       nowNanos: 1, deadlineNanos: 1_000, isActive: true) == .pass)
        }
        // …negative: a known-but-unlisted subtype stays `.other` and is blocked in mode A.
        #expect(EventClassifier.classify(rawType: 14, systemSubtype: 16) == .other)
        #expect(EventPolicy.decide(mode: .everything, eventClass: .other, nowNanos: 1, deadlineNanos: 1_000, isActive: true) == .block)
        #expect(EventClassifier.classify(rawType: 14, systemSubtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS)) == .systemKey)
    }
}

@Suite("EventPolicy — literal table (constants, not a re-implementation)")
struct LiteralPolicyTableTests {
    /// Written by hand, before the deadline, session active.
    static let table: [(LockMode, EventClass, PolicyDecision)] = [
        (.keyboardOnly, .keyboard, .block),
        (.keyboardOnly, .systemKey, .block),
        (.keyboardOnly, .systemPower, .pass),
        (.keyboardOnly, .pointer, .pass),
        (.keyboardOnly, .other, .pass),
        (.keyboardOnly, .tapDisabled, .reenableTap),
        (.everything, .keyboard, .block),
        (.everything, .systemKey, .block),
        (.everything, .systemPower, .pass),
        (.everything, .pointer, .block),
        (.everything, .other, .block),
        (.everything, .tapDisabled, .reenableTap),
    ]

    @Test func beforeDeadline() {
        for (mode, cls, want) in Self.table {
            #expect(EventPolicy.decide(mode: mode, eventClass: cls, nowNanos: 0, deadlineNanos: 1, isActive: true) == want,
                    "\(mode) \(cls)")
        }
    }

    @Test func atDeadline() {
        for (mode, cls, _) in Self.table {
            let want: PolicyDecision = cls == .tapDisabled ? .endSession : .pass
            #expect(EventPolicy.decide(mode: mode, eventClass: cls, nowNanos: 1, deadlineNanos: 1, isActive: true) == want,
                    "\(mode) \(cls)")
        }
    }
}

@Suite("Deadline driven by the monotonic clock only")
struct ClockDrivenTests {
    @Test("Lock passes exactly when the monotonic clock reaches the deadline", arguments: allModes)
    func expiresOnMonotonicTime(mode: LockMode) {
        let clock = FakeClock()
        let d = Limits.deadline(mode: mode, presetSeconds: 30, startNanos: clock.nowNanos())
        let decide = { EventPolicy.decide(mode: mode, eventClass: .keyboard, nowNanos: clock.nowNanos(), deadlineNanos: d, isActive: true) }
        #expect(decide() == .block)
        clock.advance(seconds: mode == .everything ? 29.9 : 599.9)
        #expect(decide() == .block)
        clock.advance(seconds: 0.1)
        #expect(decide() == .pass)
    }

    @Test("SystemMonotonicClock reads CLOCK_UPTIME_RAW, not the wall clock")
    func systemClockIsUptimeNotRealtime() {
        // Wall-clock APIs are allowed in tests (lint covers Sources only). Uptime since boot is orders of
        // magnitude smaller than nanoseconds since 1970, so the two sources are unambiguous.
        let uptime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let ours = SystemMonotonicClock().nowNanos()
        let realtime = clock_gettime_nsec_np(CLOCK_REALTIME)
        #expect(ours >= uptime && ours - uptime < 1_000_000_000)
        #expect(realtime - ours > 1_000_000_000 * 60 * 60 * 24 * 365)
    }

    @Test func systemClockAdvances() async throws {
        let c = SystemMonotonicClock()
        let a = c.nowNanos()
        try await Task.sleep(for: .milliseconds(5))
        #expect(c.nowNanos() - a >= 4_000_000)
    }
}
