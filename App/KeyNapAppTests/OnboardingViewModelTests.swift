import Foundation
import Testing
@testable import KeyNap

/// Thread-safe fake trust provider. No real permission involved.
final class FakeTrust: TrustProviding, @unchecked Sendable {
    var trusted: Bool
    init(_ trusted: Bool) { self.trusted = trusted }
    func isTrusted() -> Bool { trusted }
}

@MainActor
@Suite("Onboarding view model")
struct OnboardingViewModelTests {
    @Test("Untrusted → waiting, polling starts")
    func untrustedWaits() {
        let vm = OnboardingViewModel(provider: FakeTrust(false))
        #expect(vm.status == .waiting)
        vm.startPolling()
        #expect(vm.isPolling)
        vm.stopPolling()
    }

    @Test("Becomes trusted → granted, polling stops, callback fires once")
    func flipsToGranted() {
        let trust = FakeTrust(false)
        let vm = OnboardingViewModel(provider: trust)
        var fired = 0
        vm.onGranted = { fired += 1 }
        vm.startPolling()
        vm.poll()
        #expect(vm.status == .waiting)       // negative: still untrusted
        trust.trusted = true
        vm.poll()
        vm.poll()
        #expect(vm.status == .granted)
        #expect(vm.isPolling == false)
        #expect(fired == 1)
    }

    @Test("Closing the window stops polling")
    func stopOnClose() {
        let vm = OnboardingViewModel(provider: FakeTrust(false))
        vm.startPolling()
        vm.stopPolling()
        #expect(vm.isPolling == false)
    }

    @Test("Polling keeps running while the user drags/clicks (event-tracking run-loop mode)")
    func pollsDuringEventTracking() {
        let trust = FakeTrust(false)
        let vm = OnboardingViewModel(provider: trust)
        vm.startPolling()
        trust.trusted = true
        let end = Date(timeIntervalSinceNow: 1.6)
        while Date() < end && vm.status != .granted {
            RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.05))
        }
        #expect(vm.status == .granted, "onboarding poll timer did not fire in .eventTracking mode")
        vm.stopPolling()
    }

    @Test("Negative: already trusted → no polling at all")
    func trustedFromStart() {
        let vm = OnboardingViewModel(provider: FakeTrust(true))
        #expect(vm.status == .granted)
        vm.startPolling()
        #expect(vm.isPolling == false)
    }
}

@Suite("String Catalog")
struct CopyTests {
    @Test("Every key resolves to English text, not the key itself", arguments: [
        "menu.lockKeyboard", "menu.permissionNeeded", "overlay.k.hold", "overlay.touchIdHint",
        "onboarding.title", "onboarding.why", "onboarding.open", "onboarding.waiting", "onboarding.granted",
    ])
    func keyResolves(key: String) {
        let value = String(localized: String.LocalizationValue(key), bundle: .main)
        #expect(value != key)
        #expect(value.count > 3)
    }
}
