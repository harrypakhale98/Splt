import Foundation

enum GroupErrorMessage {
    static func text(for error: any Error) -> String {
        guard let error = error as? DataError else {
            return String(localized: "Something went wrong. Please try again.")
        }
        switch error {
        case .memberStillHasBalance:
            return String(localized: "Settle up first. This person still owes or is owed money in the group.")
        case .memberOnRecurringExpense(let title):
            return String(localized: "This person is part of the recurring expense “\(title)”. Change or delete it first.")
        case .unreadableCSV(let detail):
            return String(localized: "This doesn't look like a CSV export Splt can read. \(detail)")
        case .notFound:
            return String(localized: "That group is no longer available.")
        default:
            return String(localized: "Something went wrong. Please try again.")
        }
    }

    static func exportText(for error: any Error) -> String {
        if let error = error as? DataError, case .notFound = error { return text(for: error) }
        return String(localized: "Splt couldn't prepare the export. Try again.")
    }
}
