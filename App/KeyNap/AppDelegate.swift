import AppKit
import KeyNapCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let permission = PermissionService()
    private let tapService = EventTapService()
    private let overlay = OverlayController()
    private let settings = Settings()
    private var coordinator: AppCoordinator!
    private var menu: MenuBarController!
    private var onboarding: OnboardingWindowController!
    private var systemEvents: SystemEventsObserver?
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // When KeyNap.app is only the XCTest host for unit tests, do not create the status item, prompt for
        // permission or install signal handlers (no side effects from the "no permissions needed" layer).
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }

        coordinator = AppCoordinator(tap: tapService, overlay: overlay, permission: permission)
        onboarding = OnboardingWindowController(permission: permission)
        coordinator.onPermissionMissing = { [weak self] in self?.onboarding.show() }
        coordinator.onLockFailed = { [weak self] in
            guard let self else { return }
            if !self.permission.isTrusted {
                self.onboarding.show()
            } else {
                let alert = NSAlert()
                alert.messageText = L10n.lockFailedTitle
                alert.informativeText = L10n.lockFailedBody
                alert.alertStyle = .warning
                NSApp.activate()
                alert.runModal()
            }
        }

        overlay.onHoldBegan = { [weak self] in self?.coordinator.holdBegan() }
        overlay.onHoldEnded = { [weak self] in self?.coordinator.holdEnded() }
        overlay.onAccessibilityUnlock = { [weak self] in self?.coordinator.send(.holdCompleted) }
        overlay.onCancelArming = { [weak self] in self?.coordinator.send(.cancel) }

        menu = MenuBarController { [weak self] in
            guard let self else { return MenuModel(permissionGranted: false, sessionActive: false, secureInput: false, lastPreset: 60, launchAtLogin: false) }
            return MenuModel(permissionGranted: self.permission.isTrusted,
                             sessionActive: self.coordinator.isSessionActive,
                             secureInput: SecureInputMonitor.isActive,
                             lastPreset: self.settings.lastPresetSeconds,
                             launchAtLogin: LaunchAtLogin.isEnabled)
        }
        menu.onAction = { [weak self] action in self?.handle(action) }

        systemEvents = SystemEventsObserver(
            workspace: NSWorkspace.shared.notificationCenter,
            distributed: DistributedNotificationCenter.default()
        ) { [weak self] input in self?.coordinator.send(input) }

        installSigtermHandler()

        // Ask macOS for the permission on first launch.
        if !permission.isTrusted { permission.requestSystemPrompt() }

        #if DEBUG
        // Test hook: drive a real "Lock Everything" through the production wiring, then report.
        if ProcessInfo.processInfo.environment["KEYNAP_DEBUG_APP_SELFLOCK"] == "1" {
            coordinator.send(.startEverything(presetSeconds: 30))
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
                MainActor.assumeIsolated {
                    print(self?.coordinator.isSessionActive == true ? "APP_LOCKED" : "APP_LOCK_FAILED")
                    fflush(stdout)
                }
            }
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.send(.quit)        // tap removed before exit
        tapService.stop()
    }

    private func handle(_ action: MenuModel.Action) {
        switch action {
        case .openPermission: onboarding.show()
        case .lockKeyboard: coordinator.send(.startKeyboardOnly)
        case .lockEverything(let seconds):
            settings.lastPresetSeconds = seconds
            coordinator.send(.startEverything(presetSeconds: seconds))
        case .toggleLaunchAtLogin: LaunchAtLogin.toggle()
        case .about: AboutPanel.show()
        case .quit: NSApp.terminate(nil)
        }
    }

    /// SIGTERM → remove the tap, then exit.
    private func installSigtermHandler() {
        sigterm = Self.makeSigtermSource(stopping: tapService)
    }

    /// Built `nonisolated` on purpose: a closure created inside this @MainActor class is inferred @MainActor and
    /// traps with an isolation check when the signal fires on a background queue. Handled off-main so
    /// it works even if the main thread is hung; `EventTapService.stop()` is thread-safe.
    nonisolated static func makeSigtermSource(stopping tap: EventTapService,
                                              exit: @escaping @Sendable () -> Void = { Darwin.exit(0) }) -> DispatchSourceSignal {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .userInteractive))
        source.setEventHandler {
            tap.stop()
            exit()
        }
        source.resume()
        return source
    }
}
