import ServiceManagement

/// "Launch at Login" via the system login-items mechanism.
@MainActor
enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns the resulting state. Failures leave the state unchanged.
    @discardableResult
    static func toggle() -> Bool {
        do {
            if isEnabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            NSLog("KeyNap: launch-at-login change failed: %@", error.localizedDescription)
        }
        return isEnabled
    }
}
