import KeyNapCore

/// Pure description of the status-bar menu. Rendered by `MenuBarController`.
struct MenuModel: Equatable {
    enum Action: Equatable {
        case openPermission
        case lockKeyboard
        case lockEverything(seconds: Int)
        case toggleLaunchAtLogin
        case about
        case quit
    }

    enum Item: Equatable {
        case action(title: String, symbol: String?, action: Action, enabled: Bool, checked: Bool)
        case header(String)
        case warning(String)
        case separator
    }

    let items: [Item]

    init(permissionGranted: Bool, sessionActive: Bool, secureInput: Bool, lastPreset: Int, launchAtLogin: Bool) {
        let canLock = permissionGranted && !sessionActive
        var items: [Item] = []
        if !permissionGranted {
            items.append(.action(title: L10n.text("menu.permissionNeeded"), symbol: "exclamationmark.triangle.fill",
                                 action: .openPermission, enabled: true, checked: false))
            items.append(.separator)
        }
        if secureInput {
            items.append(.warning(L10n.text("menu.secureInput")))
            items.append(.separator)
        }
        items.append(.action(title: L10n.text("menu.lockKeyboard"), symbol: "keyboard",
                             action: .lockKeyboard, enabled: canLock, checked: false))
        items.append(.separator)
        items.append(.header(L10n.text("menu.lockAllFor")))
        let titles = ["menu.preset.30s", "menu.preset.1m", "menu.preset.2m", "menu.preset.5m"]
        for (seconds, key) in zip(Limits.presetsSeconds, titles) {
            items.append(.action(title: L10n.text(String.LocalizationValue(key)), symbol: nil,
                                 action: .lockEverything(seconds: seconds), enabled: canLock,
                                 checked: seconds == Limits.validatedPreset(lastPreset)))
        }
        items.append(.separator)
        items.append(.action(title: L10n.text("menu.launchAtLogin"), symbol: nil, action: .toggleLaunchAtLogin,
                             enabled: true, checked: launchAtLogin))
        items.append(.action(title: L10n.text("menu.about"), symbol: nil, action: .about, enabled: true, checked: false))
        items.append(.action(title: L10n.text("menu.quit"), symbol: nil, action: .quit, enabled: true, checked: false))
        self.items = items
    }

    /// Convenience for tests: actions in display order.
    var actions: [Action] {
        items.compactMap { if case .action(_, _, let a, _, _) = $0 { a } else { nil } }
    }
}
