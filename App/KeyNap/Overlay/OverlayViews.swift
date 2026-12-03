import SwiftUI

/// Root overlay view: switches between S4–S7 (Stitch screens 4–8).
struct OverlayRootView: View {
    let model: OverlayViewModel
    let onHoldBegan: () -> Void
    let onHoldEnded: () -> Void
    let onAccessibilityUnlock: () -> Void
    let onCancelArming: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(0.45)
            content
                .transition(.opacity)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch model.screen {
        case .hidden:
            EmptyView()
        case .keyboardLocked:
            KeyboardLockedCard(model: model, onHoldBegan: onHoldBegan, onHoldEnded: onHoldEnded,
                               onAccessibilityUnlock: onAccessibilityUnlock)
        case .arming:
            ArmingView(model: model, onCancel: onCancelArming)
        case .everythingLocked:
            EverythingLockedView(model: model)
        case .unlocked:
            UnlockedView()
        }
    }
}

// MARK: - S4 Keyboard locked

private struct KeyboardLockedCard: View {
    let model: OverlayViewModel
    let onHoldBegan: () -> Void
    let onHoldEnded: () -> Void
    let onAccessibilityUnlock: () -> Void
    @State private var pressing = false

    var body: some View {
        VStack(spacing: 22) {
            if model.showsSecureInputBanner { SecureInputBanner() }

            Image(systemName: "keyboard")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(L10n.text("overlay.k.title"))
                .font(.system(size: 26, weight: .semibold))

            holdButton

            Text(L10n.text("overlay.k.hold"))
                .font(.headline)

            Text(String(format: L10n.text("overlay.k.autoUnlock"), model.remainingText))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)

            TouchIdHint().padding(.top, 6)
        }
        .padding(36)
        .frame(width: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }

    private var holdButton: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.12), lineWidth: 8)
            Circle()
                .trim(from: 0, to: model.holdProgress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle().fill(.white.opacity(pressing ? 0.14 : 0.08)).padding(14)
            Image(systemName: "lock.open.fill").font(.system(size: 34, weight: .medium))
        }
        .frame(width: 140, height: 140)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressing { pressing = true; onHoldBegan() } }
                .onEnded { _ in pressing = false; onHoldEnded() }
        )
        .accessibilityElement()
        .accessibilityLabel(L10n.text("overlay.k.hold"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onAccessibilityUnlock() }
    }
}

// MARK: - S5 Arming

private struct ArmingView: View {
    let model: OverlayViewModel
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Text("\(model.armingSecondsLeft)")
                .font(.system(size: 160, weight: .thin).monospacedDigit())
                .contentTransition(.numericText())
            Text(String(format: L10n.text("overlay.arm.title"), model.armingSecondsLeft))
                .font(.system(size: 26, weight: .semibold))
            Text(L10n.text("overlay.arm.hint"))
                .font(.title3).foregroundStyle(.secondary)
            Button(L10n.text("overlay.arm.cancel"), action: onCancel)
                .controlSize(.large)
                .padding(.top, 10)
            TouchIdHint().padding(.top, 24)
        }
    }
}

// MARK: - S6 Everything locked

private struct EverythingLockedView: View {
    let model: OverlayViewModel

    var body: some View {
        VStack(spacing: 28) {
            if model.showsSecureInputBanner { SecureInputBanner() }
            ZStack {
                Circle().stroke(.white.opacity(0.1), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: 1 - model.sessionProgress)
                    .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(model.remainingText)
                    .font(.system(size: 96, weight: .light).monospacedDigit())
            }
            .frame(width: 320, height: 320)
            .accessibilityElement(children: .combine)
            Text(L10n.text("overlay.a.title"))
                .font(.system(size: 24, weight: .semibold))
            TouchIdHint().padding(.top, 20)
        }
    }
}

// MARK: - S7 Unlocked

private struct UnlockedView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 72))
                .foregroundStyle(.green)
            Text(L10n.text("overlay.done"))
                .font(.system(size: 26, weight: .semibold))
        }
        .padding(40)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

// MARK: - Shared pieces

private struct TouchIdHint: View {
    var body: some View {
        Label(L10n.text("overlay.touchIdHint"), systemImage: "touchid")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

private struct SecureInputBanner: View {
    var body: some View {
        Label(L10n.text("overlay.secureInput"), systemImage: "exclamationmark.triangle.fill")
            .font(.callout.weight(.medium))
            .foregroundStyle(.black)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color.yellow, in: RoundedRectangle(cornerRadius: 10))
    }
}
