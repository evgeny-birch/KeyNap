import AppKit

/// Screen S8 — standard About panel with the privacy line.
@MainActor
enum AboutPanel {
    static func show() {
        let credits = NSAttributedString(
            string: L10n.text("about.privacy"),
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                         .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
