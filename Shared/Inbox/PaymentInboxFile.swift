import Foundation
import SpltCore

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

    /// Where a copy of a damaged inbox is kept, in case it can still be saved.
    static func aside(of url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("unreadable.json")
    }

    func read() -> PaymentInboxState {
        readIfPossible() ?? PaymentInboxState()
    }

    /// Nil when the file is there but can't be read right now, which is not the same as an empty inbox.
    func readIfPossible() -> PaymentInboxState? {
        var state: PaymentInboxState?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            state = Self.decode(at: url)
        }
        return state
    }

    /// Reads, changes and writes the file in one step, so the app and an extension never overwrite each other.
    /// Nil when nothing was saved: the file is there but can't be read right now, or writing it failed, as with no
    /// space left. The file is then as it was, so say so rather than act as if the change was made.
    @discardableResult
    func update<Result>(_ change: (inout PaymentInboxState) -> Result) -> Result? {
        var result: Result?
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &error) { url in
            guard var state = Self.decode(at: url) else { return }
            let changed = change(&state)
            if Self.write(state, to: url) { result = changed }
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
            putAside(data, from: url)
            return PaymentInboxState()
        }
        return state
    }

    /// Keeps a copy of a damaged inbox, dated the day it was put aside. The same one is found again each time the
    /// inbox is read until something is caught, and keeps its first date.
    private static func putAside(_ data: Data, from url: URL) {
        let aside = aside(of: url)
        guard (try? Data(contentsOf: aside)) != data else { return }
        try? data.write(to: aside, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// False when it couldn't be saved. The write is atomic, so the file is then as it was.
    static func write(_ state: PaymentInboxState, to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(state) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }
}

extension PaymentInboxFile {
    /// Saves a payment added by hand, as the share sheet does. One shared again waits a week from now, so the
    /// widgets count it again even if the app had set it aside as too old, until the app next looks at it.
    /// Nil when it couldn't be saved. A payment that comes back split was split before, so nothing was added.
    func captureByHand(
        merchant: String, amount: Money, date: Date, timeKnown: Bool, now: Date,
        defaults: UserDefaults = PaymentInboxFile.sharedDefaults
    ) -> PendingPayment? {
        guard let caught = update({
            $0.capture(merchant: merchant, amount: amount, date: date, source: .screenshot, timeKnown: timeKnown, now: now)
        }) else { return nil }
        if caught.payment.status == .pending { ToSplitSnapshot.recount(caught.payment.id, in: defaults) }
        return caught.payment
    }
}
