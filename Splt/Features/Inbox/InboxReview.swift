import Foundation
import SpltCore

enum PaymentPriority: Int, Comparable, Sendable {
    /// Muted or recurring: kept, never asked about.
    case quiet
    /// Waits in the list and the evening summary.
    case normal
    /// Likely shared: worth a nudge.
    case high

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Decides how loudly to ask about a payment. Big or shared-looking payments and shops you split with get a
/// nudge, muted merchants and subscriptions stay quiet, and the rest wait in the list.
struct PaymentScorer: Sendable {
    var calendar: Calendar = .current
    /// The days of a trip that covers the payment. Anything paid on a trip is likely shared.
    var tripRange: Range<Date>?

    static let sharedKinds: Set<ExpenseCategory> = [.dining, .drinks, .travel, .lodging, .transport, .fuel, .entertainment]

    func priority(of payment: PendingPayment, in state: PaymentInboxState) -> PaymentPriority {
        let memory = state.memory(for: payment)
        if memory?.isMuted == true || state.isRecurring(payment) { return .quiet }
        if let tripRange, tripRange.contains(payment.date) { return .high }
        if let memory, memory.splitCount > 0 { return .high }
        let units = payment.amount.minorUnits
        guard let big = Self.bigAmount(for: payment.amount.currencyCode, in: state) else { return .normal }
        if units >= big { return .high }
        if let kind = Self.kind(of: payment), Self.sharedKinds.contains(kind), units * 2 >= big {
            // lunch alone is common, dinner and drinks are usually shared. With only the day known it could be either.
            let isMeal = kind == .dining || kind == .drinks
            if !isMeal || (payment.isTimeKnown && calendar.component(.hour, from: payment.date) >= 17) { return .high }
        }
        return .normal
    }

    /// The category found when the payment was caught, or the word table's answer for one caught before that.
    static func kind(of payment: PendingPayment) -> ExpenseCategory? {
        payment.category
            ?? KeywordCategorySuggester().suggestNow(title: payment.merchant, merchant: nil).map { ExpenseCategory($0.category) }
    }

    /// Minor units that count as a big payment: a fixed line for common currencies, or two and a half
    /// times what you usually pay, whichever is lower.
    static func bigAmount(for code: String, in state: PaymentInboxState) -> Int64? {
        let lines: [String: Int64] = [
            "USD": 40, "EUR": 40, "GBP": 35, "CAD": 50, "AUD": 60, "NZD": 60, "CHF": 40,
            "SGD": 50, "AED": 150, "INR": 2_000, "JPY": 5_000
        ]
        let line = lines[code].map { $0 * Currency.minorUnitScale(for: code) }
        let amounts = state.payments.filter { $0.amount.currencyCode == code }.map(\.amount.minorUnits).sorted()
        let usual = amounts.count >= 5 ? amounts[amounts.count / 2] * 5 / 2 : nil
        switch (line, usual) {
        case let (line?, usual?): return min(line, usual)
        default: return line ?? usual
        }
    }
}

/// Picks the group a payment most likely belongs in: the group a Focus points at, a trip on that day,
/// where this merchant went last time, an expense within three hours of it when its time is known, then your
/// busiest group.
@MainActor
struct SplitTargetPicker {
    nonisolated static let focusGroupKey = "inbox.focusGroupID"

    /// The groups a payment is offered to, as `offeredGroups` says.
    let groups: [SplitGroup]
    private let recent: [(group: GroupID, date: Date)]
    private let fallback: GroupID?
    private let focusGroupID: UUID?
    private let now: Date
    private let calendar: Calendar

    init(
        services: DataServices, now: Date, earliest: Date, calendar: Calendar = .current,
        defaults: UserDefaults = .standard, shared: UserDefaults = PaymentInboxFile.sharedDefaults
    ) {
        let left = LeftGroupsStore(defaults: defaults)
        let groups = Self.offeredGroups(services: services, defaults: defaults)
        self.groups = groups
        self.now = now
        self.calendar = calendar
        focusGroupID = shared.string(forKey: Self.focusGroupKey).flatMap(UUID.init(uuidString:))
        fallback = AddExpenseLauncher.startingGroup(
            among: groups, lastUsed: defaults.string(forKey: ExpenseFormModel.lastGroupKey) ?? "", left: left
        )
        // only the window is read, so a long history costs nothing here
        let window = earliest..<Date.distantFuture
        let expenses = (try? services.expenses.expenses(in: Set(groups.map(\.id)), dated: window)) ?? []
        recent = expenses.compactMap { expense in expense.groupID.map { (group: $0, date: expense.date) } }
    }

    /// Every open group you haven't left, friends' direct groups included, blocked or not: a payment may be in any
    /// of them already.
    static func openGroups(services: DataServices, defaults: UserDefaults = .standard) -> [SplitGroup] {
        let left = LeftGroupsStore(defaults: defaults)
        return ((try? services.groups.groups(includeArchived: false)) ?? []).filter { !left.contains($0.id) }
    }

    /// The groups To Split offers a payment to: the open ones, without your direct group with a friend you blocked.
    /// A button made earlier, like a notification's, checks its group is still one of these.
    static func offeredGroups(services: DataServices, defaults: UserDefaults = .standard) -> [SplitGroup] {
        let blocked = FriendVisibilityStore(defaults: defaults).ids(in: .blocked)
        return openGroups(services: services, defaults: defaults)
            .filter { $0.kind != .friend || blocked.isDisjoint(with: $0.memberIDs) }
    }

    /// Your direct groups with friends you blocked, archived or left ones too. Empty when they can't be read.
    static func blockedGroups(services: DataServices, defaults: UserDefaults = .standard) -> Set<GroupID> {
        let blocked = FriendVisibilityStore(defaults: defaults).ids(in: .blocked)
        guard !blocked.isEmpty else { return [] }
        let groups = (try? services.groups.groups(includeArchived: true)) ?? []
        return Set(groups.filter { $0.kind == .friend && !blocked.isDisjoint(with: $0.memberIDs) }.map(\.id))
    }

    func target(for payment: PendingPayment, memory: MerchantMemory?) -> SplitGroup? {
        let regular = groups.filter { $0.kind != .friend }
        if let focus = group(focusGroupID) { return focus }
        if let trip = Self.activeTrip(among: regular, on: payment.date, calendar: calendar) { return trip }
        if let remembered = group(memory?.groupID) { return remembered }
        let near = payment.isTimeKnown
            ? recent.filter { abs($0.date.timeIntervalSince(payment.date)) <= 3 * 3_600 }.max { $0.date < $1.date }
            : nil
        if let near, let found = groups.first(where: { $0.id == near.group }) { return found }
        let monthAgo = now.addingTimeInterval(-30 * 86_400)
        var counts: [GroupID: Int] = [:]
        for entry in recent where entry.date >= monthAgo { counts[entry.group, default: 0] += 1 }
        if let busiest = regular.max(by: { counts[$0.id, default: 0] < counts[$1.id, default: 0] }),
           counts[busiest.id, default: 0] > 0 {
            return busiest
        }
        return fallback.flatMap { id in groups.first { $0.id == id } }
    }

    private func group(_ id: UUID?) -> SplitGroup? {
        id.flatMap { id in groups.first { $0.id.rawValue == id } }
    }

    /// The whole days a trip covers, from the start of its first day to the end of its last.
    nonisolated static func tripRange(of group: SplitGroup, calendar: Calendar) -> Range<Date>? {
        guard group.kind == .trip, !group.isArchived, let start = group.tripStart else { return nil }
        let first = TripDay.startOfDay(start, calendar: calendar)
        guard let end = calendar.date(byAdding: .day, value: 1, to: TripDay.startOfDay(group.tripEnd ?? start, calendar: calendar)),
              end > first else { return nil }
        return first..<end
    }

    /// The trip on that day. When trips overlap, the one that started last.
    nonisolated static func activeTrip(among groups: [SplitGroup], on date: Date, calendar: Calendar) -> SplitGroup? {
        groups.filter { tripRange(of: $0, calendar: calendar)?.contains(date) == true }
            .max { ($0.tripStart ?? .distantPast) < ($1.tripStart ?? .distantPast) }
    }
}

/// The inbox worked out once: how loud each payment is, which group it goes to, and any trip to wrap up.
@MainActor
struct InboxReview {
    struct Row: Identifiable, Hashable {
        var payment: PendingPayment
        var priority: PaymentPriority
        var target: SplitGroup?
        var category: ExpenseCategory?
        var isStale: Bool
        /// Paid during the trip that is happening now.
        var isInActiveTrip: Bool
        /// The expense it may be in Splt as already, typed in by hand.
        var alreadyAdded: AlreadyAdded.Match?
        var id: UUID { payment.id }
    }

    /// A trip that ended in the last two weeks with payments from it still waiting.
    struct WrapUp: Identifiable, Hashable {
        var trip: SplitGroup
        var payments: [PendingPayment]
        /// Two weeks after the trip ends, when it stops being offered.
        var offeredUntil: Date
        var id: GroupID { trip.id }
    }

    /// A trip's wrap-up, open or still to come, with payments from it already waiting.
    struct WrapUpOffer: Hashable {
        var wrapUp: WrapUp
        /// When it opens, and its reminder fires.
        var opens: Date
        var trip: SplitGroup { wrapUp.trip }
    }

    static let staleAfter = ToSplitSnapshot.staleAfter
    static let wrapUpWindow: TimeInterval = 14 * 86_400
    /// The hour on a trip's last day when its wrap-up is offered, and its reminder fires.
    static let wrapUpHour = 20

    let now: Date
    let rows: [Row]
    let activeTrip: SplitGroup?
    /// The wrap-ups open now and those still to come, in the order the list shows them.
    let wrapUpOffers: [WrapUpOffer]
    let wrapUps: [WrapUp]
    /// Every trip that gets a wrap-up reminder: trips can follow each other, so this is not only the active one.
    let upcomingWrapUps: [WrapUpOffer]
    /// Payments marked Mine in the last 30 days, newest first, to put back.
    let markedMine: [PendingPayment]

    init(
        state: PaymentInboxState, services: DataServices, now: Date, calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) {
        self.now = now
        let pending = state.pending
        let earliest = Self.readsFrom(pending: pending, now: now)
        let picker = SplitTargetPicker(services: services, now: now, earliest: earliest, calendar: calendar, defaults: defaults)
        let trips = picker.groups.filter { $0.kind == .trip }
        let current = SplitTargetPicker.activeTrip(among: trips, on: now, calendar: calendar)
        activeTrip = current
        markedMine = state.markedMine(at: now)
        let open = SplitTargetPicker.openGroups(services: services, defaults: defaults)
        let added = try? AlreadyAdded(state: state, groups: open, services: services)
        rows = pending.map { payment in
            let trip = SplitTargetPicker.activeTrip(among: trips, on: payment.date, calendar: calendar)
            let scorer = PaymentScorer(
                calendar: calendar, tripRange: trip.flatMap { SplitTargetPicker.tripRange(of: $0, calendar: calendar) }
            )
            let memory = state.memory(for: payment)
            return Row(
                payment: payment,
                priority: scorer.priority(of: payment, in: state),
                target: picker.target(for: payment, memory: memory),
                category: memory?.category ?? PaymentScorer.kind(of: payment),
                isStale: now.timeIntervalSince(payment.agesFrom) > Self.staleAfter,
                isInActiveTrip: trip != nil && trip?.id == current?.id,
                alreadyAdded: added?.match(for: payment)
            )
        }
        wrapUpOffers = trips.compactMap { trip in
            guard let range = SplitTargetPicker.tripRange(of: trip, calendar: calendar),
                  now.timeIntervalSince(range.upperBound) < Self.wrapUpWindow else { return nil }
            let fromTrip = pending.filter { range.contains($0.date) }
            guard !fromTrip.isEmpty else { return nil }
            return WrapUpOffer(
                wrapUp: WrapUp(trip: trip, payments: fromTrip, offeredUntil: range.upperBound.addingTimeInterval(Self.wrapUpWindow)),
                opens: Self.wrapUpOpens(range, calendar: calendar)
            )
        }
        wrapUps = wrapUpOffers.filter { $0.opens <= now }.map(\.wrapUp)
        upcomingWrapUps = wrapUpOffers.filter { $0.opens > now }
    }

    /// How far back the review reads expenses, to place each payment by what was added near it: the last month,
    /// or back to the oldest payment waiting. Never more than the 90 days a payment is kept, however long ago
    /// one added by hand says it was paid, so the read stays small.
    static func readsFrom(pending: [PendingPayment], now: Date) -> Date {
        let monthAgo = now.addingTimeInterval(-30 * 86_400)
        let oldest = min(pending.map(\.date).min() ?? monthAgo, monthAgo)
        return max(oldest, now.addingTimeInterval(-PaymentInboxState.keepPendingFor)).addingTimeInterval(-3 * 3_600)
    }

    /// The evening of a trip's last day, when the wrap-up reminder says it is ready.
    static func wrapUpOpens(_ range: Range<Date>, calendar: Calendar) -> Date {
        let lastDay = calendar.date(byAdding: .day, value: -1, to: range.upperBound) ?? range.lowerBound
        let evening = calendar.date(bySettingHour: wrapUpHour, minute: 0, second: 0, of: max(lastDay, range.lowerBound))
        return min(evening ?? range.upperBound, range.upperBound)
    }

    func row(for id: UUID) -> Row? {
        rows.first { $0.id == id }
    }

    /// Recent payments worth asking about.
    var toSplit: [Row] {
        rows.filter { !$0.isStale && $0.priority != .quiet }
    }

    /// Muted, recurring or more than a week old (from when it was added, for one added by hand). Kept, never counted or announced.
    var everythingElse: [Row] {
        rows.filter { $0.isStale || $0.priority == .quiet }
    }
}
