@preconcurrency import CoreFoundation
import AppKit
import CoreGraphics
import KeyNapCore
import Synchronization

/// Installs an active event tap whose callback consults only `EventClassifier` + `EventPolicy`.
///
/// Safety layers (fail-open):
/// 1. The callback passes everything once monotonic time reaches the deadline — no other thread needed.
/// 2. A watchdog on its own queue tears the tap down at deadline + 2 s, even if main is hung.
/// 3. Process death removes the tap (kernel-owned mach port). `deinit` also tears down.
///
/// Concurrency model:
/// - Each `start()` creates a new `TapSession` with a unique generation number. The session is immutable after
///   publication except its `active` atomic.
/// - The C callback holds a +1 reference to its session (`passRetained`); it is released on the tap thread only
///   after that thread's run loop has exited, so the callback can never touch freed memory.
/// - All mutable service state lives in one `Mutex`. Teardown is generation-scoped: a stale end request
///   (old watchdog, old callback) is a no-op and cannot stop a newer session.
final class EventTapService: @unchecked Sendable {
    enum StartError: Error { case tapCreateFailed }

    /// Where the tap sits. HID location validated by integration tests on macOS 26.
    let location: CGEventTapLocation = .cghidEventTap

    /// Called on the main queue when the active session's tap is torn down by the watchdog or the policy.
    /// Captured at `start()` time; changing it later affects only later sessions.
    var onTapLost: @MainActor () -> Void {
        get { state.withLock { $0.onTapLost } }
        set { state.withLock { $0.onTapLost = newValue } }
    }

    private struct Active {
        let session: TapSession
        let runLoop: CFRunLoop
        let watchdog: DispatchSourceTimer
        let endSignal: DispatchSourceUserDataAdd
        let onTapLost: @MainActor () -> Void
    }

    private struct State {
        var current: Active?
        var lastGeneration: UInt64 = 0
        var onTapLost: @MainActor () -> Void = {}
    }

    private let state = Mutex(State())
    private let controlQueue = DispatchQueue(label: "KeyNap.tap-control", qos: .userInteractive)

    deinit { stop() }

    // MARK: - Queries

    /// True while a session's tap is installed (not merely while the policy blocks).
    var isRunning: Bool { state.withLock { $0.current != nil } }

    /// True when no session is active, or the active session's mach port is still valid.
    /// False means the system invalidated the tap behind our back (e.g. permission revoked).
    var isHealthy: Bool {
        state.withLock { s in
            guard let tap = s.current?.session.tap else { return true }
            return CFMachPortIsValid(tap)
        }
    }

    /// Test hook: the active session, if any.
    var currentSessionForTesting: TapSession? { state.withLock { $0.current?.session } }

    // MARK: - Start / stop

    /// Main thread only (enforced). Any existing session is ended first.
    /// `deadlineNanos` is clamped to the mode's hard cap (mode A: now + 300 s; mode K: now + 600 s) —
    /// the service is the last line of defence and never trusts an unbounded deadline.
    func start(mode: LockMode, deadlineNanos requestedDeadline: UInt64) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        stop()
        let deadlineNanos = Self.clampedDeadline(requestedDeadline, mode: mode, now: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))

        let generation = state.withLock { s -> UInt64 in s.lastGeneration += 1; return s.lastGeneration }
        let queue = controlQueue
        // End requests from the callback only bump this source's counter (`add(data:)` — no block allocation);
        // the handler runs on the control queue.
        let endSignal = DispatchSource.makeUserDataAddSource(queue: queue)
        endSignal.setEventHandler { [weak self] in self?.end(generation: generation, notify: true) }
        endSignal.activate()
        let session = TapSession(generation: generation, mode: mode, deadlineNanos: deadlineNanos) { _ in
            endSignal.add(data: 1)
        }
        session.active.store(true, ordering: .releasing)   // before the tap can deliver anything

        let mask: CGEventMask = mode == .everything
            ? CGEventMask.max
            : (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
              | (1 << CGEventType.flagsChanged.rawValue) | (1 << 14 /* NSEventTypeSystemDefined */)

        let retained = Unmanaged.passRetained(session)
        guard let tap = CGEvent.tapCreate(
            tap: location, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: tapCallback, userInfo: retained.toOpaque()
        ) else {
            session.active.store(false, ordering: .releasing)
            endSignal.cancel()
            retained.release()
            throw StartError.tapCreateFailed
        }
        // Taps are created enabled; keep it disabled until the session is published in `state.current`, so
        // an end request from the very first callback can never miss the session.
        CGEvent.tapEnable(tap: tap, enable: false)
        session.tap = tap                                     // written once, before the thread starts

        // Dedicated thread: the tap keeps working even if the main thread hangs.
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        let ready = DispatchSemaphore(value: 0)
        let runLoopBox = Mutex<CFRunLoop?>(nil)
        let thread = Thread {
            let rl = CFRunLoopGetCurrent()!
            runLoopBox.withLock { $0 = rl }
            CFRunLoopAddSource(rl, source, .commonModes)
            ready.signal()
            CFRunLoopRun()
            // Run loop has exited: the callback can no longer run on this thread. Release the session.
            CFRunLoopRemoveSource(rl, source, .commonModes)
            retained.release()
        }
        thread.name = "KeyNap.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        let runLoop = runLoopBox.withLock { $0! }

        // Watchdog ("input works no later than D + 2 s"). Scheduled 100 ms before the 2 s bound with
        // 20 ms leeway so teardown lands in [D + 1.9 s, D + 2 s]. DispatchTime(uptimeNanoseconds:) shares the
        // CLOCK_UPTIME_RAW base. No overflow: the deadline is clamped to at most now + 600 s above.
        let fireAt = deadlineNanos + Self.watchdogOffsetNanos
        let watchdog = DispatchSource.makeTimerSource(queue: controlQueue)
        watchdog.schedule(deadline: DispatchTime(uptimeNanoseconds: fireAt), leeway: .milliseconds(20))
        watchdog.setEventHandler { [weak self] in self?.end(generation: generation, notify: true) }

        let displaced = state.withLock { s -> UInt64? in
            let old = s.current?.session.generation
            s.current = Active(session: session, runLoop: runLoop, watchdog: watchdog, endSignal: endSignal, onTapLost: s.onTapLost)
            return old
        }
        // Defensive: start() is main-only and calls stop() first, so nothing should be displaced.
        assert(displaced == nil, "start() displaced a live session")
        CGEvent.tapEnable(tap: tap, enable: true)
        watchdog.resume()
    }

    /// Idempotent. Safe from any thread. Does not call `onTapLost`.
    func stop() {
        let generation = state.withLock { $0.current?.session.generation }
        if let generation { end(generation: generation, notify: false) }
    }

    /// Watchdog fire time relative to the deadline: the 2 s grace bound minus a 100 ms safety margin.
    static let watchdogOffsetNanos = UInt64(Limits.watchdogGraceSeconds) * 1_000_000_000 - 100_000_000

    /// Deadline the service will actually use: never later than now + the mode's hard cap
    /// (mode A 300 s; mode K 600 s).
    static func clampedDeadline(_ requested: UInt64, mode: LockMode, now: UInt64) -> UInt64 {
        let capSeconds = mode == .everything ? Limits.everythingCapSeconds : Limits.keyboardCapSeconds
        return min(requested, now + UInt64(capSeconds) * 1_000_000_000)
    }

    /// Generation of the installed session, if any (for tests and stale-callback filtering).
    var currentGeneration: UInt64? { state.withLock { $0.current?.session.generation } }

    /// Tears down the session with `generation` if it is still current; otherwise does nothing.
    private func end(generation: UInt64, notify: Bool) {
        let taken = state.withLock { s -> Active? in
            guard let a = s.current, a.session.generation == generation else { return nil }
            s.current = nil
            return a
        }
        guard let active = taken else { return }

        active.session.active.store(false, ordering: .releasing)
        active.watchdog.cancel()
        active.endSignal.cancel()
        if let tap = active.session.tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        // Recorded AFTER the port is invalid: this is the moment the tap is provably gone.
        active.session.teardownNanos.store(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), ordering: .releasing)
        CFRunLoopStop(active.runLoop)
        if notify {
            // Deliver only if no newer session was installed in the meantime — a stale "tap lost" must not
            // end a session that started after this one (generation guarantee extends to the owner).
            let callback = active.onTapLost
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard self?.currentGeneration == nil else { return }
                    callback()
                }
            }
        }
    }

    // MARK: - Callback logic (internal for tests)

    /// CGEvent integer field carrying the NX_SYSDEFINED subtype. UNDOCUMENTED: verified empirically on macOS 26
    /// (equals `NSEvent.subtype` for subtypes 1, 7, 8, 10, 13, 42) and pinned by the integration test
    /// `testSubtypeFieldMatchesNSEventSubtype`, which goes red if Apple ever changes it.
    static let systemSubtypeField = CGEventField(rawValue: 99)!

    /// Reads the system-defined subtype without NSEvent (safe on any thread, no allocation).
    /// Returns nil when the field reads 0 — absent or NX_SUBTYPE_DEFAULT — which the event policy treats as
    /// "cannot be read" ⇒ the event passes in both modes (it might be the power key / Touch ID).
    static func systemSubtype(of event: CGEvent) -> Int16? {
        let value = Int16(truncatingIfNeeded: event.getIntegerValueField(systemSubtypeField))
        return value == 0 ? nil : value
    }

    /// Everything the C callback does, minus pointer plumbing. `subtype` must be supplied for type 14.
    static func handle(session: TapSession, rawType: UInt32, subtype: Int16?, nowNanos: UInt64) -> PolicyDecision {
        if rawType == CGEventType.tapDisabledByTimeout.rawValue || rawType == CGEventType.tapDisabledByUserInput.rawValue {
            session.disabledEventsSeen.add(1, ordering: .relaxed)
        }
        let decision = EventPolicy.decide(
            mode: session.mode,
            eventClass: EventClassifier.classify(rawType: rawType, systemSubtype: subtype),
            nowNanos: nowNanos,
            deadlineNanos: session.deadlineNanos,
            isActive: session.active.load(ordering: .acquiring)
        )
        switch decision {
        case .reenableTap:
            if let tap = session.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .endSession:
            session.requestEnd()
        case .pass, .block:
            break
        }
        return decision
    }
}

/// One lock session. Immutable after `start()` publishes it, except `active`.
final class TapSession: @unchecked Sendable {
    let generation: UInt64
    let mode: LockMode
    let deadlineNanos: UInt64
    let active = Atomic<Bool>(false)
    /// Count of tap-disabled notifications that reached `handle` (diagnostics / tests).
    let disabledEventsSeen = Atomic<Int>(0)
    /// Monotonic time at which `end()` finished invalidating this session's tap (0 = not yet). Proves the bound.
    let teardownNanos = Atomic<UInt64>(0)
    /// Written once in `start()` before the tap is enabled and before the tap thread starts; never mutated after.
    nonisolated(unsafe) var tap: CFMachPort?
    private let onEnd: @Sendable (UInt64) -> Void

    init(generation: UInt64, mode: LockMode, deadlineNanos: UInt64, onEnd: @escaping @Sendable (UInt64) -> Void) {
        self.generation = generation
        self.mode = mode
        self.deadlineNanos = deadlineNanos
        self.onEnd = onEnd
    }

    func requestEnd() { onEnd(generation) }
}

/// The C tap callback: pointer plumbing only; all logic is in `EventTapService.handle`.
///
/// NEVER build an NSEvent from the CGEvent here: that conversion runs HIToolbox Caps-Lock/input-source logic that asserts
/// it is on the main queue — on this dedicated thread that crashed the app when Caps Lock was pressed.
private let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<TapSession>.fromOpaque(userInfo).takeUnretainedValue()
    let raw = type.rawValue
    // Subtype only for system-defined events: allocation-free, thread-safe field read.
    let subtype: Int16? = raw == 14 ? EventTapService.systemSubtype(of: event) : nil
    let decision = EventTapService.handle(session: session, rawType: raw, subtype: subtype,
                                          nowNanos: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    return decision == .block ? nil : Unmanaged.passUnretained(event)
}
