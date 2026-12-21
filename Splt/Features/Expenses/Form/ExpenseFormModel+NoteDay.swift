import Foundation

/// Where a day a fill moves the form to was written.
enum NoteDaySource {
    /// A typed, spoken or pasted description.
    case note
    /// A bank text or receipt pasted into the form.
    case pastedText
}

extension ExpenseFormModel {
    /// Moves a new expense to the day its note names, such as "yesterday" or "on Dec 3", and returns the line
    /// that says so. A day the person already picked stays: the form still showing today means nobody has.
    /// A day still to come is never taken.
    func applyNoteDay(_ day: Date?, filled: inout [String], from source: NoteDaySource = .note) -> String? {
        guard case .add = mode, let day else { return nil }
        let calendar = Calendar.current
        let now = dependencies.now()
        guard calendar.isDate(date, inSameDayAs: now), day <= now, !calendar.isDate(day, inSameDayAs: date) else { return nil }
        date = day
        filled.append("date")
        let written = day.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
        return switch source {
        case .note: String(localized: "The date is now \(written), from your note.")
        case .pastedText: String(localized: "The date is now \(written), from the pasted text.")
        }
    }
}
