import Foundation

/// What the app last decided about the waiting payments, kept where the widgets can read it.
/// The widget works the count out from the inbox file itself, so it stays right when the share
/// extension adds a payment or a payment turns a week old while the app is closed.
struct ToSplitSnapshot: Codable, Hashable, Sendable {
    /// A trip with payments from it still waiting, as the app offers it in To Split once it ends.
    struct WrapUp: Codable, Hashable, Sendable {
        var groupID: UUID
        var tripName: String
        var paymentIDs: [UUID]
        /// The evening the trip ends, when the app starts offering it. One saved ahead of that shows up on time
        /// even when Splt doesn't run then. Nil in one saved by an older build, which was on offer already.
        var offeredFrom: Date?
        /// Two weeks after the trip ends, when the app stops offering it.
        var offeredUntil: Date
    }

    /// A payment older than this is kept but no longer asked about.
    static let staleAfter: TimeInterval = 7 * 86_400
    static let key = "inbox.toSplit"

    /// Every payment the app looked at.
    var reviewed: Set<UUID> = []
    /// The ones it decided are worth asking about.
    var counted: Set<UUID> = []
    var wrapUps: [WrapUp] = []
    /// The group the app would split each payment into, by name, for the caption the list shows:
    /// "2 hours ago · Lisbon".
    var targets: [UUID: String] = [:]
    /// The Face ID lock is on, so widgets show how many payments wait but never what they were. No group, friend or
    /// trip is named in it then: the count, Mine and the Split Last Payment control need only which payments wait.
    private(set) var hidesDetails = false

    init(
        reviewed: Set<UUID> = [], counted: Set<UUID> = [], wrapUps: [WrapUp] = [], targets: [UUID: String] = [:],
        hidesDetails: Bool = false
    ) {
        self.reviewed = reviewed
        self.counted = counted
        self.wrapUps = wrapUps
        self.targets = targets
        setHidesDetails(hidesDetails)
    }

    /// Follows the Face ID lock. Turning it on takes out every name; they come back when the app next looks at
    /// the payments with it off.
    mutating func setHidesDetails(_ hides: Bool) {
        hidesDetails = hides
        guard hides else { return }
        wrapUps = []
        targets = [:]
    }

    /// Reads one saved by an older build, which may lack the later fields.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reviewed = try container.decodeIfPresent(Set<UUID>.self, forKey: .reviewed) ?? []
        counted = try container.decodeIfPresent(Set<UUID>.self, forKey: .counted) ?? []
        wrapUps = try container.decodeIfPresent([WrapUp].self, forKey: .wrapUps) ?? []
        targets = try container.decodeIfPresent([UUID: String].self, forKey: .targets) ?? [:]
        hidesDetails = try container.decodeIfPresent(Bool.self, forKey: .hidesDetails) ?? false
    }

    /// Whether a payment counts at `now`. One the app hasn't looked at yet counts until it is a week old:
    /// a week after it was paid, or after it was added for one added by hand.
    func counts(_ payment: PendingPayment, at now: Date) -> Bool {
        guard now.timeIntervalSince(payment.agesFrom) <= Self.staleAfter else { return false }
        return !reviewed.contains(payment.id) || counted.contains(payment.id)
    }

    func count(in pending: [PendingPayment], at now: Date) -> Int {
        pending.filter { counts($0, at: now) }.count
    }

    /// The payments to ask about at `now`, newest first.
    func toSplit(in pending: [PendingPayment], at now: Date) -> [PendingPayment] {
        pending.filter { counts($0, at: now) }.sorted { $0.date > $1.date }
    }

    /// The wrap-ups still on offer at `now`, each with only the payments from it that still wait.
    func wrapUps(in pending: [PendingPayment], at now: Date) -> [WrapUp] {
        let waiting = Set(pending.map(\.id))
        return wrapUps.compactMap { wrapUp in
            guard now >= wrapUp.offeredFrom ?? .distantPast, now < wrapUp.offeredUntil else { return nil }
            var left = wrapUp
            left.paymentIDs = wrapUp.paymentIDs.filter(waiting.contains)
            return left.paymentIDs.isEmpty ? nil : left
        }
    }

    /// The moments after `now` when what the widgets show changes: a counted payment turns a week old,
    /// or a wrap-up starts or stops being offered. Earliest first.
    func changes(in pending: [PendingPayment], after now: Date) -> [Date] {
        let drops = pending.filter { counts($0, at: now) }.map { $0.agesFrom.addingTimeInterval(Self.staleAfter + 1) }
        let waiting = Set(pending.map(\.id))
        let offers = wrapUps.filter { !waiting.isDisjoint(with: $0.paymentIDs) }
            .flatMap { [$0.offeredFrom, $0.offeredUntil].compactMap { $0 } }
        return Set(drops + offers).filter { $0 > now }.sorted()
    }

    /// The moments a widget timeline shows, earliest first: `now`, every hour for `hours`, and each change
    /// before the last hour. It stops at the last hour, so the widget asks again then and its captions keep moving.
    /// Later changes come in the next timeline.
    func timelineMoments(in pending: [PendingPayment], from now: Date, hours: Int = 24) -> [Date] {
        let hourly = (1...max(hours, 1)).map { now.addingTimeInterval(Double($0) * 3_600) }
        let end = hourly[hourly.count - 1]
        let soon = changes(in: pending, after: now).filter { $0 < end }
        return Set([now] + soon + hourly).sorted()
    }

    /// Counts a payment again until the app next looks at it, as one it has never seen. For a payment shared
    /// again, which waits a week from now even when the app had set it aside as more than a week old.
    static func recount(_ id: UUID, in defaults: UserDefaults) {
        var snapshot = load(from: defaults)
        guard snapshot.reviewed.remove(id) != nil else { return }
        snapshot.save(to: defaults)
    }

    /// What to show. It names nothing under the lock, even when an older build saved the names.
    static func load(from defaults: UserDefaults) -> ToSplitSnapshot {
        var snapshot = stored(in: defaults)
        snapshot.setHidesDetails(snapshot.hidesDetails)
        return snapshot
    }

    /// Exactly what is saved, for the app to tell whether it has to be saved again.
    static func stored(in defaults: UserDefaults) -> ToSplitSnapshot {
        guard let data = defaults.data(forKey: key),
              let snapshot = try? JSONDecoder().decode(ToSplitSnapshot.self, from: data) else { return ToSplitSnapshot() }
        return snapshot
    }

    func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
