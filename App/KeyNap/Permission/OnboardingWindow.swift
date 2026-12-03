import AppKit
import SwiftUI

/// Screen S3 — fallback onboarding when the system prompt was dismissed or permission was revoked.
@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private let permission: PermissionService
    private let provider: TrustProviding
    private var model: OnboardingViewModel?
    var onGranted: (() -> Void)?

    init(permission: PermissionService, provider: TrustProviding = SystemTrustProvider()) {
        self.permission = permission
        self.provider = provider
    }

    func show() {
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let model = OnboardingViewModel(provider: provider)
        model.onGranted = { [weak self] in
            // Show "All set" briefly, then close (within 2 s).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    self?.close()
                    self?.onGranted?()
                }
            }
        }
        let view = OnboardingView(model: model, openSettings: { [permission] in permission.openAccessibilitySettings() })
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "KeyNap"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: view)
        w.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model?.stopPolling()
                self?.window = nil
                self?.model = nil
            }
        }
        self.window = w
        self.model = model
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        model.startPolling()
    }

    func close() { window?.close() }
}

struct OnboardingView: View {
    let model: OnboardingViewModel
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "keyboard")
                    .font(.system(size: 34, weight: .regular))
                    .frame(width: 64, height: 64)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                Image(systemName: "lock.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.white, .blue)
                    .offset(x: 6, y: 6)
            }
            .accessibilityHidden(true)

            Text(L10n.text("onboarding.title"))
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 10) {
                step(1, L10n.text("onboarding.step1"))
                step(2, L10n.text("onboarding.step2"))
                step(3, L10n.text("onboarding.step3"))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            Label(L10n.text("onboarding.why"), systemImage: "checkmark.shield.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
                .labelStyle(PrivacyLabelStyle())

            Button(L10n.text("onboarding.open"), action: openSettings)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)

            statusLine
        }
        .padding(24)
        .frame(width: 480)
    }

    @ViewBuilder private var statusLine: some View {
        switch model.status {
        case .waiting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.text("onboarding.waiting")).foregroundStyle(.secondary)
            }
        case .granted:
            Label(L10n.text("onboarding.granted"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)")
                .font(.caption.weight(.semibold))
                .frame(width: 20, height: 20)
                .background(.quaternary, in: Circle())
            Text(text)
        }
    }
}

private struct PrivacyLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: 8) {
            configuration.icon.foregroundStyle(.green)
            configuration.title
        }
    }
}
