import CloudKit
import Foundation
import SwiftData

/// A name added by hand stops being a person of its own once someone joins as it. The phone that joined
/// moves the name's history to that person. Every other phone hears it from the group's copy of the
/// name, which says which iCloud user took it, and lets the name go when nothing names it any more.
extension SyncStoreAdapter {
    /// What a fetched copy says about who joined as a name, for the group it came from, or nil when it says
    /// nothing. It is taken out of `payload`: this device keeps one record of a name for all its groups, and a
    /// copy anyone in one group can write must not change what the others hear about the name
    /// (`ClaimedPlaceholders.joined`). `settleWhoJoined` works out what the record itself says.
    func takeWhoJoined(from payload: inout SyncPayload, local: PersonRecord?, in zone: String) -> String? {
        let name = PersonKind.placeholder.rawValue
        guard (local?.kindRaw ?? payload.fields.string("kind")) == name else { return nil }
        if payload.fields.string("kind") != name {
            // The copy makes the name a person on Splt. While another group has the name, it stays a name.
            guard metadata.zonesHoldingCopy(of: payload.recordName).contains(where: { $0 != zone }) else { return nil }
            payload.fields.set("kind", name)
        }
        let user = payload.fields.string("claimedByCloudUserID")
        payload.fields.set("claimedByCloudUserID", local?.claimedByCloudUserID)
        return user
    }

    /// Who joined as a name in one group, as its copy there should say. Nil when nobody has, and in a group that
    /// has not heard: only the phone of whoever joined tells a group.
    func whoJoined(as person: PersonRecord, in zone: String?) -> String? {
        tracker.claimedPlaceholders.whoJoined(as: person.recordName, in: zone, recordSays: person.claimedByCloudUserID)
    }

    /// This device's own record of a name says someone joined as it only when that is so in every group that
    /// holds it. Otherwise it is still a name in one of them, where anyone may join as it. Returns true when
    /// the record changed, which sends nothing. A name taken over here keeps saying so.
    func settleWhoJoined(as person: PersonRecord) -> Bool {
        guard person.kind == .placeholder else { return false }
        let joined = tracker.claimedPlaceholders.joined(as: person.recordName)
        let holding = metadata.zonesHoldingCopy(of: person.recordName)
        guard !joined.isEmpty, !holding.isEmpty, tracker.claimedPlaceholders.person(for: person.id) == nil else { return false }
        let users = holding.compactMap { joined[$0] }
        let mark = users.count == holding.count ? users.first : nil
        guard person.claimedByCloudUserID != mark else { return false }
        person.claimedByCloudUserID = mark
        return true
    }

    /// The copy of a name taken over on this device arrived from a group. Returns true when this device's
    /// own copy has to be saved to that group again.
    func nameTakenHereArrived(_ local: PersonRecord, copy: SyncPayload, in zone: CKRecordZone.ID) throws -> Bool {
        let claims = tracker.claimedPlaceholders
        let known = claims.joined(as: local.recordName)[zone.zoneName]
        let mine = local.claimedByCloudUserID
        let theirs = copy.fields.string("claimedByCloudUserID")
        guard theirs != mine else {
            if let mine { claims.noteJoined(mine, as: local.recordName, in: zone.zoneName) }
            return false
        }
        if let theirs {
            // Someone else's save of the name reached this group first, so the name is theirs here. Where iCloud
            // has already taken this phone's word it stays: nothing this app does writes another user over it.
            guard known == nil else { return false }
            claims.noteJoined(theirs, as: local.recordName, in: zone.zoneName)
            guard let claim = claims.unconfirmed(for: local.id) else { return false }
            let standsElsewhere = metadata.zonesHoldingCopy(of: local.recordName).contains { other in
                other != zone.zoneName && !isSomeoneElses(local, in: other)
            }
            try ClaimHandBack(tracker: tracker)
                .handBack(local, claim: claim, to: theirs, in: zone.zoneName, standsElsewhere: standsElsewhere)
            return false
        }
        // The copy does not say who joined as the name: an older one, or one a phone that had not heard
        // saved since. In a group other people are in it is saved again from here, after that copy, unless
        // the name is somebody else's there.
        guard isSharedWithOthers(zone.zoneName), known == nil || known == mine else { return false }
        if copy.modifiedAt > local.modifiedAt {
            local.modifiedAt = copy.modifiedAt.addingTimeInterval(0.002)
        }
        local.isDirty = true
        local.pendingOperation = .delete
        try tracker.save()
        return true
    }

    /// Someone who joined as a name and had none of their own is called by it from now on. It waited until
    /// the name was theirs for certain: in `zone`, where the group's iCloud has just taken this phone's
    /// word, or with nil once nothing about the claim is left to settle. Had the name gone to someone
    /// else there, the hand-back would have dropped the wish. Their profile goes out as any rename does,
    /// and `onNameTaken` tells the app, which keeps it as the name they chose on this device.
    func takeWantedName(of placeholder: UUID, confirmedIn zone: String?) throws {
        let claims = tracker.claimedPlaceholders
        guard let claim = claims.unconfirmed(for: placeholder), let wanted = claim.wanted,
              zone == nil || zone == wanted.zone else { return }
        claims.dropNameWanted(for: placeholder)
        // a name they chose themselves in the meantime stays
        guard let me = try PersonRecord.find(recordName: claim.claimant.uuidString, in: tracker.context),
              me.deletedAt == nil, me.name == wanted.earlier else { return }
        if me.name != wanted.name {
            me.name = wanted.name
            tracker.recordEdit(me)
            try tracker.save()
        }
        onNameTaken?(wanted.name)
    }

    /// True in a group where another iCloud user joined as a name that was taken over on this device.
    func isSomeoneElses(_ person: PersonRecord, in zone: String) -> Bool {
        guard let user = tracker.claimedPlaceholders.joined(as: person.recordName)[zone] else { return false }
        return user != person.claimedByCloudUserID
    }

    /// Takes a name off this device once nothing names it any more, when an iCloud user joined as it on
    /// another phone. Brings one back that a group lists or a record names after all: a fetch can hand over
    /// the name before the group, and someone who had not heard can still add an expense for the name.
    /// Nothing is sent either way: the phone that took the name over says what changed.
    ///
    /// A copy that went from a group is no reason to let a name go. That is also what it looks like when
    /// whoever shared the group deletes a friend, and the name here is this person's own, with any phone or
    /// email they typed for it.
    func settleTakenNames() throws {
        let context = tracker.context
        let kind = PersonKind.placeholder.rawValue
        let groups = try context.fetch(FetchDescriptor<GroupRecord>(predicate: #Predicate { $0.deletedAt == nil }))
        // Who joined as a name is remembered for each group, also once the group has gone from this device:
        // a group iCloud lost is sent again and has to say the same. But only a group that is still here is
        // a reason to let a name go. One that was left or deleted says nothing about the name's other groups.
        let live = Set(groups.compactMap(\.zoneName))
        let joined = tracker.claimedPlaceholders.joinedByName.filter { $0.value.keys.contains(where: live.contains) }
        let sweptBefore = metadata.sweptNames ?? []
        // someone joined as these somewhere, or this device let them go
        let names = try context.fetch(FetchDescriptor<PersonRecord>(predicate: #Predicate { $0.kindRaw == kind }))
            .filter { $0.claimedByCloudUserID != nil || joined[$0.recordName] != nil || sweptBefore.contains($0.recordName) }
        var changed = false
        for person in names where settleWhoJoined(as: person) { changed = true }
        let claimedHere = tracker.claimedPlaceholders.all
        let listed = Set(groups.flatMap(\.memberIDs))
        let leaving = names.filter { person in
            // a name being deleted here already goes its own way
            person.deletedAt == nil && person.pendingOperation != .delete && claimedHere[person.id] == nil
                && !listed.contains(person.id) && (person.claimedByCloudUserID != nil || joined[person.recordName] != nil)
        }
        // Only a name this device let go by itself comes back here. A friend the person deleted comes back
        // when a group that lists them arrives (`bringBackDeletedPeople`).
        var swept = sweptBefore.filter { name in names.contains { $0.recordName == name && $0.deletedAt != nil } }
        let returning = names.filter { person in
            person.deletedAt != nil && swept.contains(person.recordName) && !person.isDirty && claimedHere[person.id] == nil
        }
        // one question for both: a name leaves when no group lists it and no record names it, and comes
        // back as soon as either does
        let named = try namedByRecords(Set((leaving + returning).map(\.recordName)), groups: groups)
        var gone: Set<String> = []
        for person in leaving where !named.contains(person.recordName) {
            person.deletedAt = tracker.now()
            person.isDirty = false
            person.pendingOperation = nil
            gone.insert(person.recordName)
        }
        var cameBack = false
        for person in returning where listed.contains(person.id) || named.contains(person.recordName) {
            person.deletedAt = nil
            swept.remove(person.recordName)
            cameBack = true
        }
        if !gone.isEmpty || cameBack || changed { try tracker.save() }
        swept.formUnion(gone)
        guard swept != sweptBefore || !gone.isEmpty else { return }
        updateMetadata { metadata in
            metadata.sweptNames = swept.isEmpty ? nil : swept
            metadata.personQueue = metadata.personQueue.filter { !gone.contains($0.recordName) }
        }
    }

    /// Which of these people an expense, a payment, a repeating expense or picked items still name, in a
    /// group still on this device. Their balance would be left with nobody if the name went.
    private func namedByRecords(_ people: Set<String>, groups: [GroupRecord]) throws -> Set<String> {
        guard !people.isEmpty else { return [] }
        let context = tracker.context
        let live = Set(groups.compactMap(\.zoneName))
        var named: Set<String> = []
        func look(_ records: [any SyncTracked]) {
            for record in records where named.count < people.count {
                guard let zone = record.zoneName, live.contains(zone) else { continue }
                named.formUnion(record.syncFields.referencedUUIDs.intersection(people))
            }
        }
        // a deleted expense and an undone payment count too: both can be put back
        look(try context.fetch(FetchDescriptor<ExpenseRecord>()))
        look(try context.fetch(FetchDescriptor<PaymentRecord>()))
        look(try context.fetch(FetchDescriptor<RecurringExpenseRecord>(predicate: #Predicate { $0.deletedAt == nil })))
        look(try context.fetch(FetchDescriptor<ItemClaimRecord>(predicate: #Predicate { $0.deletedAt == nil })))
        return named
    }
}
