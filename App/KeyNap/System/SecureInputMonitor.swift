import Carbon

/// Reports whether macOS Secure Input is on (password fields, Terminal "Secure Keyboard Entry").
/// While it is on, some keystrokes may bypass the event tap.
enum SecureInputMonitor {
    static var isActive: Bool { IsSecureEventInputEnabled() }
}
