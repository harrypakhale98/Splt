import Foundation
import SpltCore

extension ExpenseFormModel {
    // MARK: Who's in

    /// The receipt item a tap on a person chip assigns. Nil in the other methods, and while no item is
    /// selected or the selected one has been deleted.
    var itemToAssign: ItemDraft? {
        guard split.method == .itemized else { return nil }
        return split.items.first { $0.id == selectedItemID }
    }

    /// Tapping a person chip: includes or removes them, or assigns the selected receipt item.
    func tapPerson(_ id: PersonID) {
        guard split.method == .itemized else { return toggleParticipant(id) }
        // With no item to assign, nothing changes: who is in the split doesn't show here, and would only
        // turn up changed in another method.
        if let item = itemToAssign { assign(id, to: item.id) }
    }

    func selectEveryone() {
        participants = Set(members.map(\.id))
    }

    /// Who can be picked as having paid: everyone the form lists, and you, since you can pay for a group you are
    /// no longer in. Only the people listed share the cost.
    var payerChoices: [Person] {
        guard let me, !members.contains(where: { $0.id == me.id }) else { return members }
        return members + [me]
    }

    func isPayer(_ id: PersonID) -> Bool {
        payer.isMultiple ? payer.selected.contains(id) : payer.single == id
    }

    /// Long press "Paid by": this person alone paid.
    func makeSolePayer(_ id: PersonID) {
        payer = PayerState()
        payer.single = id
        payersFollowAmount = false
    }

    /// Long press "Also paid": adds or removes a second payer, dividing the payments evenly.
    func toggleAlsoPaid(_ id: PersonID) {
        if !payer.isMultiple {
            guard payer.single != id else { return }
            let first = payer.single ?? me?.id
            payer.isMultiple = true
            payer.selected = Set([first, id].compactMap { $0 })
        } else if payer.selected.contains(id) {
            payer.selected.remove(id)
        } else {
            payer.selected.insert(id)
        }
        if payer.selected.count <= 1 {
            let remaining = payer.selected.first ?? payer.single
            payer = PayerState()
            payer.single = remaining
            payersFollowAmount = false
        } else {
            payersFollowAmount = true
            splitPaymentsEvenly()
        }
    }

    /// Keeps evenly divided payments in step with the amount as it is typed.
    func refollowPayments() {
        guard payersFollowAmount, payer.isMultiple else { return }
        splitPaymentsEvenly()
    }

    /// "You paid 60.00, split 3 ways": the line above the Save button.
    var summaryLine: String {
        guard let total, !total.isZero else { return String(localized: "Enter an amount to get started.") }
        let amount = MoneyFormatting.magnitudeString(total, locale: locale)
        let who: String
        if payer.isMultiple {
            who = String(localized: "\(payer.selected.count) people paid \(amount)")
        } else if let single = payer.single {
            who = single == me?.id ? String(localized: "You paid \(amount)") : String(localized: "\(displayName(for: single)) paid \(amount)")
        } else {
            who = amount
        }
        let people = barPeople.count
        let how: String
        switch split.method {
        case .equal: how = String(localized: "split \(people) ways")
        case .percentage: how = String(localized: "split by percent")
        case .exact: how = String(localized: "split by amount")
        case .shares: how = String(localized: "split by shares")
        case .adjustment: how = String(localized: "split with adjustments")
        case .itemized: how = String(localized: "split by item")
        }
        return "\(who), \(how)"
    }
}
