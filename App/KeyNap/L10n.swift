import Foundation

/// Typed access to the String Catalog. English only.
enum L10n {
    static func text(_ key: String.LocalizationValue) -> String { String(localized: key) }
    static let lockFailedTitle = String(localized: "Could not start the lock")
    static let lockFailedBody = String(localized: "macOS did not allow KeyNap to block input. Your keyboard and trackpad were not locked. Try again; if it keeps failing, turn KeyNap off and on in System Settings → Privacy & Security → Accessibility.")
}
