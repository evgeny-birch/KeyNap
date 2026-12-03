import AppKit

/// Owns the status item and renders `MenuModel` into an `NSMenu` each time it opens.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    /// Supplies the current model just before the menu opens.
    var modelProvider: () -> MenuModel
    var onAction: (MenuModel.Action) -> Void = { _ in }

    init(modelProvider: @escaping () -> MenuModel) {
        self.modelProvider = modelProvider
        super.init()
        statusItem.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "KeyNap")
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        render(modelProvider())
    }

    private func render(_ model: MenuModel) {
        menu.removeAllItems()
        for item in model.items {
            switch item {
            case .separator:
                menu.addItem(.separator())
            case .header(let title):
                menu.addItem(NSMenuItem.sectionHeader(title: title))
            case .warning(let title):
                let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                mi.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(paletteColors: [.systemYellow]))
                mi.isEnabled = false
                menu.addItem(mi)
            case .action(let title, let symbol, let action, let enabled, let checked):
                let mi = ActionMenuItem(title: title, action: #selector(itemChosen(_:)), keyEquivalent: action == .quit ? "q" : "")
                mi.target = self
                mi.payload = action
                mi.isEnabled = enabled
                mi.state = checked ? .on : .off
                if let symbol {
                    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                    mi.image = action == .openPermission
                        ? image?.withSymbolConfiguration(.init(paletteColors: [.systemYellow])) : image
                }
                menu.addItem(mi)
            }
        }
    }

    @objc private func itemChosen(_ sender: ActionMenuItem) {
        guard let action = sender.payload else { return }
        onAction(action)
    }
}

private final class ActionMenuItem: NSMenuItem {
    var payload: MenuModel.Action?
}
