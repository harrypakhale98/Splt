import Foundation

/// A field a fill can set that says so with the sparkle on its chip or line. The category has its own mark,
/// `autoCategory`, because a new title may still change it.
enum FilledField {
    case date, currency, payer
}

extension ExpenseFormModel {
    /// Starts a fill: until `endFill()`, what changes is the app's doing and not the person's.
    func beginFill() {
        fillStart = FillState(self)
    }

    /// Ends a fill, and marks every field it gave a new value. One it left as it was keeps the mark it had, or none.
    func endFill() {
        guard let start = fillStart else { return }
        fillStart = nil
        // the form shows the day and not the time, so a payment from earlier today is still today's
        if !Calendar.current.isDate(date, inSameDayAs: start.date) { filledFields.insert(.date) }
        if currencyCode != start.amount.currencyCode { filledFields.insert(.currency) }
        if payer != start.payer { filledFields.insert(.payer) }
    }

    /// Called each time one of these fields is set. Outside a fill the person set it, so its sparkle goes, and a
    /// payer stays theirs. Opening the form, a group switch and Undo set fields too, and put this right after.
    func fieldWasSet(_ field: FilledField) {
        guard fillStart == nil else { return }
        if field == .payer { payerPickedByHand = true }
        if field == .date { datePickedByHand = true }
        if filledFields.contains(field) { filledFields.remove(field) }
    }

    /// True when the person chose this field and no fill has changed it since.
    func isChosen(_ field: FilledField) -> Bool {
        let picked = switch field {
        case .date: datePickedByHand
        case .currency: pickedCurrency == currencyCode
        case .payer: payerPickedByHand
        }
        return picked && !filledFields.contains(field)
    }
}
