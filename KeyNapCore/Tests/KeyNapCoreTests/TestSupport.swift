import AppKit
import IOKit.hidsystem
import Synchronization
@testable import KeyNapCore

/// Manually advanced monotonic clock shared by core tests.
final class FakeClock: MonotonicClock {
    private let value: Mutex<UInt64>
    init(_ start: UInt64 = 1_000_000_000) { value = Mutex(start) }
    func nowNanos() -> UInt64 { value.withLock { $0 } }
    func advance(seconds: Double) { value.withLock { $0 += UInt64(seconds * 1_000_000_000) } }
}

// MARK: - Independent oracle built from SDK constants (AppKit NSEvent.EventType, IOKit NX_SUBTYPE_*),
// not from KeyNapCore's switch. Tests compare the implementation against this.

private func raw(_ t: NSEvent.EventType) -> UInt32 { UInt32(t.rawValue) }

let oracleKeyboard: Set<UInt32> = [raw(.keyDown), raw(.keyUp), raw(.flagsChanged)]
let oracleSystemDefined: UInt32 = raw(.systemDefined)
/// Pointer events: move, clicks, drags, scroll, gestures, force touch/pressure, tablet.
let oraclePointer: Set<UInt32> = [
    raw(.leftMouseDown), raw(.leftMouseUp), raw(.rightMouseDown), raw(.rightMouseUp), raw(.mouseMoved),
    raw(.leftMouseDragged), raw(.rightMouseDragged), raw(.scrollWheel), raw(.tabletPoint), raw(.tabletProximity),
    raw(.otherMouseDown), raw(.otherMouseUp), raw(.otherMouseDragged), raw(.rotate), 19 /* beginGesture */,
    20 /* endGesture */, raw(.gesture), raw(.magnify), raw(.swipe), raw(.smartMagnify), raw(.quickLook),
    raw(.pressure), raw(.directTouch), raw(.changeMode), raw(.mouseCancelled),
]
let oracleTapDisabled: Set<UInt32> = [CGEventType.tapDisabledByTimeout.rawValue, CGEventType.tapDisabledByUserInput.rawValue]

let oraclePowerSubtypes: Set<Int16> = [Int16(NX_SUBTYPE_POWER_KEY), Int16(NX_SUBTYPE_SLEEP_EVENT),
                                        Int16(NX_SUBTYPE_RESTART_EVENT), Int16(NX_SUBTYPE_SHUTDOWN_EVENT)]
let oracleMouseSubtypes: Set<Int16> = [Int16(NX_SUBTYPE_AUX_MOUSE_BUTTONS)]
let oracleKeySubtypes: Set<Int16> = [Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), Int16(NX_SUBTYPE_EJECT_KEY)]

/// Every raw type the tap can deliver: 0…41 plus the two tap-disabled sentinels.
let allRawTypes: [UInt32] = Array(0...41) + Array(oracleTapDisabled)
/// Subtypes to probe for type 14: nil (unknown) and 0…255 — covers every NX_SUBTYPE_* in IOLLEvent.h
/// (max defined value is NX_SUBTYPE_HIDPARAMETER_MODIFIED = 210), plus negatives and Int16 extremes.
let allSubtypes: [Int16?] = [nil, -1, Int16.min, Int16.max] + (0...255).map { Int16($0) }

/// Expected class per the event policy, derived only from the oracle sets above.
func oracleClass(raw: UInt32, subtype: Int16?) -> EventClass {
    if oracleKeyboard.contains(raw) { return .keyboard }
    if raw == oracleSystemDefined {
        guard let subtype else { return .systemPower }   // unreadable ⇒ never blocked
        if oraclePowerSubtypes.contains(subtype) { return .systemPower }
        if oracleMouseSubtypes.contains(subtype) { return .pointer }
        if oracleKeySubtypes.contains(subtype) { return .systemKey }
        return .other
    }
    if oraclePointer.contains(raw) { return .pointer }
    if oracleTapDisabled.contains(raw) { return .tapDisabled }
    return .other
}

/// All (raw, subtype) pairs: subtypes only vary for type 14.
let allEventInputs: [(UInt32, Int16?)] = allRawTypes.flatMap { raw in
    raw == oracleSystemDefined ? allSubtypes.map { (raw, $0) } : [(raw, nil)]
}
