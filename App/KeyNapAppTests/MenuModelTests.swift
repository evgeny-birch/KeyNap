import Testing
@testable import KeyNap

@MainActor
@Suite("Menu model")
struct MenuModelTests {
    private func model(granted: Bool = true, active: Bool = false, secure: Bool = false,
                       preset: Int = 60, login: Bool = false) -> MenuModel {
        MenuModel(permissionGranted: granted, sessionActive: active, secureInput: secure,
                  lastPreset: preset, launchAtLogin: login)
    }

    private func enabled(_ m: MenuModel, _ a: MenuModel.Action) -> Bool? {
        for case .action(_, _, let act, let en, _) in m.items where act == a { return en }
        return nil
    }

    private func checked(_ m: MenuModel, _ a: MenuModel.Action) -> Bool? {
        for case .action(_, _, let act, _, let ch) in m.items where act == a { return ch }
        return nil
    }

    @Test("Granted + idle: menu order, all enabled, last preset checked")
    func normal() {
        let m = model(preset: 120)
        #expect(m.actions == [.lockKeyboard, .lockEverything(seconds: 30), .lockEverything(seconds: 60),
                              .lockEverything(seconds: 120), .lockEverything(seconds: 300),
                              .toggleLaunchAtLogin, .about, .quit])
        #expect(m.actions.allSatisfy { enabled(m, $0) == true })
        #expect(checked(m, .lockEverything(seconds: 120)) == true)
        #expect(checked(m, .lockEverything(seconds: 60)) == false)
        #expect(m.items.contains(.header("Lock Everything For")))
    }

    @Test("Not granted: permission item first, lock items disabled")
    func noPermission() {
        let m = model(granted: false)
        #expect(m.actions.first == .openPermission)
        #expect(enabled(m, .lockKeyboard) == false)
        #expect(enabled(m, .lockEverything(seconds: 30)) == false)
        #expect(enabled(m, .quit) == true)
    }

    @Test("Negative: granted → no permission item")
    func grantedHasNoPermissionItem() {
        #expect(!model().actions.contains(.openPermission))
    }

    @Test("Session active: lock items disabled")
    func sessionActive() {
        let m = model(active: true)
        #expect(enabled(m, .lockKeyboard) == false)
        #expect(enabled(m, .lockEverything(seconds: 300)) == false)
        #expect(enabled(m, .about) == true)
    }

    @Test("Secure Input warning row present only when active")
    func secureInputRow() {
        #expect(model(secure: true).items.contains(.warning("Secure Input is active")))
        #expect(!model(secure: false).items.contains { if case .warning = $0 { true } else { false } })
    }

    @Test("Corrupted last preset → 1 Minute checked")
    func corruptedPreset() {
        #expect(checked(model(preset: 99999), .lockEverything(seconds: 60)) == true)
    }

    @Test("Launch at Login checkbox reflects state")
    func launchAtLogin() {
        #expect(checked(model(login: true), .toggleLaunchAtLogin) == true)
        #expect(checked(model(login: false), .toggleLaunchAtLogin) == false)
    }
}
