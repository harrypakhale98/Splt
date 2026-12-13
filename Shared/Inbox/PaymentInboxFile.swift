import Foundation

/// The inbox on disk. One small JSON file, shared through the app group so the share extension
/// and the widgets see the same payments. It is readable while the phone is locked once it has been
/// unlocked after a restart, because Wallet hands payments over at the checkout.
struct PaymentInboxFile: Sendable {
    static let appGroupID = "group.com.harrypakhale.splt"

    let url: URL

    /// The app group's file, or one in Application Support when the build has no app group.
    static var shared: PaymentInboxFile {
        let manager = FileManager.default
        let folder = manager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
            ?? manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
    }

    /// Defaults shared with the extensions, or the standard ones without an app group.
    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    func read() -> PaymentInboxState {
        var state = PaymentInboxState()
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            state = Self.decode(at: url) ?? PaymentInboxState()
        }
        return state
    }

    /// Reads, changes and writes the file in one step, so the app and an extension never overwrite each other.
    /// Returns nil and writes nothing when the file is there but can't be read right now.
    @discardableResult
    func update<Result>(_ change: (inout PaymentInboxState) -> Result) -> Result? {
        var result: Result?
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &error) { url in
            guard var state = Self.decode(at: url) else { return }
            result = change(&state)
            Self.write(state, to: url)
        }
        return result
    }

    /// The saved state, an empty one when there is no file yet, or nil when the file is there but can't be
    /// opened, for example on an I/O error. Writing over it then would lose every payment in it.
    private static func decode(at url: URL) -> PaymentInboxState? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return PaymentInboxState()
        } catch {
            return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? nil : PaymentInboxState()
        }
        guard let state = try? JSONDecoder().decode(PaymentInboxState.self, from: data) else {
            // a file this build can't read at all is put aside, never written over, so nothing caught is lost for good
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.copyItem(at: url, to: aside)
            return PaymentInboxState()
        }
        return state
    }

    private static func write(_ state: PaymentInboxState, to url: URL) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
