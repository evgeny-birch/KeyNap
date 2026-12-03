/// Maps a raw event type (and, for system-defined events, its subtype) to an `EventClass`.
/// A plain `switch` keeps it allocation-free and O(1) inside the tap callback.
///
/// Sources: `NSEventType` raw values in AppKit `NSEvent.h`; system-defined subtypes in IOKit
/// `hidsystem/IOLLEvent.h`.
public enum EventClassifier {
    /// `NX_SYSDEFINED` subtypes (IOLLEvent.h).
    public enum SystemSubtype {
        public static let powerKey: Int16 = 1            // NX_SUBTYPE_POWER_KEY
        public static let auxMouseButtons: Int16 = 7     // NX_SUBTYPE_AUX_MOUSE_BUTTONS
        public static let auxControlButtons: Int16 = 8   // NX_SUBTYPE_AUX_CONTROL_BUTTONS (media, brightness, volume)
        public static let ejectKey: Int16 = 10           // NX_SUBTYPE_EJECT_KEY
        public static let sleepEvent: Int16 = 11         // NX_SUBTYPE_SLEEP_EVENT
        public static let restartEvent: Int16 = 12       // NX_SUBTYPE_RESTART_EVENT
        public static let shutdownEvent: Int16 = 13      // NX_SUBTYPE_SHUTDOWN_EVENT
    }

    /// The only entry point — no `CGEventType` overload and no default for `systemSubtype`, so every caller
    /// must state the subtype explicitly (pass `nil` only for non-system-defined events).
    /// - Parameter systemSubtype: the NX subtype for raw type 14; ignored for other types.
    ///   `nil` for a type-14 event means "subtype could not be read" → `.systemPower` (never blocked):
    ///   it might be the power key / Touch ID, the emergency exit.
    public static func classify(rawType: UInt32, systemSubtype: Int16?) -> EventClass {
        switch rawType {
        case 10, 11, 12:                     // keyDown, keyUp, flagsChanged
            return .keyboard
        case 14:                             // NSEventTypeSystemDefined
            return classifySystem(subtype: systemSubtype)
        case 1, 2, 3, 4, 5, 6, 7,            // left/right down/up, moved, left/right dragged
             22, 23, 24,                     // scrollWheel, tabletPoint, tabletProximity
             25, 26, 27,                     // otherMouse down/up/dragged
             18, 19, 20,                     // rotate, beginGesture, endGesture (19/20 deprecated, kept)
             29, 30, 31, 32, 33, 34,         // gesture, magnify, swipe, smartMagnify, quickLook, pressure
             37, 38, 40:                     // directTouch, changeMode (Apple Pencil double-tap), mouseCancelled (macOS 26)
            return .pointer
        case 0xFFFF_FFFE, 0xFFFF_FFFF:       // tapDisabledByTimeout, tapDisabledByUserInput
            return .tapDisabled
        default:
            return .other
        }
    }

    private static func classifySystem(subtype: Int16?) -> EventClass {
        switch subtype {
        case nil:
            return .systemPower                       // rule 6: unreadable ⇒ fail open
        case SystemSubtype.powerKey, SystemSubtype.sleepEvent, SystemSubtype.restartEvent, SystemSubtype.shutdownEvent:
            return .systemPower
        case SystemSubtype.auxMouseButtons:
            return .pointer
        case SystemSubtype.auxControlButtons, SystemSubtype.ejectKey:
            return .systemKey
        default:
            return .other
        }
    }
}
