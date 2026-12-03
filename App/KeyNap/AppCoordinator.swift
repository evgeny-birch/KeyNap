import AppKit
import KeyNapCore

/// Abstractions so the coordinator can be unit-tested with fakes.
@MainActor protocol TapControlling: AnyObject {
    func start(mode: LockMode, deadlineNanos: UInt64) throws
    func stop()
    var isHealthy: Bool { get }
    var onTapLost: @MainActor () -> Void { get set }
}

@MainActor protocol OverlayPresenting: AnyObject {
    var model: OverlayViewModel { get }
    func show()
    func hide()
}

@MainActor protocol PermissionChecking: AnyObject {
    var isTrusted: Bool { get }
    @discardableResult func requestSystemPrompt() -> Bool
}

extension EventTapService: TapControlling {}
extension OverlayController: OverlayPresenting {}
extension PermissionService: PermissionChecking {}

/// Connects menu → SessionMachine → event tap + overlays.
@MainActor
final class AppCoordinator {
    private(set) var machine = SessionMachine()
    private let tap: TapControlling
    private let overlay: OverlayPresenting
    private let permission: PermissionChecking
    private let clock: MonotonicClock
    private let secureInput: () -> Bool
    private var ticker: Timer?

    /// Called when a start is refused because permission is missing (shows onboarding).
    var onPermissionMissing: () -> Void = {}
    /// Called when the tap could not be installed although a lock was requested (shows onboarding).
    var onLockFailed: () -> Void = {}

    init(tap: TapControlling, overlay: OverlayPresenting, permission: PermissionChecking,
         clock: MonotonicClock = SystemMonotonicClock(), secureInput: @escaping () -> Bool = { SecureInputMonitor.isActive }) {
        self.tap = tap
        self.overlay = overlay
        self.permission = permission
        self.clock = clock
        self.secureInput = secureInput
        tap.onTapLost = { [weak self] in self?.send(.tapLost) }
    }

    var isSessionActive: Bool { machine.state != .idle }

    /// Single entry point for every input.
    func send(_ input: SessionInput) {
        switch input {
        case .startKeyboardOnly, .startEverything:
            guard permission.isTrusted else {
                permission.requestSystemPrompt()
                onPermissionMissing()
                return
            }
        default: break
        }
        let now = clock.nowNanos()
        apply(machine.handle(input, now: now), now: now)
    }

    /// Driven by the UI timer (and directly by tests).
    func tick() {
        let now = clock.nowNanos()
        if case .locked = machine.state, !tap.isHealthy {      // tap invalidated by the system (e.g. permission revoked)
            apply(machine.handle(.tapLost, now: now), now: now)
            return
        }
        overlay.model.secureInputActive = secureInput()
        if overlay.model.update(now: now) {
            apply(machine.handle(.holdCompleted, now: now), now: now)
        }
        apply(machine.handle(.tick, now: now), now: now)
    }

    // Overlay callbacks
    func holdBegan() { overlay.model.holdBegan(now: clock.nowNanos()) }
    func holdEnded() { overlay.model.holdEnded(now: clock.nowNanos()) }

    private func apply(_ effects: [SessionEffect], now: UInt64) {
        for effect in effects {
            switch effect {
            case .installTap(let mode, let deadline):
                do {
                    try tap.start(mode: mode, deadlineNanos: deadline)
                } catch {
                    // Could not lock: end the session instead of pretending (fail-open), and tell the user —
                    // the usual cause is a missing/revoked Accessibility permission.
                    NSLog("KeyNap: could not install the event tap (%@); session cancelled", String(describing: error))
                    apply(machine.handle(.tapLost, now: now), now: now)
                    onLockFailed()
                    return
                }
            case .removeTap:
                tap.stop()
            case .showOverlay(let state):
                overlay.model.secureInputActive = secureInput()
                overlay.model.apply(state, now: now)
                overlay.show()
            case .hideOverlay:
                overlay.model.apply(.idle, now: now)
                overlay.hide()
            }
        }
        updateTicker()
    }

    /// Run-loop modes the UI ticker runs in. `.common` includes `.eventTracking`, which the main run loop
    /// switches to while a mouse/trackpad button is held — exactly when the hold-to-unlock ring must advance.
    static let tickerModes: [RunLoop.Mode] = [.common]

    /// Exposed for tests: the live ticker, if any.
    var tickerForTesting: Timer? { ticker }

    private func updateTicker() {
        if isSessionActive, ticker == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            for mode in Self.tickerModes { RunLoop.main.add(timer, forMode: mode) }
            ticker = timer
        } else if !isSessionActive {
            ticker?.invalidate()
            ticker = nil
        }
    }
}
