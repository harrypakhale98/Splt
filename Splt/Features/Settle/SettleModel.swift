import Foundation
import Observation
import SwiftUI
import SpltCore

/// The state behind the settle up sheet: what is being paid, by whom, and the payments it will write.
@MainActor
@Observable
final class SettleModel {
    enum AmountMode: Hashable, Sendable {
        case full
        case partial
    }

    enum AmountIssue: Equatable, Sendable {
        case empty
        case invalid
        case notPositive
        case exceedsBalance(Money)
    }

    let route: SettleRoute
    /// What is owed now. It starts as the route's debts and follows the group while the sheet is open,
    /// so a payment that syncs in from someone else's phone is not recorded twice.
    private(set) var debts: [Debt]
    /// True once the balance moved while the sheet was open, so the sheet can say so.
    private(set) var balanceChanged = false
    /// True when the one debt here is gone but isn't paid: it runs the other way now, or simplifying moved it
    /// to someone else. The sheet then never says it is settled.
    private(set) var debtMoved = false
    var amountMode: AmountMode = .full {
        didSet { if amountMode == .partial, amountText.isEmpty { amountText = fullAmount?.plainString(locale: locale) ?? "" } }
    }
    var amountText = ""
    /// Flips who paid whom when there is a single debt.
    var isReversed = false
    var date: Date
    var note = ""
    var method: SettleMethod {
        didSet { defaults.set(method.rawValue, forKey: Self.methodKey) }
    }
    private(set) var receipt: SettleReceipt?
    var errorMessage: String?
    /// Set once a payment app or its website was opened from here, so the payment made there isn't forgotten.
    var wentToPay = false

    private(set) var me: Person?
    private(set) var peopleByID: [PersonID: Person] = [:]
    /// The group's members, so everyone keeps their color within this group.
    private(set) var memberIDs: [PersonID] = []

    static let methodKey = "settle.lastMethod"

    @ObservationIgnored private let payments: any PaymentRepository
    @ObservationIgnored private let groups: any GroupRepository
    @ObservationIgnored private var observer: ContainerChangeObserver?
    /// Set while this sheet writes, since a save tells observers at once and its own payment is not news.
    @ObservationIgnored private var isWriting = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let locale: Locale
    /// The date the sheet opened with, to tell a picked one from it.
    @ObservationIgnored private let openedOn: Date

    init(
        route: SettleRoute,
        services: DataServices,
        now: Date = Date(),
        defaults: UserDefaults = .standard,
        locale: Locale = .current
    ) {
        self.route = route
        self.debts = route.debts
        self.payments = services.payments
        self.groups = services.groups
        self.defaults = defaults
        self.locale = locale
        self.date = now
        self.openedOn = now
        self.method = defaults.string(forKey: Self.methodKey).flatMap(SettleMethod.init(rawValue:)) ?? .cash
        me = try? services.people.me()
        peopleByID = Dictionary(
            ((try? services.people.allPeople()) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        memberIDs = (try? services.groups.group(id: route.groupID))?.memberIDs ?? []
        observer = ContainerChangeObserver(container: services.container, watching: WatchedRecords.balances) { [weak self] in self?.followBalances() }
    }

    /// Reads the group again after any save. A single debt keeps its pair and currency at the new amount, or goes
    /// when it was paid elsewhere; several debts become the group's current ones that you are in, never
    /// ones between others.
    func followBalances() {
        guard receipt == nil, !isWriting, let balances = try? groups.balances(for: route.groupID) else { return }
        let current = balances.suggestedSettlements
        // looked up from the debt the sheet opened with, so one that went and came back, as when a payment is
        // undone or changes arrive one by one, is found again
        let updated = isBatch ? current.filter { debt in me.map { debt.involves($0.id) } ?? false } : route.debts.compactMap { debt in
            current.first {
                $0.debtor == debt.debtor && $0.creditor == debt.creditor && $0.amount.currencyCode == debt.amount.currencyCode
            }
        }
        let moved = updated.isEmpty && !isBatch && route.debts.contains { debt in
            current.contains { Self.isLeft($0, of: debt, simplified: balances.simplifiesDebts) }
        }
        guard updated != debts || moved != debtMoved else { return }
        debts = updated
        debtMoved = moved
        balanceChanged = true
        // a payment the other way may be more than the debt, as an advance, so only the usual way is capped
        if amountMode == .partial, !isReversed, let full = fullAmount, let typed = amount, typed.minorUnits > full.minorUnits {
            amountText = full.plainString(locale: locale)
        }
    }

    /// Whether `other` shows that `debt`, which is gone, may not be paid. Simplified debts move from person to
    /// person, so there anything whoever owed it still owes counts, even one they already owed, and the sheet only
    /// says the balance changed. Otherwise only what is between the same two people counts.
    private static func isLeft(_ other: Debt, of debt: Debt, simplified: Bool) -> Bool {
        guard other.amount.currencyCode == debt.amount.currencyCode, other.involves(debt.debtor) else { return false }
        return simplified || other.involves(debt.creditor)
    }

    /// Whether closing the sheet would lose something: an amount, direction, day or note set here, or a payment
    /// started in another app and not recorded yet. Nothing once it is recorded, or when nothing is left to record.
    var hasUnsavedWork: Bool {
        guard receipt == nil, !debts.isEmpty else { return false }
        return amountMode == .partial || isReversed || wentToPay
            || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !Calendar.current.isDate(date, inSameDayAs: openedOn)
    }

    // MARK: What is being paid

    /// True for every debt you have in a group at once.
    var isBatch: Bool { route.debts.count > 1 }

    /// The debt being edited when there is exactly one.
    var singleDebt: Debt? { isBatch ? nil : debts.first }

    var fullAmount: Money? { singleDebt?.amount }

    var payer: PersonID? {
        guard let debt = singleDebt else { return nil }
        return isReversed ? debt.creditor : debt.debtor
    }

    var receiver: PersonID? {
        guard let debt = singleDebt else { return nil }
        return isReversed ? debt.debtor : debt.creditor
    }

    /// The amount that will be recorded for a single debt, nil while the text is not a valid amount.
    var amount: Money? {
        guard let debt = singleDebt else { return nil }
        switch amountMode {
        case .full:
            return debt.amount
        case .partial:
            guard let parsed = try? MoneyParser.parse(
                amountText, currencyCode: debt.amount.currencyCode, locale: locale, allowNegative: false
            ), parsed.isPositive else { return nil }
            return parsed
        }
    }

    var amountIssue: AmountIssue? {
        guard let debt = singleDebt, amountMode == .partial else { return nil }
        if amountText.trimmingCharacters(in: .whitespaces).isEmpty { return .empty }
        guard let parsed = try? MoneyParser.parse(
            amountText, currencyCode: debt.amount.currencyCode, locale: locale, allowNegative: false
        ) else { return .invalid }
        if !parsed.isPositive { return .notPositive }
        if !isReversed, parsed.minorUnits > debt.amount.minorUnits { return .exceedsBalance(debt.amount) }
        return nil
    }

    /// What is left of the debt after a partial payment.
    var remaining: Money? {
        guard let amount, let full = fullAmount, !isReversed, amount.minorUnits < full.minorUnits else { return nil }
        return Money(minorUnits: full.minorUnits - amount.minorUnits, currencyCode: full.currencyCode)
    }

    /// The line under the amount once it is recorded. A payment the other way adds to the debt, so it has none.
    var outcomeNote: String? {
        guard !isReversed else { return nil }
        return remaining == nil ? String(localized: "Settled up") : String(localized: "still owed")
    }

    // MARK: Share of the debt

    /// The step of the stepper and the drag: a whole unit of the currency, a tenth of one for small
    /// debts, or the smallest unit when the debt is no bigger than that tenth.
    var step: Int64 {
        guard let full = fullAmount else { return 1 }
        let one = Int64(pow(10, Double(full.exponent)))
        if full.minorUnits >= 10 * one { return one }
        let tenth = max(one / 10, 1)
        return full.minorUnits > tenth ? tenth : 1
    }

    /// How much of the debt is being paid, from 0 to 1. A payment above the debt counts as all of it.
    var fraction: Double {
        guard let amount, let full = fullAmount, full.minorUnits > 0 else { return 1 }
        return min(Double(amount.minorUnits) / Double(full.minorUnits), 1)
    }

    /// Pays this share of the debt, rounded to the step. Everything above 98 percent means all of it.
    func setFraction(_ value: Double) {
        // NaN passes through the clamp below and would crash as an Int64
        guard let full = fullAmount, !value.isNaN else { return }
        // The other way there is no share of the debt to pick, only an amount to type.
        guard !isReversed else {
            amountMode = .partial
            return
        }
        let clamped = min(max(value, 0), 1)
        if clamped >= 0.98 {
            amountMode = .full
            return
        }
        let raw = Int64((Double(full.minorUnits) * clamped).rounded())
        let units = max((raw / step) * step, step)
        setPartial(units)
    }

    /// Moves the amount by whole steps, for the stepper and for VoiceOver. Never below one step.
    /// A field with no amount in it counts from zero, so the buttons still work once it is cleared.
    func nudge(by steps: Int) {
        guard let full = fullAmount else { return }
        let (moved, overflow) = (amount?.minorUnits ?? 0).addingReportingOverflow(Int64(steps) * step)
        let units = max(overflow ? Int64.max : moved, step)
        if !isReversed, units >= full.minorUnits {
            amountMode = .full
            return
        }
        setPartial(units)
    }

    private func setPartial(_ units: Int64) {
        guard let full = fullAmount else { return }
        amountMode = .partial
        amountText = Money(minorUnits: units, currencyCode: full.currencyCode).plainString(locale: locale)
    }

    var totals: [Money] {
        if let amount { return [amount] }
        return MoneyTotals.sum(debts.map(\.amount))
    }

    /// What several payments bring you or cost you in one currency.
    struct DirectionTotal: Identifiable, Hashable, Sendable {
        var isIncoming: Bool
        var amount: Money

        var id: String { "\(isIncoming ? "in" : "out")-\(amount.currencyCode)" }

        var title: String { isIncoming ? String(localized: "You get") : String(localized: "You pay") }

        /// The amount with its direction in words, for VoiceOver: "You get, $45.00".
        func spoken(locale: Locale) -> String {
            "\(title), \(MoneyFormatting.magnitudeString(amount, locale: locale))"
        }
    }

    /// Both sides of several payments, one line per side and currency, never added or netted together. The
    /// line worth most leads, and "You get" wins a tie. Empty when the payments all go one way, which
    /// `totals` covers.
    func directionTotals(unitValues: [String: Double] = [:]) -> [DirectionTotal] {
        guard isBatch, let me else { return [] }
        let incoming = MoneyTotals.sum(debts.filter { $0.creditor == me.id }.map(\.amount))
        let outgoing = MoneyTotals.sum(debts.filter { $0.debtor == me.id }.map(\.amount))
        guard !incoming.isEmpty, !outgoing.isEmpty else { return [] }
        let lines = incoming.map { DirectionTotal(isIncoming: true, amount: $0) }
            + outgoing.map { DirectionTotal(isIncoming: false, amount: $0) }
        let weight = NetPosition.weigher(for: lines.map(\.amount), unitValues: unitValues)
        return lines.sorted { lhs, rhs in
            let left = weight(lhs.amount), right = weight(rhs.amount)
            if left != right { return left > right }
            if lhs.isIncoming != rhs.isIncoming { return lhs.isIncoming }
            return lhs.amount.currencyCode < rhs.amount.currencyCode
        }
    }

    var canRecord: Bool {
        receipt == nil && !debts.isEmpty && (isBatch || (amount != nil && amountIssue == nil))
    }

    // MARK: Names

    func name(of id: PersonID) -> String {
        if id == me?.id { return String(localized: "You") }
        return peopleByID[id]?.name ?? String(localized: "Someone")
    }

    /// "You pay Sam", "Sam pays you" or "Sam pays Priya".
    func sentence(payer: PersonID, receiver: PersonID) -> String {
        let to = name(of: receiver)
        let from = name(of: payer)
        if payer == me?.id { return String(localized: "You pay \(to)") }
        if receiver == me?.id { return String(localized: "\(from) pays you") }
        return String(localized: "\(from) pays \(to)")
    }

    /// The people of the payment with the colors they carry, payer first. Several debts list everyone involved.
    var participants: [SettleParticipant] {
        var ordered: [PersonID] = []
        if let payer, let receiver {
            ordered = [payer, receiver]
        } else {
            for debt in debts {
                for id in [debt.debtor, debt.creditor] where !ordered.contains(id) { ordered.append(id) }
            }
        }
        return ordered.map {
            SettleParticipant(
                id: $0, name: name(of: $0), color: PersonPalette.color(for: $0, in: memberIDs), avatarName: peopleByID[$0]?.name
            )
        }
    }

    var headline: String {
        // with everything paid elsewhere nothing is left to say who pays whom, so it stays as it was opened
        let debts = debts.isEmpty ? route.debts : debts
        if !isBatch, let debt = debts.first {
            return isReversed
                ? sentence(payer: debt.creditor, receiver: debt.debtor)
                : sentence(payer: debt.debtor, receiver: debt.creditor)
        }
        if let me, debts.allSatisfy({ $0.creditor == me.id }) { return String(localized: "Payments to you") }
        if let me, debts.allSatisfy({ $0.debtor == me.id }) { return String(localized: "Payments from you") }
        return String(localized: "Payments to and from you")
    }

    // MARK: Pay with

    /// The address that the "Pay with" button opens. Only when you are the one paying, and never for an
    /// amount this sheet won't record.
    var payWithURL: URL? {
        guard method.supportsPayWith, amountIssue == nil, let amount, let payer, payer == me?.id, let receiver else { return nil }
        return method.paymentURL(
            amount: amount, note: note, recipient: peopleByID[receiver]?.contactHint
        )
    }

    // MARK: Recording

    func makePayments() -> [Payment] {
        let text = SettleNote.compose(method: method, text: note)
        if singleDebt != nil, let amount, let payer, let receiver {
            return [Payment(groupID: route.groupID, payer: payer, receiver: receiver, amount: amount, date: date, note: text)]
        }
        return debts.map {
            Payment(groupID: route.groupID, payer: $0.debtor, receiver: $0.creditor, amount: $0.amount, date: date, note: text)
        }
    }

    /// Writes the payments. Returns the receipt, or nil after setting `errorMessage`.
    @discardableResult
    func record() -> SettleReceipt? {
        guard canRecord else { return nil }
        isWriting = true
        defer { isWriting = false }
        let planned = makePayments()
        var saved: [Payment] = []
        do {
            for payment in planned {
                try payments.record(payment)
                saved.append(payment)
            }
        } catch {
            for payment in saved { try? payments.undo(id: payment.id) }
            errorMessage = SettleErrorMessage.text(for: error)
            return nil
        }
        let made = SettleReceipt(
            paymentIDs: saved.map(\.id), message: message(for: saved), total: MoneyTotals.sum(saved.map(\.amount))
        )
        receipt = made
        errorMessage = nil
        return made
    }

    private func message(for saved: [Payment]) -> String {
        if saved.count == 1, let payment = saved.first {
            let amount = MoneyFormatting.magnitudeString(payment.amount, locale: locale)
            let to = name(of: payment.receiver), from = name(of: payment.payer)
            if payment.payer == me?.id { return String(localized: "You paid \(to) \(amount)") }
            if payment.receiver == me?.id { return String(localized: "\(from) paid you \(amount)") }
            return String(localized: "\(from) paid \(to) \(amount)")
        }
        return String(localized: "Recorded \(saved.count) payments")
    }
}

enum SettleErrorMessage {
    static func text(for error: any Error) -> String {
        if let error = error as? DataError {
            switch error {
            case .invalidPayment: return String(localized: "That payment isn't valid. Check the amount and who is paying.")
            case .notFound, .missingGroup: return String(localized: "That group is no longer available.")
            case .personInUse: return String(localized: "You still share something with this person, so they can't be deleted.")
            default: break
            }
        }
        return String(localized: "Something went wrong. Try again.")
    }
}
