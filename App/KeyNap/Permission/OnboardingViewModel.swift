import Foundation
import Observation

/// State for the onboarding window (screen S3). Polls trust only while the window is open.
@MainActor
@Observable
final class OnboardingViewModel {
    enum Status: Equatable { case waiting, granted }

    private(set) var status: Status
    private(set) var isPolling = false

    @ObservationIgnored private let provider: TrustProviding
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored var onGranted: (() -> Void)?

    init(provider: TrustProviding) {
        self.provider = provider
        self.status = provider.isTrusted() ? .granted : .waiting
    }

    /// Starts 1 s polling. Call when the window appears.
    func startPolling() {
        guard !isPolling, status == .waiting else { return }
        isPolling = true
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)          // keep polling while the user drags/clicks
        timer = t
    }

    /// Stops polling. Call when the window closes.
    func stopPolling() {
        timer?.invalidate()
        timer = nil
        isPolling = false
    }

    /// One poll step; exposed for tests.
    func poll() {
        guard status == .waiting, provider.isTrusted() else { return }
        status = .granted
        stopPolling()
        onGranted?()
    }
}
