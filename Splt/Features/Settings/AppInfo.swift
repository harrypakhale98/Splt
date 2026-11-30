import Foundation

enum AppInfo {
    static let sourceCodeURL = URL(string: "https://github.com/harrypakhale98/Splt")!
    /// The website's pages, the same ones its footer and the App Store listing link to.
    static let supportURL = URL(string: "https://splt-app.com/support")!
    static let privacyURL = URL(string: "https://splt-app.com/privacy")!

    static var versionDescription: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}
