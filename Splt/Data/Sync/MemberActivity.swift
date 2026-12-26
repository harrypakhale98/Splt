import Foundation
import SpltCore
import SwiftData

/// Reads from a group's activity who has made a change of their own in it. A row names the person whose
/// phone wrote it, so someone with a row in a group has had that group on their phone, whatever its
/// iCloud share lists. Rows from before they were last removed say nothing: they may never have got
/// the group back. Nor do rows from before the share was made: a group that was shared, stopped and
/// shared again has a new share, which nobody has until they join it.
///
/// It is evidence, not proof. Any member can write a row in anyone's name, and access may have been
/// taken away since the row was written, so it only ever stops this phone saying "hasn't joined yet"
/// (`MemberStatus`). It is read from what is stored, and nothing about it is saved or synced.
@MainActor
struct MemberActivity {
    let context: ModelContext

    /// How far a phone's clock may be behind iCloud's. A share's date is iCloud's and a row's date is the
    /// phone's that wrote it, so a row is taken to be newer than the share when it is dated up to this
    /// long before it. Two minutes covers phones that set their time themselves with room to spare. It
    /// errs towards counting a row, because a wrong "hasn't joined yet" is worse than saying nothing:
    /// what it lets through is a change made in the last two minutes before sharing was stopped and
    /// started again.
    static let clockTolerance: TimeInterval = 120

    /// The earliest date a row can have and still count for a share made at `created`. Nil when the
    /// reading does not say when, and then every row counts.
    static func cutoff(forShareCreatedAt created: Date?) -> Date? {
        created?.addingTimeInterval(-clockTolerance)
    }

    /// The people among `candidates` with a row of their own in the group that is newer than `cutoff`
    /// and than the latest row saying they were removed from it. One small query for each of them and
    /// one for the removals, never the whole feed.
    func active(among candidates: [PersonID], in group: GroupID, after cutoff: Date? = nil) throws -> Set<PersonID> {
        guard !candidates.isEmpty else { return [] }
        let removals = try latestRemovals(in: group)
        var active: Set<PersonID> = []
        for person in candidates {
            // their newest row decides: when it is too old, so is every other
            guard let latest = try latestRow(by: person, in: group) else { continue }
            if let cutoff, latest <= cutoff { continue }
            // leaving writes the removal in their own name, so a row no newer than it is not a change after it
            if let removal = removals[person], latest <= removal { continue }
            active.insert(person)
        }
        return active
    }

    /// The date for a row that says `person` has the group, or nil when a row of their own already says so
    /// for the share made at `created`. It is never earlier than that share or their last removal, so the
    /// row counts even when this phone's clock is behind, and is not written again.
    func dateToRecordJoin(of person: PersonID, in group: GroupID, shareCreatedAt created: Date?, now: Date) throws -> Date? {
        guard try active(among: [person], in: group, after: Self.cutoff(forShareCreatedAt: created)).isEmpty else { return nil }
        let removal = try latestRemovals(in: group)[person]?.addingTimeInterval(1)
        return [now, created, removal].compactMap { $0 }.max()
    }

    /// When the person's newest row in the group was written. Only its actor and date are read, so a
    /// row of a kind this version does not know counts too.
    private func latestRow(by person: PersonID, in group: GroupID) throws -> Date? {
        let gid: UUID? = group.rawValue
        let actor: UUID? = person.rawValue
        var descriptor = FetchDescriptor<ActivityRecord>(
            predicate: #Predicate { $0.groupID == gid && $0.actorID == actor && $0.deletedAt == nil },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.createdAt
    }

    /// When somebody last took another person out of the group. Nil when nobody has: leaving is a row in
    /// the name of the person who left, and does not count.
    func lastRemovalOfSomeone(in group: GroupID) throws -> Date? {
        try removals(in: group).filter { $0.actor != $0.person }.map(\.date).max()
    }

    /// When each person was last removed from the group, whoever removed them.
    private func latestRemovals(in group: GroupID) throws -> [PersonID: Date] {
        var latest: [PersonID: Date] = [:]
        for removal in try removals(in: group) {
            latest[removal.person] = max(latest[removal.person] ?? .distantPast, removal.date)
        }
        return latest
    }

    private struct Removal {
        var person: PersonID
        var actor: PersonID?
        var date: Date
    }

    private func removals(in group: GroupID) throws -> [Removal] {
        let gid: UUID? = group.rawValue
        let kind = ActivityKind.memberRemoved.rawValue
        let rows = try context.fetch(FetchDescriptor<ActivityRecord>(
            predicate: #Predicate { $0.groupID == gid && $0.kindRaw == kind && $0.deletedAt == nil }
        ))
        return rows.compactMap { row in
            guard case .memberRemoved(let person)? = ActivityEntry(row)?.event else { return nil }
            return Removal(person: person, actor: row.actorID.map(PersonID.init(rawValue:)), date: row.createdAt)
        }
    }
}

extension DataServices {
    /// When somebody last took another person out of the group, as far as this phone has heard. Links
    /// made before that no longer bring anything into it (`BalanceReplyStore`).
    func lastRemoval(in group: GroupID) -> Date? {
        (try? MemberActivity(context: environment.context).lastRemovalOfSomeone(in: group)) ?? nil
    }
}
