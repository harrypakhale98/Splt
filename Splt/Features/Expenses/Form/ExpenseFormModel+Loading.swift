import Foundation
import SpltCore

extension ExpenseFormModel {
    func load() {
        do {
            me = try services.people.me()
            switch mode {
            case .add(let groupID, let prefill):
                guard let group = try services.groups.group(id: groupID) else { return failToLoad() }
                try configure(group: group, extra: [])
                // A draft with a total brings its own currency below, which wins over the remembered one.
                currencyCode = startingCurrency(for: group)
                applyDefaults()
                applyDefaultSplit(of: group)
                if let prefill {
                    // a copied expense holds what a person chose, so nothing in it counts as filled in
                    if !prefill.isChosen { beginFill() }
                    apply(prefill)
                    endFill()
                    // a payment or shared text brings a title but often no category: find one for it
                    if prefill.category == nil { detectCategory(quietly: true, delay: .zero) }
                }
            case .edit(let id):
                guard let expense = try services.expenses.expense(id: id),
                      let groupID = expense.groupID,
                      let group = try services.groups.group(id: groupID) else { return failToLoad() }
                try configure(group: group, extra: Array(expense.participants))
                let details = try services.expenses.details(id: id)
                original = expense
                originalExtras = details?.extras ?? ExpenseExtras()
                populate(from: expense)
                receipt = ReceiptAttachment(storedFileName: originalExtras.receiptFileName)
                openedAsBuilt = makeExpense()
            case .editRecurring(let template):
                guard let groupID = template.groupID, let group = try services.groups.group(id: groupID) else {
                    return failToLoad()
                }
                try configure(group: group, extra: Array(template.payers.keys) + Array(template.split.participants))
                self.template = template
                populate(from: template.expense(on: template.rule.startDate))
                date = template.rule.startDate
                repeatChoice = RepeatChoice(frequency: template.rule.frequency, endDate: template.rule.endDate)
            }
        } catch {
            failToLoad()
        }
    }

    private func failToLoad() {
        loadFailed = true
    }

    /// The group's name for the form's subtitle. A friend's direct group is named after the friend as
    /// whoever made it typed it, so it shows the other member's current name instead.
    var groupDisplayName: String {
        guard let group else { return "" }
        guard group.kind == .friend else { return group.name }
        return members.first { group.memberIDs.contains($0.id) && $0.id != me?.id }?.name ?? group.name
    }

    func configure(group: SplitGroup, extra: [PersonID]) throws {
        self.group = group
        // `extra` can name someone twice, as when a person who has left both paid and shares the cost. The form
        // lists each person once, and the split bar crashes on a second copy.
        var seen: Set<PersonID> = []
        let ids = (group.memberIDs + extra.sorted()).filter { seen.insert($0).inserted }
        members = try services.people.people(ids: ids)
        currencyCode = group.currencyCode
    }

    private func applyDefaults() {
        payer.single = me?.id ?? members.first?.id
        participants = Set(members.map(\.id))
        date = dependencies.now()
    }

    private func populate(from expense: Expense) {
        setAmount(expense.total)
        currencyCode = expense.total.currencyCode
        title = expense.title
        category = expense.category
        // the stored category was chosen already, so a title that is only looked at is not read again
        categoryTitle = expense.title.trimmingCharacters(in: .whitespacesAndNewlines)
        date = expense.date
        note = expense.note
        payer = PayerState(payers: expense.payers, locale: locale)
        let inSplit = expense.split.participants
        participants = inSplit.isEmpty ? Set(members.map(\.id)) : inSplit
        split = SplitEditorState(definition: expense.split, locale: locale)
    }

    /// Shows a stored total. A negative one makes the form a refund, and the text keeps its size.
    func setAmount(_ total: Money) {
        isRefund = total.isNegative
        let size = total.isNegative ? 0 &- total.minorUnits : total.minorUnits
        amountText = AmountInput.text(for: Money(minorUnits: size, currencyCode: total.currencyCode), locale: locale)
    }

    /// Fills the form from a draft handed in by the caller, such as a duplicate.
    func apply(_ draft: ExpenseDraft) {
        if !draft.title.isEmpty { title = draft.title }
        if let total = draft.total {
            currencyCode = total.currencyCode
            setAmount(total)
        }
        if let date = draft.date { self.date = date }
        if let category = draft.category {
            self.category = category
            // the category goes with this title, so the same title is not read again, after an Undo either
            categoryTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            // Found by the app, not chosen: it shows the sparkle, and a new title may change it. General is no
            // finding, so it shows none, and a new title may change it all the same.
            if !draft.isChosen, category != .general { autoCategory = category }
        }
        if !draft.note.isEmpty { note = draft.note }
        if let repeats = draft.repeats { repeatChoice.frequency = repeats }
        // The draft can name people who have left the group since. The form cannot show them,
        // so they must not stay in what it saves.
        let present = Set(members.map(\.id))
        let payers = draft.payers.filter { present.contains($0.key) }
        if !payers.isEmpty {
            payer = PayerState(payers: payers, locale: locale)
        } else if !draft.payers.isEmpty {
            // whoever paid has left, so Save asks who paid rather than quietly making it you
            payer = PayerState()
        }
        if let definition = draft.split {
            let inSplit = definition.participants.intersection(present)
            participants = inSplit.isEmpty ? participants : inSplit
            split = SplitEditorState(definition: definition, locale: locale)
            split.keepPeople(present)
        }
    }
}

extension ExpenseFormModel {
    /// Groups the expense can be added to, newest first. Empty unless adding.
    var availableGroups: [SplitGroup] {
        guard case .add = mode else { return [] }
        let groups = (try? services.groups.groups(includeArchived: false)) ?? []
        let left = LeftGroupsStore(defaults: dependencies.defaults)
        return groups.filter { $0.kind != .friend && !left.contains($0.id) }
    }

    /// Moves a new expense to another group, resetting the people-based fields to that group's members.
    func switchGroup(to id: GroupID) {
        guard case .add = mode, id != group?.id,
              let next = try? services.groups.group(id: id) else { return }
        // A currency picked by hand or read from a receipt stays. One the form only started with follows the new group.
        let startedWith = group.map(startingCurrency(for:))
        let chosenCurrency = currencyCode != startedWith ? currencyCode : nil
        let currencyWasFilled = filledFields.contains(.currency)
        do {
            try configure(group: next, extra: [])
        } catch {
            return
        }
        currencyCode = chosenCurrency ?? startingCurrency(for: next)
        if chosenCurrency != nil, currencyWasFilled { filledFields.insert(.currency) }
        participants = Set(members.map(\.id))
        payer = PayerState()
        payer.single = members.contains { $0.id == me?.id } ? me?.id : members.first?.id
        // The items, tax, tip and discount belong to the bill, not to the group. Only who owes what starts over.
        split.keepPeople([])
        if split.method != .itemized { split.method = .equal }
        applyDefaultSplit(of: next)
        // the form chose these, not the person, so a description may still fill them
        autoPeople = PeopleChoice(self)
        payerPickedByHand = false
        // a match found in the old group does not apply here, so the warning clears until the next check
        possibleDuplicates = []
    }

    /// The currency a new expense in `group` starts in: the one the last expense added there used,
    /// so a trip abroad does not cost a currency change on every expense, else the group's own.
    func startingCurrency(for group: SplitGroup) -> String {
        // once a trip group's last day is over, its expenses start in the group's own currency again
        if group.kind == .trip, let end = group.tripEnd,
           let after = Calendar.current.date(byAdding: .day, value: 1, to: TripDay.startOfDay(end)),
           dependencies.now() >= after {
            return group.currencyCode
        }
        return dependencies.defaults.string(forKey: Self.lastCurrencyKey(for: group.id)) ?? group.currencyCode
    }

    /// Remembers the currency of an expense just added to `group`. The group's own currency is not
    /// stored, so a group whose currency changes later is not held to the old one.
    func rememberCurrency(_ code: String, for group: SplitGroup) {
        let key = Self.lastCurrencyKey(for: group.id)
        if code == group.currencyCode {
            dependencies.defaults.removeObject(forKey: key)
        } else {
            dependencies.defaults.set(code, forKey: key)
        }
    }

    static let lastGroupKey = "expenses.lastGroupID"

    static func lastCurrencyKey(for groupID: GroupID) -> String {
        "expenses.lastCurrency.\(groupID.description)"
    }
}
