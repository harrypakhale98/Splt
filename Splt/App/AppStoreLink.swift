import Foundation

/// Splt's App Store page, for the text people share with friends who don't have it yet.
enum AppStoreLink {
    static let url = URL(string: "https://apps.apple.com/app/id6832841859")!

    /// The last line of a message someone shares from Splt, so whoever gets it can find the app. It
    /// says what the trip recap card says.
    static var signature: String {
        String(localized: "Made with Splt: \(url.absoluteString)")
    }

    /// Text with the signature on its own paragraph at the end.
    static func signed(_ text: String) -> String {
        text.isEmpty ? text : text + "\n\n" + signature
    }
}
