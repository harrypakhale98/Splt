import Foundation
import SpltCore

/// Turns activity entries that arrived from other people into short, friendly sentences.
enum ChangeMessages {
    /// What a message needs to know about the world, so it can be built without a store.
    struct Names {
        var me: PersonID?
        var person: (PersonID) -> String?
        var group: (GroupID) -> String?
        /// The group itself, for where a tap leads: a friend's direct group opens the friend.
        var details: (GroupID) -> SplitGroup? = { _ in nil }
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
        let entry = ActivityEntry(
            groupID: payload.fields.uuid("groupID").map(GroupID.init(rawValue:)), actorID: actor, event: event, createdAt: created
        )
        guard let body = sentence(for: entry, actor: actorName, names: names) else { return nil }
        return Item(
            content: LocalNotificationContent(
                identifier: identifier(forRecordName: payload.recordName), title: "Splt", body: body, link: link(for: entry, names: names)
            ),
            date: created
        )
    }

    /// What tapping the same row in Activity opens. Nil, which opens Activity, for a row that opens nothing.
    private static func link(for entry: ActivityEntry, names: Names) -> URL? {
        let groups = entry.groupID.flatMap(names.details).map { [$0.id: $0] } ?? [:]
        return ActivityDestination.route(for: entry, me: names.me, groups: groups).flatMap { DeepLink($0) }?.url
    }

    /// The notification that tells of one activity row, so it can be taken back if the row is.
    static func identifier(forRecordName recordName: String) -> String {
        "splt.activity.\(recordName)"
    }

    /// Activity's sentence for the row, with the group it happened in. Nil for a row nobody is told about.
    private static func sentence(for entry: ActivityEntry, actor: String, names: Names) -> String? {
        let place = entry.groupID.flatMap(names.group).flatMap { $0.isEmpty ? nil : $0 }
        switch entry.event {
        case .groupCreated, .memberJoined:
            return nil
        case .reminderSent(let recipient, _) where recipient != names.me || names.me == nil:
            // only the person it was for hears about it; the rest of the group syncs it silently
            return nil
        case .memberAdded(let person) where person == entry.actorID:
            // someone who adds themselves joined, as Activity says it, here with the group in place of "the group"
            if let place { return String(localized: "\(actor) joined \(place)") }
        case .memberRemoved(let person) where person == entry.actorID:
            if let place { return String(localized: "\(actor) left \(place)") }
        case .memberAdded(let person):
            if let place { return String(localized: "\(actor) added \(member(person, names: names)) to \(place)").drawable }
        case .memberRemoved(let person):
            if let place { return String(localized: "\(actor) removed \(member(person, names: names)) from \(place)").drawable }
        case .groupArchived:
            if let place { return String(localized: "\(actor) archived \(place)") }
        case .groupRestored:
            if let place { return String(localized: "\(actor) restored \(place)") }
        case .commentAdded, .groupRenamed:
            // a comment ends in someone's own words, where the group would read as one of them, and a new name is the
            // group's own
            return activitySentence(for: entry, actor: actor, names: names)
        default:
            break
        }
        let sentence = activitySentence(for: entry, actor: actor, names: names)
        guard let place else { return sentence }
        return String(localized: "\(sentence) in \(place)")
    }

    /// The sentence the Activity tab shows for the row, so both say the same thing about it.
    private static func activitySentence(for entry: ActivityEntry, actor: String, names: Names) -> String {
        // someone this phone doesn't know is "someone" inside a sentence. Activity starts one with "Someone" itself
        let inside = peopleInside(entry.event).map { ($0, names.person($0) ?? String(localized: "someone")) }
        var known = Dictionary(inside, uniquingKeysWith: { first, _ in first })
        if case .paymentRecorded(let payment) = entry.event { known[payment.payer] = names.person(payment.payer) }
        if let id = entry.actorID { known[id] = actor }
        return GroupActivityText(currentPerson: names.me, names: known, locale: names.locale).sentence(for: entry).drawable
    }

    /// Someone inside a sentence: "you", their name, or "someone" when this phone doesn't know them.
    private static func member(_ person: PersonID, names: Names) -> String {
        if person == names.me { return String(localized: "you") }
        return names.person(person) ?? String(localized: "someone")
    }

    /// The people a sentence about the event names after its first word.
    private static func peopleInside(_ event: ActivityEvent) -> [PersonID] {
        switch event {
        case .memberAdded(let person), .memberRemoved(let person), .reminderSent(let person, _): [person]
        case .paymentRecorded(let payment): [payment.receiver]
        case .paymentUndone(let payment): [payment.payer, payment.receiver]
        default: []
        }
    }
}
