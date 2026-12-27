import Foundation
import SpltCore

/// Turns an activity entry into a plain sentence.
struct GroupActivityText {
    var currentPerson: PersonID?
    var names: [PersonID: String]
    /// The two people of each friend's one-to-one group. Nobody named or created it: it was made for the
    /// first expense with that friend.
    var pairs: [GroupID: [PersonID]] = [:]
    /// The groups a reminder can name. Its amount is what is owed in that one group, while a message you send
    /// and a reminder for yourself give the total. A group is left out where something else already says it.
    var groupNames: [GroupID: String] = [:]
    var locale: Locale = .current

    func sentence(for entry: ActivityEntry) -> String {
        let actor = name(entry.actorID)
        switch entry.event {
        case .groupCreated(let name):
            if let pair = entry.groupID.flatMap({ pairs[$0] }), let other = pair.first(where: { $0 != entry.actorID }) {
                return String(localized: "\(actor) started splitting with \(member(other))")
            }
            return String(localized: "\(actor) created \(name)")
        case .groupRenamed(let from, let to):
            return String(localized: "\(actor) renamed \(from) to \(to)")
        case .groupArchived:
            return String(localized: "\(actor) archived the group")
        case .groupRestored:
            return String(localized: "\(actor) restored the group")
        case .memberAdded(let id):
            // someone who adds themselves joined, as ChangeMessages says it too
            if id == entry.actorID { return String(localized: "\(actor) joined the group") }
            return String(localized: "\(actor) added \(member(id))")
        case .memberJoined:
            return String(localized: "\(actor) joined the group")
        case .memberRemoved(let id):
            if id == entry.actorID { return String(localized: "\(actor) left the group") }
            return String(localized: "\(actor) removed \(member(id))")
        case .expenseAdded(let expense):
            return String(localized: "\(actor) added \(expense.title)")
        case .expenseEdited(let expense):
            return String(localized: "\(actor) edited \(expense.title)")
        case .expenseDeleted(let expense):
            return String(localized: "\(actor) deleted \(expense.title)")
        case .expenseRestored(let expense):
            return String(localized: "\(actor) restored \(expense.title)")
        case .paymentRecorded(let payment):
            let payer = name(payment.payer), receiver = member(payment.receiver)
            let amount = MoneyFormatting.magnitudeString(payment.amount, locale: locale)
            return String(localized: "\(payer) paid \(receiver) \(amount)")
        case .paymentUndone(let payment):
            let payer = member(payment.payer), receiver = member(payment.receiver)
            let amount = MoneyFormatting.magnitudeString(payment.amount, locale: locale)
            return String(localized: "\(actor) undid \(payer) paying \(receiver) \(amount)")
        case .commentAdded(let expense, let text):
            guard let expense else { return String(localized: "\(actor) commented: \(text)") }
            return String(localized: "\(actor) commented on \(expense.title): \(text)")
        case .expensesImported(let expenses, let payments):
            return String(localized: "\(actor) imported \(expenses) expenses and \(payments) payments")
        case .reminderSent(let recipient, let amounts):
            let owed = ListFormatter.localizedString(byJoining: amounts.map { MoneyFormatting.magnitudeString($0, locale: locale) })
            if let place = entry.groupID.flatMap({ groupNames[$0] }), !place.isEmpty {
                if recipient == currentPerson { return String(localized: "\(actor) reminded you: you owe \(owed) in \(place)") }
                return String(localized: "\(actor) reminded \(member(recipient)) about \(owed) in \(place)")
            }
            if recipient == currentPerson { return String(localized: "\(actor) reminded you: you owe \(owed)") }
            return String(localized: "\(actor) reminded \(member(recipient)) about \(owed)")
        }
    }

    /// The person something was done to, which for the reader is "you" in the middle of a sentence.
    private func member(_ id: PersonID) -> String {
        id == currentPerson ? String(localized: "you") : name(id)
    }

    private func name(_ id: PersonID?) -> String {
        guard let id else { return String(localized: "Someone") }
        if id == currentPerson { return String(localized: "You") }
        return names[id] ?? String(localized: "Someone")
    }
}
