import AppKit
import KeyNapCore

/// Maps system notifications to session inputs. Centers are injected for tests.
@MainActor
final class SystemEventsObserver {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    /// - Parameters:
    ///   - workspace: `NSWorkspace.shared.notificationCenter` in production.
    ///   - distributed: `DistributedNotificationCenter.default()` in production.
    init(workspace: NotificationCenter, distributed: NotificationCenter, onInput: @escaping @MainActor (SessionInput) -> Void) {
        let map: [(NotificationCenter, Notification.Name, SessionInput)] = [
            (workspace, NSWorkspace.willSleepNotification, .systemWillSleep),
            (workspace, NSWorkspace.screensDidSleepNotification, .systemWillSleep),        // displays sleeping
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionResignedActive), // user switch
            (distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked),
        ]
        for (center, name, input) in map {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onInput(input) }
            }
            tokens.append((center, token))
        }
    }

    func invalidate() {
        tokens.forEach { $0.0.removeObserver($0.1) }
        tokens.removeAll()
    }
}
