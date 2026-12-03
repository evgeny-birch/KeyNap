import AppKit
import ApplicationServices

/// Reads and requests the Accessibility permission.
protocol TrustProviding: Sendable {
    func isTrusted() -> Bool
}

struct SystemTrustProvider: TrustProviding {
    func isTrusted() -> Bool { AXIsProcessTrusted() }
}

@MainActor
final class PermissionService {
    private let provider: TrustProviding

    init(provider: TrustProviding = SystemTrustProvider()) {
        self.provider = provider
    }

    var isTrusted: Bool { provider.isTrusted() }

    /// Asks macOS to show its own Accessibility prompt. The app cannot grant itself the permission.
    /// The literal key is `kAXTrustedCheckOptionPrompt`'s value; the global var is not concurrency-safe in Swift 6.
    @discardableResult
    func requestSystemPrompt() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Opens System Settings → Privacy & Security → Accessibility.
    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
