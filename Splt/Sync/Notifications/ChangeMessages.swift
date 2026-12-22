import Foundation
import SpltCore

/// Turns activity entries that arrived from other people into short, friendly sentences.
enum ChangeMessages {
    /// What a message needs to know about the world, so it can be built without a store.
    struct Names {
        var me: PersonID?
        var person: (PersonID) -> String?
        var group: (GroupID) -> String?
        var locale: Locale = .current
    }

    static let freshnessWindow: TimeInterval = 60 * 60
    static let individualLimit = 3

    static func contents(
        for activities: [SyncPayload], names: Names, now: Date
    ) -> [LocalNotificationContent] {
        let gone = expensesThatCameAndWent(in: activities, me: names.me)
        let items = activities
            .filter { payload in expense(of: payload).map { !gone.contains($0) } ?? true }
            .compactMap { message(for: $0, names: names, now: now) }
            .sorted { $0.date < $1.date }
        guard items.count > individualLimit else {
            return items.map(\.content)
        }
        let body = String(localized: "\(items.count) new updates in your groups.")
        return [LocalNotificationContent(
            identifier: "splt.summary.\(items.last?.content.identifier ?? "")", title: "Splt", body: body
        )]
    }

    private struct Item {
        var content: LocalNotificationContent
        var date: Date
    }

    // MARK: Expenses that never really existed

    /// The expenses this batch both adds and leaves deleted, such as one added by mistake and deleted
    /// straight away. This phone never had them, so nothing about them is worth a message: not the add,
    /// not the delete, and not an edit or a comment in between. Only a batch that holds the add counts.
    /// A delete that arrives later is about an expense this phone did show, and is told as before, and
    /// so is one that was restored after its last delete, which is still there. An expense `me` added,
    /// on another of their devices, is one they did have: when someone deletes it before this phone has
    /// fetched it, the delete is still news to them. (Undo in To Split writes no "deleted" row at all and
    /// deletes the "added" one, so it never comes through here: `ExpenseRepository.takeBack`.)
    static func expensesThatCameAndWent(in activities: [SyncPayload], me: PersonID? = nil) -> Set<ExpenseID> {
        var added = Set<ExpenseID>()
        var deleted: [ExpenseID: Date] = [:]
        var restored: [ExpenseID: Date] = [:]
        for payload in activities {
            guard let (event, date) = event(of: payload) else { continue }
            switch event {
            case .expenseAdded(let expense):
                let actor = payload.fields.uuid("actorID").map(PersonID.init(rawValue:))
                if me == nil || actor != me { added.insert(expense.id) }
            case .expenseDeleted(let expense): deleted[expense.id] = max(deleted[expense.id] ?? date, date)
            case .expenseRestored(let expense): restored[expense.id] = max(restored[expense.id] ?? date, date)
            default: continue
            }
        }
        // an expense is always added before it is deleted, whatever two phones' clocks say
        return added.filter { id in
            guard let deletedAt = deleted[id] else { return false }
            return restored[id].map { $0 < deletedAt } ?? true
        }
    }

    private static func event(of payload: SyncPayload) -> (ActivityEvent, Date)? {
        guard payload.recordType == .activity, let created = payload.fields.date("createdAt"),
              let data = payload.fields.data("event"),
              let event = try? RecordCoding.decode(ActivityEvent.self, from: data) else { return nil }
        return (event, created)
    }

    /// The expense an activity entry is about, if it is about one.
    private static func expense(of payload: SyncPayload) -> ExpenseID? {
        guard let (event, _) = event(of: payload) else { return nil }
        switch event {
        case .expenseAdded(let expense), .expenseEdited(let expense), .expenseDeleted(let expense),
             .expenseRestored(let expense):
            return expense.id
        case .commentAdded(let expense, _):
            return expense?.id
        default:
            return nil
        }
    }

    private static func message(for payload: SyncPayload, names: Names, now: Date) -> Item? {
        guard payload.recordType == .activity,
              let created = payload.fields.date("createdAt"),
              now.timeIntervalSince(created) <= freshnessWindow,
              let actor = payload.fields.uuid("actorID").map(PersonID.init(rawValue:)),
              actor != names.me,
              let actorName = names.person(actor),
              let data = payload.fields.data("event"),
              let event = try? RecordCoding.decode(ActivityEvent.self, from: data) else {
            return nil
        }
        let groupName = payload.fields.uuid("groupID").flatMap { names.group(GroupID(rawValue: $0)) }
        guard let body = sentence(for: event, actor: actorName, actorID: actor, group: groupName, names: names) else { return nil }
        return Item(
            content: LocalNotificationContent(identifier: identifier(forRecordName: payload.recordName), title: "Splt", body: body),
            date: created
        )
    }

    /// The notification that tells of one activity row, so it can be taken back if the row is.
    static func identifier(forRecordName recordName: String) -> String {
        "splt.activity.\(recordName)"
    }

    private static func sentence(
        for event: ActivityEvent, actor: String, actorID: PersonID, group: String?, names: Names
    ) -> String? {
        let place = group
        switch event {
        case .expenseAdded(let expense):
            return inGroup(String(localized: "\(actor) added \(expense.title)"), place)
        case .expenseEdited(let expense):
            return inGroup(String(localized: "\(actor) edited \(expense.title)"), place)
        case .expenseDeleted(let expense):
            return inGroup(String(localized: "\(actor) deleted \(expense.title)"), place)
        case .expenseRestored(let expense):
            return inGroup(String(localized: "\(actor) restored \(expense.title)"), place)
        case .paymentRecorded:
            return inGroup(String(localized: "\(actor) recorded a payment"), place)
        case .paymentUndone:
            return inGroup(String(localized: "\(actor) undid a payment"), place)
        case .commentAdded(let expense, _):
            if let expense {
                return inGroup(String(localized: "\(actor) commented on \(expense.title)"), place)
            }
            return inGroup(String(localized: "\(actor) left a comment"), place)
        case .memberAdded(let person):
            // someone who adds themselves joined, as GroupActivityText says it too
            if person == actorID {
                guard let place, !place.isEmpty else { return String(localized: "\(actor) joined the group") }
                return String(localized: "\(actor) joined \(place)")
            }
            return inGroup(String(localized: "\(actor) added \(member(person, names))"), place)
        case .memberRemoved(let person):
            if person == actorID {
                guard let place, !place.isEmpty else { return String(localized: "\(actor) left the group") }
                return String(localized: "\(actor) left \(place)")
            }
            return inGroup(String(localized: "\(actor) removed \(member(person, names))"), place)
        case .groupRenamed(_, let to):
            return String(localized: "\(actor) renamed the group to \(to)")
        case .groupArchived:
            return inGroup(String(localized: "\(actor) archived the group"), place)
        case .groupRestored:
            return inGroup(String(localized: "\(actor) restored the group"), place)
        case .expensesImported(let expenses, _):
            return inGroup(String(localized: "\(actor) imported \(expenses) expenses"), place)
        case .reminderSent(let recipient, let amounts):
            // only the person it was for hears about it; the rest of the group syncs it silently
            guard recipient == names.me, names.me != nil else { return nil }
            let owed = ListFormatter.localizedString(byJoining: amounts.map { MoneyFormatting.magnitudeString($0, locale: names.locale) })
            return inGroup(String(localized: "\(actor) reminded you: you owe \(owed)"), place)
        case .groupCreated:
            return nil
        }
    }

    private static func member(_ person: PersonID, _ names: Names) -> String {
        if person == names.me { return String(localized: "you") }
        return names.person(person) ?? String(localized: "someone")
    }

    private static func inGroup(_ sentence: String, _ group: String?) -> String {
        guard let group, !group.isEmpty else { return sentence }
        return String(localized: "\(sentence) in \(group)")
    }
}
