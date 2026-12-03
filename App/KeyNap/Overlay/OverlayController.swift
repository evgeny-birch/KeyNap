import AppKit
import KeyNapCore
import SwiftUI

/// One full-screen panel per display, above everything, on all Spaces.
/// Panels absorb clicks so accidental trackpad touches don't reach apps underneath.
@MainActor
final class OverlayController {
    let model = OverlayViewModel()
    private var panels: [NSPanel] = []
    private var screenObserver: NSObjectProtocol?

    var onHoldBegan: () -> Void = {}
    var onHoldEnded: () -> Void = {}
    var onAccessibilityUnlock: () -> Void = {}
    var onCancelArming: () -> Void = {}

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.panels.isEmpty else { return }
                self.rebuildPanels()
            }
        }
    }

    var isVisible: Bool { !panels.isEmpty }

    func show() {
        model.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if panels.isEmpty { rebuildPanels() }
    }

    func hide() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    private func rebuildPanels() {
        panels.forEach { $0.orderOut(nil) }
        panels = NSScreen.screens.map(makePanel)
        panels.forEach { $0.orderFrontRegardless() }
        panels.first?.makeKey()
    }

    private func makePanel(for screen: NSScreen) -> NSPanel {
        let panel = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.setFrame(screen.frame, display: true)
        panel.contentView = FirstMouseHostingView(rootView: OverlayRootView(
            model: model,
            onHoldBegan: { [weak self] in self?.onHoldBegan() },
            onHoldEnded: { [weak self] in self?.onHoldEnded() },
            onAccessibilityUnlock: { [weak self] in self?.onAccessibilityUnlock() },
            onCancelArming: { [weak self] in self?.onCancelArming() }
        ))
        return panel
    }
}

/// Borderless panel that can become key so SwiftUI controls receive clicks.
private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Delivers the very first click to SwiftUI even though KeyNap (a menu-bar app) is not the active app.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
