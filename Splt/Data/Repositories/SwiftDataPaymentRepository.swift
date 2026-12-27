import Foundation
import SpltCore
import SwiftData

@MainActor
final class SwiftDataPaymentRepository: PaymentRepository {
    private let env: RepositoryContext

    init(_ env: RepositoryContext) {
        self.env = env
    }

    func payments(in group: GroupID, includeDeleted: Bool) throws -> [Payment] {
        try env.payments(inGroup: group, includeDeleted: includeDeleted)
    }

    func payments(between one: PersonID, and other: PersonID) throws -> [Payment] {
        let one = one.rawValue, other = other.rawValue
        let descriptor = FetchDescriptor<PaymentRecord>(
            predicate: #Predicate {
                ($0.payerID == one && $0.receiverID == other) || ($0.payerID == other && $0.receiverID == one)
            },
            sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)]
        )
        return try env.context.fetch(descriptor).map(Payment.init)
    }

    func payment(id: PaymentID) throws -> Payment? {
        try env.paymentRecord(id).map(Payment.init)
    }

    func payments(ids: Set<PaymentID>) throws -> [Payment] {
        guard !ids.isEmpty else { return [] }
        let raw = ids.map(\.rawValue)
        let descriptor = FetchDescriptor<PaymentRecord>(predicate: #Predicate { raw.contains($0.id) })
        return try env.context.fetch(descriptor).map(Payment.init)
    }

    func record(_ payment: Payment) throws {
        try insert(payment)
        try env.save()
    }

    /// Stores many payments without saving or logging, after checking them all with a few queries.
    func insertBatch(_ payments: [Payment]) throws {
        let payments = payments.map(Self.fitted)
        var knownGroups = Set<GroupID>()
        var seen = Set<PaymentID>()
        for payment in payments {
            guard let groupID = payment.groupID else { throw DataError.missingGroup }
            if knownGroups.insert(groupID).inserted, try env.groupRecord(groupID) == nil {
                throw DataError.notFound("group \(groupID)")
            }
            do {
                try payment.validate()
            } catch let error as PaymentError {
                throw DataError.invalidPayment(error)
            }
            guard seen.insert(payment.id).inserted else { throw DataError.alreadyExists("payment \(payment.id)") }
        }
        let existing = try env.existingPaymentIDs(among: payments.map(\.id.rawValue))
        if let clash = payments.first(where: { existing.contains($0.id.rawValue) }) {
            throw DataError.alreadyExists("payment \(clash.id)")
        }
        let created = env.now()
        for payment in payments {
            let record = PaymentRecord(payment, createdAt: created)
            env.context.insert(record)
            env.tracker.recordEdit(record)
        }
    }

    @discardableResult
    func settle(_ debt: Debt, in group: GroupID, date: Date, note: String) throws -> Payment {
        let payment = Payment(settling: debt, groupID: group, date: date, note: note)
        try record(payment)
        return payment
    }

    func undo(id: PaymentID) throws {
        guard let record = try env.paymentRecord(id) else { throw DataError.notFound("payment \(id)") }
        guard record.deletedAt == nil else { return }
        env.tracker.softDelete(record)
        try env.log(.paymentUndone(Self.reference(Payment(record))), groupID: Payment(record).groupID)
        try env.save()
    }

    func restore(id: PaymentID) throws {
        guard let record = try env.paymentRecord(id) else { throw DataError.notFound("payment \(id)") }
        guard record.deletedAt != nil else { return }
        env.tracker.restore(record)
        try env.log(.paymentRecorded(Self.reference(Payment(record))), groupID: Payment(record).groupID)
        try env.save()
    }

    /// Stores a payment without saving. Importers pass `logsActivity: false`.
    func insert(_ payment: Payment, logsActivity: Bool = true) throws {
        let payment = Self.fitted(payment)
        guard let groupID = payment.groupID else { throw DataError.missingGroup }
        guard try env.groupRecord(groupID) != nil else { throw DataError.notFound("group \(groupID)") }
        do {
            try payment.validate()
        } catch let error as PaymentError {
            throw DataError.invalidPayment(error)
        }
        guard try env.paymentRecord(payment.id) == nil else { throw DataError.alreadyExists("payment \(payment.id)") }
        let record = PaymentRecord(payment, createdAt: env.now())
        env.context.insert(record)
        env.tracker.recordEdit(record)
        if logsActivity {
            try env.log(.paymentRecorded(Self.reference(payment)), groupID: groupID)
        }
    }

    private static func fitted(_ payment: Payment) -> Payment {
        var payment = payment
        payment.note = payment.note.limited(to: RecordLimits.text)
        return payment
    }

    private static func reference(_ payment: Payment) -> PaymentReference {
        PaymentReference(id: payment.id, payer: payment.payer, receiver: payment.receiver, amount: payment.amount)
    }
}
