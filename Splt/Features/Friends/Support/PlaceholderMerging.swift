import Foundation
import SpltCore

/// Moves everything that mentions a placeholder over to another person, then removes the placeholder.
@MainActor
protocol PlaceholderMerging {
    /// Returns how many records changed. Throws `MergeError.sharedRecord` when both people
    /// appear in one expense or payment, because their shares cannot be added together automatically.
    @discardableResult
    func merge(_ placeholder: PersonID, into target: PersonID) throws -> Int
}

enum MergeError: Error, Equatable {
    case notAPlaceholder
    case unknownPerson
    case sharedRecord(Int)

    var message: String {
        switch self {
        case .notAPlaceholder: String(localized: "Only people who haven't joined Splt can be merged.")
        case .unknownPerson: String(localized: "That person is no longer available.")
        case .sharedRecord: String(localized: "They appear in the same expense or payment, so Splt can't combine them automatically. Edit or delete that item first.")
        }
    }

    /// The same for "Which One Are You?", after someone picked `name`. They are in the group already, so it
    /// says what they can still do.
    func joiningMessage(as name: String) -> String {
        switch self {
        case .notAPlaceholder:
            String(localized: "Someone has already joined as \(name). You're in the group under your own name.")
        case .unknownPerson:
            String(localized: "\(name) is no longer in this group. You're in the group under your own name.")
        case .sharedRecord:
            String(localized: "You and \(name) are both in the same expense or payment. Edit or delete it, then open the invite again.")
        }
    }
}

/// Merges through the same rewrite sync uses when a placeholder joins.
@MainActor
struct LivePlaceholderMerger: PlaceholderMerging {
    let services: DataServices

    @discardableResult
    func merge(_ placeholder: PersonID, into target: PersonID) throws -> Int {
        do {
            return try PlaceholderClaimer(tracker: services.makeChangeTracker()).claim(placeholder: placeholder, by: target)
        } catch let error as ClaimError {
            switch error {
            case .notAPlaceholder: throw MergeError.notAPlaceholder
            case .unknownPerson: throw MergeError.unknownPerson
            case .bothInSameRecord(let count): throw MergeError.sharedRecord(count)
            }
        }
    }
}
