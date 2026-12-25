import Foundation
import SpltCore
import SwiftData

/// A claim rewrites the records this device has at that moment. An expense or payment a friend added
/// offline can still name the placeholder when it arrives later, which would leave part of the
/// balance with a person nobody can settle with. The device that made the claim moves such records
/// over with the same rewrite and saves them, so other phones only receive ordinary edits.
///
/// It only ever replaces a claimed placeholder with the person who claimed it, so a record is
/// rewritten at most once and nothing is sent back that names the placeholder again. A record in a group
/// where someone else joined as the placeholder is left for their phone to move.
@MainActor
struct ClaimFollowUp {
    let tracker: ChangeTracker

    /// Rewrites the records that still name a placeholder claimed here and returns how many changed.
    /// One where the placeholder and the person who claimed it both hold an amount is left as it
    /// is, as the claim itself would refuse it, and its expense or payment says so.
    @discardableResult
    func rewrite(_ records: [any SyncTracked]) throws -> Int {
        let claims = tracker.claimedPlaceholders.all
        guard !claims.isEmpty else { return 0 }
        let rewriter = ReferenceRewriter(tracker: tracker)
        var count = 0
        for record in records where record.recordType != .person {
            let named = record.syncFields.referencedUUIDs.compactMap(UUID.init(uuidString:)).filter { claims[$0] != nil }
            for placeholder in named.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard let person = ClaimedPlaceholders.resolve(placeholder, in: claims),
                      try !isSomeoneElses(placeholder, than: person, in: record.zoneName) else { continue }
                let rewrite = try rewriter.rewriteNoting(from: placeholder, to: person, in: [record])
                switch rewrite.result {
                case .rewritten(let changed):
                    count += changed
                    // a claim iCloud has yet to confirm may still have to give this record back too
                    let claims = tracker.claimedPlaceholders
                    if var claim = claims.unconfirmed(for: placeholder), claim.claimant == person, !rewrite.moved.isEmpty {
                        claim.moved = rewrite.moved
                        claims.noteUnconfirmed(claim, for: placeholder)
                    }
                case .blocked:
                    noteBlocked(record)
                }
            }
        }
        return count
    }

    /// Rewrites what arrived in a fetch, found by the payloads that were applied.
    @discardableResult
    func rewrite(arrived payloads: [SyncPayload]) throws -> Int {
        guard !tracker.claimedPlaceholders.isEmpty else { return 0 }
        var records: [any SyncTracked] = []
        for payload in payloads where payload.recordType != .person {
            if let record = try payload.recordType.modelType.find(recordName: payload.recordName, in: tracker.context) {
                records.append(record)
            }
        }
        return try rewrite(records)
    }

    private func isSomeoneElses(_ placeholder: UUID, than person: UUID, in zone: String?) throws -> Bool {
        guard let zone, let user = tracker.claimedPlaceholders.joined(as: placeholder.uuidString)[zone] else { return false }
        if CloudIdentity.personID(forUserRecordName: user).rawValue == person { return false }
        return try PersonRecord.find(recordName: person.uuidString, in: tracker.context)?.claimedByCloudUserID != user
    }

    private func noteBlocked(_ record: any SyncTracked) {
        let notes = tracker.conflictNotes
        let date = tracker.now()
        if let expense = record as? ExpenseRecord {
            notes.record(.init(kind: .claimBlocked, title: expense.title, editor: nil, date: date), for: ExpenseID(rawValue: expense.id))
        } else if let payment = record as? PaymentRecord {
            notes.record(.init(kind: .claimBlocked, title: "", editor: nil, date: date), for: PaymentID(rawValue: payment.id))
        }
    }
}
