import Foundation
import SpltCore

/// A payment caught from Wallet, a bank text or a screenshot, waiting for you to split it or keep it.
/// It stays on this iPhone and never syncs. Only the expense made from it does.
struct PendingPayment: Codable, Hashable, Sendable, Identifiable {
    enum Source: String, Codable, Sendable {
        case wallet
        case text
        case screenshot

        /// Added by hand from the share sheet, often days after paying. Wallet and bank texts are caught as you pay.
        var isByHand: Bool { self == .screenshot }
    }

    enum Status: String, Codable, Sendable {
        case pending
        /// You said it was yours alone.
        case dismissed
        case split
    }

    var id: UUID
    var merchant: String
    var amount: Money
    /// When it was paid. Midday on the day when only the day is known.
    var date: Date
    /// False when only the day it was paid is known, so nothing shows its midday as a time. Nil when the time is
    /// known, and in a file saved before this was kept. Older builds skip the field when they read the file.
    var hasTime: Bool?
    /// When it came into To Split. Nil in a file saved before this was kept, where it counts from `date`.
    /// Older builds skip the field when they read the file, so the file stays readable both ways.
    var caughtAt: Date?
    /// Where it came from last: sharing a payment caught as you pay makes it one added by hand.
    var source: Source
    /// Where it was first caught, kept once sharing it again changes `source`, so the same payment shared
    /// again still matches. Nil until then, and in a file saved before this was kept, where it is `source`.
    /// Older builds skip the field when they read the file.
    var firstSource: Source?
    var status: Status = .pending
    var resolvedAt: Date?
    /// The expense made from it, once split. A split taken back by Undo keeps it, through a Mine or a share
    /// after that too, so if that expense is restored the payment counts as split, never split twice.
    var expenseID: UUID?
    /// The category worked out from the merchant on this iPhone when it was caught. Nil until then.
    var category: ExpenseCategory?
    /// False when it was caught without a name, so `merchant` is only the stand-in. Kept because the stand-in is
    /// saved in the language Splt spoke then. Nil for one with a name, and in a file saved before this was kept.
    var hasName: Bool?
    /// Whether marking it Mine counted toward muting its merchant, so putting it back takes away only what it
    /// taught. Nil until it is marked Mine, and in a file saved before this was kept, where it counted.
    var mineCounted: Bool?

    var merchantKey: String { MerchantKey.make(merchant) }

    var isTimeKnown: Bool { hasTime != false }

    /// Where it was first caught, which tells the same payment caught again from two payments.
    var caughtFrom: Source { firstSource ?? source }

    /// When it came in, never before it was paid. A waiting payment is forgotten 90 days after this.
    var arrivedAt: Date { max(caughtAt ?? date, date) }

    /// Where its week of being asked about starts. One added by hand starts when it was added, so a payment
    /// from last week shared today still waits in To Split. One caught as you pay starts when it was paid.
    var agesFrom: Date { source.isByHand ? arrivedAt : date }

    /// True when nobody knows who was paid. Such payments have nothing in common but the stand-in name, so they
    /// teach Splt nothing: no muting, no group or category to remember, and no bill that comes back.
    var isUnnamed: Bool { hasName == false || Self.isUnnamed(merchant) }

    /// Whether a name says nothing about who was paid: it is empty, or the stand-in.
    static func isUnnamed(_ merchant: String) -> Bool {
        merchant.allSatisfy(\.isWhitespace) || standInKeys.contains(MerchantKey.make(merchant))
    }

    /// The stand-in's merchant key, as saved before `hasName` was. Every version so far has only spoken English,
    /// so the English name finds them all, whatever language the phone is in now.
    static let standInKeys: Set<String> = [MerchantKey.make("Card Payment"), MerchantKey.make(String(localized: "Card Payment"))]
}

extension PendingPayment {
    /// Fields with a default may be missing, so a file from an older or newer build still reads.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        merchant = try container.decode(String.self, forKey: .merchant)
        amount = try container.decode(Money.self, forKey: .amount)
        date = try container.decode(Date.self, forKey: .date)
        hasTime = try? container.decodeIfPresent(Bool.self, forKey: .hasTime)
        caughtAt = try? container.decodeIfPresent(Date.self, forKey: .caughtAt)
        source = (try? container.decode(Source.self, forKey: .source)) ?? .wallet
        firstSource = try? container.decodeIfPresent(Source.self, forKey: .firstSource)
        status = (try? container.decode(Status.self, forKey: .status)) ?? .pending
        resolvedAt = try? container.decodeIfPresent(Date.self, forKey: .resolvedAt)
        expenseID = try? container.decodeIfPresent(UUID.self, forKey: .expenseID)
        category = try? container.decodeIfPresent(ExpenseCategory.self, forKey: .category)
        hasName = try? container.decodeIfPresent(Bool.self, forKey: .hasName)
        mineCounted = try? container.decodeIfPresent(Bool.self, forKey: .mineCounted)
    }
}

/// What Splt remembers about a merchant, by `MerchantKey`: where you split it last and whether to stay quiet about it.
struct MerchantMemory: Codable, Hashable, Sendable {
    var groupID: UUID?
    var category: ExpenseCategory?
    var splitCount = 0
    var dismissCount = 0
    var isMuted = false {
        didSet { if !isMuted { name = nil } }
    }
    /// The shop as it is written, for the Muted list, since its key drops capitals, digits and punctuation. Kept only
    /// while it is muted. Nil for one muted before this was kept.
    var name: String?
}

extension MerchantMemory {
    /// Takes back one change from `before` to `after`, keeping what was learned since: a count goes down by what
    /// the change added, and a value the change set goes back only while it still holds what the change set.
    mutating func takeBack(from before: MerchantMemory, to after: MerchantMemory) {
        // a split since then set the group, category and mute its own way, and reset the Mine count again
        let splitSince = splitCount > after.splitCount
        splitCount = max(0, splitCount - max(0, after.splitCount - before.splitCount))
        if after.dismissCount >= before.dismissCount {
            dismissCount = max(0, dismissCount - (after.dismissCount - before.dismissCount))
        } else if !splitSince, dismissCount == after.dismissCount {
            // the change reset it, as a split resets the Mine count
            dismissCount = before.dismissCount
        }
        guard !splitSince else { return }
        if isMuted == after.isMuted {
            isMuted = before.isMuted
            name = before.name
        }
        if groupID == after.groupID { groupID = before.groupID }
        if category == after.category { category = before.category }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        groupID = try? container.decodeIfPresent(UUID.self, forKey: .groupID)
        category = try? container.decodeIfPresent(ExpenseCategory.self, forKey: .category)
        splitCount = (try? container.decodeIfPresent(Int.self, forKey: .splitCount)) ?? 0
        dismissCount = (try? container.decodeIfPresent(Int.self, forKey: .dismissCount)) ?? 0
        isMuted = (try? container.decodeIfPresent(Bool.self, forKey: .isMuted)) ?? false
        name = try? container.decodeIfPresent(String.self, forKey: .name)
    }
}

/// Everything in the inbox file.
struct PaymentInboxState: Codable, Hashable, Sendable {
    var payments: [PendingPayment] = []
    var merchants: [String: MerchantMemory] = [:]
    /// When the last payment came in from Wallet, so setup can say it works.
    var lastWalletCaptureAt: Date?

    init() {}

    /// Reads what it can: one payment or merchant that won't decode is left out, not the whole inbox.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rows = (try? container.decodeIfPresent([Lossy<PendingPayment>].self, forKey: .payments)) ?? []
        payments = rows.compactMap(\.value)
        let memories = (try? container.decodeIfPresent([String: Lossy<MerchantMemory>].self, forKey: .merchants)) ?? [:]
        merchants = memories.compactMapValues(\.value)
        // what older builds learned about every payment without a name at once, such as muting them all
        for key in PendingPayment.standInKeys { merchants[key] = nil }
        lastWalletCaptureAt = try? container.decodeIfPresent(Date.self, forKey: .lastWalletCaptureAt)
    }

    private enum CodingKeys: String, CodingKey {
        case payments, merchants, lastWalletCaptureAt
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    /// The same capture delivered twice, such as a Wallet automation that runs again.
    static let retryWindow: TimeInterval = 10
    /// Wallet, a bank text and a screenshot of one payment arrive within this of each other.
    static let otherSourceWindow: TimeInterval = 600
    static let keepResolvedFor: TimeInterval = 30 * 86_400
    static let keepPendingFor: TimeInterval = 90 * 86_400
    static let mostKept = 500

    /// Waiting payments, newest first.
    var pending: [PendingPayment] {
        payments.filter { $0.status == .pending }.sorted { $0.date > $1.date }
    }

    func payment(id: UUID) -> PendingPayment? {
        payments.first { $0.id == id }
    }

    /// Payments marked Mine in the last 30 days, newest first, each of which can be put back.
    func markedMine(at now: Date) -> [PendingPayment] {
        payments
            .filter { $0.status == .dismissed && now.timeIntervalSince($0.resolvedAt ?? $0.date) <= Self.keepResolvedFor }
            .sorted { $0.date > $1.date }
    }

    struct MutedShop: Identifiable, Hashable {
        let key: String
        let name: String
        var id: String { key }
    }

    /// The muted shops by name, for the Muted list. One muted before its name was kept shows its key, tidied.
    var mutedShops: [MutedShop] {
        merchants.filter(\.value.isMuted)
            .map { MutedShop(key: $0.key, name: $0.value.name ?? $0.key.capitalized) }
            .sorted { ($0.name.lowercased(), $0.key) < ($1.name.lowercased(), $1.key) }
    }

    func memory(for payment: PendingPayment) -> MerchantMemory? {
        payment.isUnnamed ? nil : merchants[payment.merchantKey]
    }

    /// Adds a payment, or returns the one already caught when the same payment arrives again.
    /// `timeKnown` is false when only the day of the payment is known. One caught that way takes the time from a
    /// later capture that has it. A payment added by hand again counts as added by hand from now, and one you had
    /// marked Mine is put back to waiting, since sharing it again says it wasn't yours alone.
    @discardableResult
    mutating func capture(
        merchant: String, amount: Money, date: Date, source: PendingPayment.Source,
        category: ExpenseCategory? = nil, timeKnown: Bool = true, now: Date
    ) -> (payment: PendingPayment, isNew: Bool) {
        // first, so setup says Wallet works even when a bank text brought this payment in before it
        if source == .wallet { lastWalletCaptureAt = now }
        let name = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = PendingPayment(
            id: UUID(),
            // 80 characters, and no more than 400 code points: one character can carry any number of combining marks
            merchant: name.isEmpty
                ? String(localized: "Card Payment")
                : String(String.UnicodeScalarView(name.prefix(80).unicodeScalars.prefix(400))),
            amount: amount,
            date: date,
            hasTime: timeKnown ? nil : false,
            caughtAt: now,
            source: source,
            category: category,
            hasName: name.isEmpty ? false : nil
        )
        // one still waiting or split is the answer before one marked Mine
        let repeats = payments.indices.filter { Self.isRepeat(candidate, of: payments[$0]) }
        if let index = repeats.first(where: { payments[$0].status != .dismissed }) ?? repeats.first {
            // only the day was known until now, and this is the same day
            if timeKnown, !payments[index].isTimeKnown {
                payments[index].date = date
                payments[index].hasTime = nil
            }
            guard source.isByHand, payments[index].status != .split else { return (payments[index], false) }
            // it waits a week from now, as anything added by hand does, and still matches as where it was first caught
            payments[index].firstSource = payments[index].caughtFrom
            payments[index].caughtAt = now
            payments[index].source = source
            guard payments[index].status == .dismissed else { return (payments[index], false) }
            // any expense an earlier Undo took back stays with it, in case that expense is restored
            payments[index].status = .pending
            payments[index].resolvedAt = nil
            // the Mine it takes back no longer counts toward muting the merchant
            unlearnMine(payments[index])
            let revived = payments[index]
            prune(now: now)
            return (revived, true)
        }
        payments.append(candidate)
        prune(now: now)
        return (candidate, true)
    }

    /// Whether a new capture is a payment already caught. Two captures from one source are two payments,
    /// like two coffees a minute apart, unless the same one arrives again within seconds. From different
    /// sources, Wallet and a bank text name the shop differently, so the same amount within ten minutes
    /// is the same payment. When only the day is known for either one, midday can't say how far apart they
    /// are, so from any source it takes the same amount at the same shop that day.
    /// A payment counts as from where it was first caught, so a Wallet payment shared twice is one payment.
    static func isRepeat(_ candidate: PendingPayment, of existing: PendingPayment) -> Bool {
        guard existing.amount == candidate.amount else { return false }
        let gap = abs(existing.date.timeIntervalSince(candidate.date))
        let sameShop = MerchantKey.loose(existing.merchant) == MerchantKey.loose(candidate.merchant)
        let sameSource = existing.caughtFrom == candidate.source
        if sameSource, sameShop, gap <= retryWindow { return true }
        guard existing.isTimeKnown, candidate.isTimeKnown else {
            return sameShop && !MerchantKey.loose(candidate.merchant).isEmpty
                && Calendar.current.isDate(existing.date, inSameDayAs: candidate.date)
        }
        return !sameSource && gap <= otherSourceWindow
    }

    /// Marks a payment split or yours alone and learns from it. Returns true when this merchant has just been muted.
    /// `canMute` is false where nothing could say so or offer Undo, as on the widget or a notification: the
    /// dismissal still counts, and the merchant is muted the next time it is dismissed in the app.
    @discardableResult
    mutating func resolve(
        id: UUID, as status: PendingPayment.Status, expenseID: UUID? = nil, groupID: UUID? = nil,
        category: ExpenseCategory? = nil, learns: Bool = true, canMute: Bool = true, now: Date
    ) -> Bool {
        guard status != .pending, let index = payments.firstIndex(where: { $0.id == id }),
              payments[index].status == .pending else { return false }
        payments[index].status = status
        payments[index].resolvedAt = now
        // a Mine keeps the id an earlier Undo left, so a restored expense still counts the payment as split
        if status == .split { payments[index].expenseID = expenseID }
        let teaches = learns && !payments[index].isUnnamed
        if status == .dismissed { payments[index].mineCounted = teaches }
        guard teaches else {
            prune(now: now)
            return false
        }
        let key = payments[index].merchantKey
        var memory = merchants[key] ?? MerchantMemory()
        var justMuted = false
        switch status {
        case .split:
            memory.splitCount += 1
            memory.dismissCount = 0
            memory.isMuted = false
            if let groupID { memory.groupID = groupID }
            if let category { memory.category = category }
        case .dismissed:
            memory.dismissCount += 1
            if canMute, memory.dismissCount >= 2, memory.splitCount == 0, !memory.isMuted {
                memory.isMuted = true
                memory.name = payments[index].merchant
                justMuted = true
            }
        case .pending:
            break
        }
        merchants[key] = memory
        prune(now: now)
        return justMuted
    }

    /// Puts a payment you just split or kept back to waiting, for Undo, and takes back what the swipe taught Splt
    /// about its merchant: the change from `before` to `after`, keeping anything learned since. A split must still
    /// point to `expenseID`, and keeps it. A Mine keeps any id an earlier Undo left. False when the payment is no
    /// longer as the swipe left it, say split from its notification since.
    @discardableResult
    mutating func reopen(
        id: UUID, from status: PendingPayment.Status, expenseID: UUID? = nil, before: MerchantMemory?, after: MerchantMemory?
    ) -> Bool {
        guard status != .pending, let index = payments.firstIndex(where: { $0.id == id }), payments[index].status == status,
              status == .dismissed || payments[index].expenseID == expenseID else { return false }
        payments[index].status = .pending
        payments[index].resolvedAt = nil
        let key = payments[index].merchantKey
        guard var memory = merchants[key] else { return true }
        memory.takeBack(from: before ?? MerchantMemory(), to: after ?? MerchantMemory())
        // a Mine that muted the merchant: as Undo on a mute always did, the next Mine starts counting again
        if after?.isMuted == true, before?.isMuted != true, !memory.isMuted { memory.dismissCount = 0 }
        merchants[key] = before == nil && memory == MerchantMemory() ? nil : memory
        return true
    }

    /// Marks a waiting payment split because this expense is it already, typed in by hand. False, changing nothing,
    /// when the payment no longer waits or another payment has the expense: one expense is only ever one payment.
    @discardableResult
    mutating func link(
        id: UUID, to expenseID: UUID, groupID: UUID?, category: ExpenseCategory?, learns: Bool = true, now: Date
    ) -> Bool {
        guard payment(id: id)?.status == .pending,
              !payments.contains(where: { $0.id != id && $0.expenseID == expenseID }) else { return false }
        resolve(id: id, as: .split, expenseID: expenseID, groupID: groupID, category: category, learns: learns, now: now)
        return true
    }

    /// Takes back `link`, for Undo, as `reopen` does for a split. The payment lets go of the expense, which was
    /// there before and stays: still pointing to it would count the payment as split again (`settleRestored`).
    /// It points to `earlier` again, an expense an Undo before the link took back.
    @discardableResult
    mutating func unlink(
        id: UUID, from expenseID: UUID, earlier: UUID?, before: MerchantMemory?, after: MerchantMemory?
    ) -> Bool {
        guard reopen(id: id, from: .split, expenseID: expenseID, before: before, after: after),
              let index = payments.firstIndex(where: { $0.id == id }) else { return false }
        payments[index].expenseID = earlier
        return true
    }

    /// Puts a payment marked Mine back to waiting, however long ago that was, and takes back what the Mine taught
    /// Splt about its merchant. A mute goes too once fewer than two Mines are left to stand for it, and the count
    /// starts again, as Undo does. False when the payment is no longer marked Mine.
    @discardableResult
    mutating func putBack(id: UUID, now: Date) -> Bool {
        guard let index = payments.firstIndex(where: { $0.id == id }), payments[index].status == .dismissed else { return false }
        payments[index].status = .pending
        payments[index].resolvedAt = nil
        // it came in again now, as one shared again does, so an old one isn't forgotten as soon as it is back
        payments[index].caughtAt = now
        unlearnMine(payments[index])
        return true
    }

    /// Takes back what marking a payment Mine taught about its merchant, if it taught anything.
    private mutating func unlearnMine(_ payment: PendingPayment) {
        let key = payment.merchantKey
        // a split or an Unmute since then has set the count back to nothing already
        guard payment.mineCounted ?? true, !payment.isUnnamed,
              var memory = merchants[key], memory.dismissCount > 0 else { return }
        memory.dismissCount -= 1
        if memory.isMuted, memory.dismissCount < 2 {
            memory.isMuted = false
            memory.dismissCount = 0
        }
        merchants[key] = memory == MerchantMemory() ? nil : memory
    }

    /// Marks waiting payments split again whose taken-back expense is live once more: someone edited it after
    /// the Undo, which wins over the delete, or restored it.
    /// `isLive` says whether an expense is in the store and not deleted. Returns true when any changed.
    @discardableResult
    mutating func settleRestored(isLive: (UUID) -> Bool, now: Date) -> Bool {
        let restored = payments.filter { $0.status == .pending && $0.expenseID.map(isLive) == true }
        for payment in restored {
            resolve(id: payment.id, as: .split, expenseID: payment.expenseID, learns: false, now: now)
        }
        return !restored.isEmpty
    }

    /// Stores the category found for a waiting payment. One already there is kept.
    mutating func setCategory(_ category: ExpenseCategory, for id: UUID) {
        guard let index = payments.firstIndex(where: { $0.id == id }), payments[index].category == nil else { return }
        payments[index].category = category
    }

    mutating func setMuted(_ muted: Bool, merchantKey: String) {
        var memory = merchants[merchantKey] ?? MerchantMemory()
        memory.isMuted = muted
        if !muted { memory.dismissCount = 0 }
        merchants[merchantKey] = memory
    }

    /// The same merchant charged the same amount at least 20 days apart: a subscription or a bill, not something to
    /// share. At a merchant you have split with, only one you marked Mine says that, so rent or a dinner you share
    /// every month is still asked about.
    func isRecurring(_ payment: PendingPayment) -> Bool {
        guard !payment.isUnnamed else { return false }
        let key = payment.merchantKey
        let hasSplit = (merchants[key]?.splitCount ?? 0) > 0
        // making a key is slow, so it comes last: made for every pair, it held up a list of a few hundred payments
        return payments.contains {
            $0.amount == payment.amount && abs($0.date.timeIntervalSince(payment.date)) >= 20 * 86_400
                && $0.id != payment.id && (!hasSplit || $0.status == .dismissed) && $0.merchantKey == key
        }
    }

    /// Forgets what is old enough not to matter, so the file stays small.
    mutating func prune(now: Date) {
        payments.removeAll { payment in
            switch payment.status {
            // from when it came in, so one shared long after it was paid isn't forgotten as it is saved
            case .pending: now.timeIntervalSince(payment.arrivedAt) > Self.keepPendingFor
            case .split, .dismissed: now.timeIntervalSince(payment.resolvedAt ?? payment.date) > Self.keepResolvedFor
            }
        }
        if payments.count > Self.mostKept {
            payments = Array(payments.sorted { $0.arrivedAt > $1.arrivedAt }.prefix(Self.mostKept))
        }
    }
}

/// A merchant name reduced to the words that stay the same between visits: "STARBUCKS #1234" and "Starbucks" match.
enum MerchantKey {
    static func make(_ name: String) -> String {
        name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { word in word.unicodeScalars.contains { CharacterSet.letters.contains($0) } }
            .joined(separator: " ")
    }

    /// Looser, for telling whether two captures are one payment: accents folded and card processor
    /// prefixes dropped, so "Café" and "CAFE", and "SQ *STARBUCKS 1234" and "Starbucks", match.
    /// Never stored, so remembered merchants keep their keys.
    static func loose(_ name: String) -> String {
        var folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        folded = folded.replacingOccurrences(
            of: "^\\s*(?:sq|tst|paypal|sp|pp)\\s*\\*\\s*", with: "", options: .regularExpression
        )
        return make(folded)
    }
}
