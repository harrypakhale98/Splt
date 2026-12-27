import Foundation
import SpltCore

extension ExpenseFormModel {
    enum SaveFailure: Error {
        case notReady
    }

    /// The expense the form describes right now, or nil while something blocks saving.
    func makeExpense() -> Expense? {
        guard let group, let total, issue == nil,
              case .payers(let payers) = payer.payers(total: total, locale: locale),
              case .definition(let definition) = split.definition(
                participants: participants, currencyCode: currencyCode, locale: locale, refund: total.isNegative
              ) else { return nil }
        return Expense(
            id: original?.id ?? ExpenseID(),
            groupID: group.id,
            title: title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces),
            total: total,
            date: date,
            category: category,
            payers: payers,
            split: definition,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Saves the expense or template and returns the stored expense. Throws `SaveFailure.notReady`
    /// when `canSave` is false, or the repository's error.
    @discardableResult
    func save() throws -> Expense {
        if let savedExpense { return savedExpense }
        guard canSave, var expense = makeExpense() else { throw SaveFailure.notReady }
        switch mode {
        case .add:
            try saveNew(&expense)
            if let group {
                let lastUsed = LastUsedStore(defaults: dependencies.defaults)
                lastUsed.rememberGroup(group)
                lastUsed.rememberCurrency(expense.total.currencyCode, in: group)
            }
            // typed from scratch, so To Split can offer to catch the next one
            if case .add(_, nil) = mode {
                let added = dependencies.defaults.integer(forKey: PaymentInbox.manualAddsKey)
                dependencies.defaults.set(added + 1, forKey: PaymentInbox.manualAddsKey)
            }
        case .edit:
            expense = try saveEdit(expense)
        case .editRecurring:
            try saveTemplate(expense)
        }
        saveCount += 1
        savedExpense = expense
        return expense
    }

    private func saveNew(_ expense: inout Expense) throws {
        var extras = ExpenseExtras()
        let storedName = try storeNewReceipt()
        extras.receiptFileName = storedName
        do {
            if let frequency = repeatChoice.frequency {
                let rule = RecurrenceRule(frequency: frequency, startDate: expense.date, endDate: repeatChoice.endDate)
                let template = RecurringExpense(
                    groupID: expense.groupID, title: expense.title, total: expense.total, category: expense.category,
                    payers: expense.payers, split: expense.split, note: expense.note, rule: rule,
                    lastCreatedOccurrence: expense.date, createdBy: me?.id, createdAt: dependencies.now()
                )
                expense.id = OccurrenceID.expenseID(template: template.id, occurrence: expense.date)
                extras.recurrence = rule
                extras.recurringExpenseID = template.id
                try services.recurring.add(template)
                do {
                    try services.expenses.add(expense, extras: extras)
                } catch {
                    try? services.recurring.delete(id: template.id)
                    throw error
                }
            } else {
                try services.expenses.add(expense, extras: extras)
            }
        } catch {
            if let storedName { dependencies.receipts.delete(storedName) }
            throw error
        }
    }

    /// Saves only what was edited here onto the expense as it is now, so a friend's item pick, note or receipt
    /// that synced in while the form was open is kept. Returns the expense as saved.
    private func saveEdit(_ edited: Expense) throws -> Expense {
        let current = try services.expenses.expense(id: edited.id)
        let expense = merged(edited, onto: current)
        var extras = try services.expenses.details(id: edited.id)?.extras ?? originalExtras
        let oldName = extras.receiptFileName
        let newName = try storeNewReceipt()
        if let newName {
            extras.receiptFileName = newName
        } else if receipt.storedFileName == nil, originalExtras.receiptFileName != nil {
            // removed here; a receipt added elsewhere while the form was open is a different one and stays
            extras.receiptFileName = nil
        }
        do {
            try services.expenses.update(expense, extras: extras)
        } catch {
            if let newName { dependencies.receipts.delete(newName) }
            throw error
        }
        if let oldName, oldName != extras.receiptFileName {
            dependencies.receipts.delete(oldName)
        }
        return expense
    }

    private func merged(_ edited: Expense, onto current: Expense?) -> Expense {
        guard let opened = openedAsBuilt, var result = current else { return edited }
        if edited.title != opened.title { result.title = edited.title }
        if edited.date != opened.date { result.date = edited.date }
        if edited.category != opened.category { result.category = edited.category }
        if edited.note != opened.note { result.note = edited.note }
        // the amount, who paid and the split only add up together, so an edit to any of them takes all three
        if edited.total != opened.total || edited.payers != opened.payers || edited.split != opened.split {
            result.total = edited.total
            result.payers = edited.payers
            result.split = edited.split
        }
        return result
    }

    private func saveTemplate(_ expense: Expense) throws {
        guard let opened = template else { throw SaveFailure.notReady }
        // Start from the template as it is now, not as the form opened: the schedule may have added an
        // occurrence since, or another phone paused it. Only what the form edits is changed.
        let current = try opened.groupID.flatMap { try services.recurring.templates(in: $0).first { $0.id == opened.id } }
        var updated = current ?? opened
        updated.title = expense.title
        updated.total = expense.total
        updated.category = expense.category
        updated.payers = expense.payers
        updated.split = expense.split
        updated.note = expense.note
        if let frequency = repeatChoice.frequency { updated.rule.frequency = frequency }
        updated.rule.endDate = repeatChoice.endDate
        try services.recurring.update(updated)
    }

    private func storeNewReceipt() throws -> String? {
        guard let data = receipt.pendingImage else { return nil }
        return try dependencies.receipts.save(data)
    }

    /// A sentence for the error alert.
    func message(for error: any Error) -> String {
        if case DataError.invalidExpense = error {
            return String(localized: "This expense doesn't add up. Check the amounts and try again.")
        }
        // it, or its group, was deleted on another phone while the form was open, so trying again can't work
        if case DataError.notFound = error {
            return String(localized: "The group or expense may have been deleted.")
        }
        return String(localized: "The expense couldn't be saved. Try again.")
    }

    /// Looks for an existing expense that matches the one being added, to warn before saving.
    func refreshDuplicates() {
        guard case .add = mode, let expense = makeExpense() else {
            possibleDuplicates = []
            return
        }
        possibleDuplicates = (try? services.expenses.duplicates(of: expense, withinDays: 3)) ?? []
    }
}
