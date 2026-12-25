import SpltCore
import SwiftUI

/// The top of a group's Expenses, straight on paper: its dates and people, beside a small cover photo
/// if it has one, your balance in big numerals, a strip of its members, how many of them have joined
/// while some haven't, and the Settle Up button when you owe or are owed something.
struct GroupHeroSection: View {
    let group: SplitGroup
    let members: [Person]
    let totals: BalanceTotals
    /// Whether you have a debt here to settle. Debts between others are settled from Balances.
    let canSettle: Bool
    /// Whether nobody in the group owes anybody.
    let isGroupSettled: Bool
    /// What each person paid in the group's main currency, which sizes the strip.
    var paid: [GroupTotals.PersonAmount] = []
    /// How many members have the group. Nil hides the line.
    var joined: JoinedSummary?
    /// Opens the member list, from the joined line.
    var onShowMembers: () -> Void = {}
    let onSettleUp: () -> Void

    @Environment(\.locale) private var locale
    @State private var showsCover = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                identity
                balance
                if !members.isEmpty {
                    let strip = PaidStrip(members: members.map(\.id), paid: paid)
                    ShareStrip(people: strip.people, members: members.map(\.id), weights: strip.weights, isGrooved: true)
                        .accessibilityHidden(true)
                        // the strip is only a few points tall, so VoiceOver gets a full-height stand-in
                        .overlay {
                            Color.clear
                                .frame(height: 44)
                                .accessibilityElement()
                                .accessibilityLabel(strip.spoken(names: names))
                        }
                }
                if let joined {
                    joinedLine(joined)
                }
                if canSettle {
                    Button(action: onSettleUp) {
                        Text("Settle Up")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 8)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    /// The group's dates and people, beside a small cover photo if it has one. The name is the
    /// screen's title, so it stays put in the bar while you switch between Expenses, Balances and Spending.
    private var identity: some View {
        let cover = shownCover
        return HStack(spacing: 10) {
            if let cover {
                Button { showsCover = true } label: {
                    CoverThumbnail(fileName: cover, store: .covers, side: 32) { EmptyView() }
                }
                .buttonStyle(.plain)
                // VoiceOver reaches the photo through the header's action instead
                .accessibilityHidden(true)
            }
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if cover != nil {
                Button("View Cover Photo") { showsCover = true }
            }
        }
        .fullScreenCover(isPresented: $showsCover) {
            // always the viewer, since it holds the only Close, even once the photo is gone
            CoverPhotoViewer(fileName: cover)
        }
        // someone else can remove the photo while it is open here
        .onChange(of: cover) { _, cover in
            if cover == nil { showsCover = false }
        }
        .closingSheetsOnLink { showsCover = false }
    }

    /// "2 of 5 joined", quiet under the strip of members. A tap opens the member list in Group Settings.
    private func joinedLine(_ summary: JoinedSummary) -> some View {
        Button(action: onShowMembers) {
            HStack(spacing: 4) {
                Text(
                    "\(summary.joined) of \(summary.total) joined",
                    comment: "Members who have joined this group, out of all members. Example: 2 of 5 joined."
                )
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Ink.tertiary)
            }
            .font(.subheadline)
            .foregroundStyle(Ink.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(
            "\(summary.joined) of \(summary.total) people joined this group",
            comment: "VoiceOver label for the summary line. First number joined, second number all members."
        ))
        .accessibilityHint("Shows who hasn't joined")
        .accessibilityIdentifier("group.joined")
    }

    /// The cover, once its photo is on this device. Until then the header is the one without a photo.
    private var shownCover: String? {
        group.shownCoverFileName.flatMap { PhotoStore.covers.exists($0) ? $0 : nil }
    }

    private var subtitle: String {
        let count = members.count
        let people = String(AttributedString(localized: "^[\(count) member](inflect: true)").characters)
        if let saved = group.tripStart, let savedEnd = group.tripEnd {
            // noon on each saved day, so the range shows the days the trip was saved with wherever it is read
            let range = ListDates.range(TripDay.noon(saved), TripDay.noon(savedEnd), locale: locale)
            return "\(range) · \(people)"
        }
        return "\(group.currencyCode) · \(people)"
    }

    @ViewBuilder
    private var balance: some View {
        if totals.isSettled {
            // the hero is your balance; others in the group may still owe each other
            Text(isGroupSettled ? "All settled up" : "You're settled up")
                .font(Typeface.heading)
        } else {
            let lines = HeroLine.lines(of: totals)
            let main = HeroLine.main(of: lines, currencyCode: group.currencyCode) ?? lines[0]
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(main.caption)
                        .font(.subheadline)
                        .foregroundStyle(Ink.secondary)
                    HeroAmount(main.money, showsSign: false)
                }
                .accessibilityElement(children: .combine)
                // one big figure per screen: other currencies sit under it as quiet lines
                ForEach(lines.filter { $0.id != main.id }) { line in
                    HStack(spacing: 6) {
                        Text(line.caption)
                            .font(.subheadline)
                            .foregroundStyle(Ink.secondary)
                        Text(MoneyFormatting.string(line.money, locale: locale))
                            .font(Typeface.figure)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// One amount you are owed or owe, as a line at the top of a group.
struct HeroLine: Identifiable, Equatable {
    var isOwed: Bool
    var money: Money

    var id: String { "\(isOwed)-\(money.currencyCode)" }
    var caption: LocalizedStringKey { isOwed ? "You're owed" : "You owe" }

    /// Every currency you are owed or owe, owed first. Not empty unless you are settled.
    static func lines(of totals: BalanceTotals) -> [HeroLine] {
        totals.owedToYou.map { HeroLine(isOwed: true, money: $0) } + totals.youOwe.map { HeroLine(isOwed: false, money: $0) }
    }

    /// The one to show big: the group's own currency, and the larger side when that goes both ways, as in
    /// Settle Up. The same amount both ways leads with what you are owed. Nil when none is in that currency.
    static func main(of lines: [HeroLine], currencyCode: String) -> HeroLine? {
        let own = lines.filter { $0.money.currencyCode == currencyCode }
        guard let owed = own.first(where: \.isOwed), let owing = own.first(where: { !$0.isOwed }) else { return own.first }
        return owing.money.minorUnits > owed.money.minorUnits ? owing : owed
    }
}

#if DEBUG
#Preview("Owed") {
    let services = SampleData.previewServices()
    let trip = (try? services.groups.groups(includeArchived: false).first { $0.kind == .trip }) ?? nil
    let members = trip.flatMap { try? services.people.people(ids: $0.memberIDs) } ?? []
    List {
        if let trip {
            GroupHeroSection(
                group: trip, members: members,
                totals: BalanceTotals(owedToYou: [Money(minorUnits: 21_460, currencyCode: "EUR")], youOwe: []),
                canSettle: true, isGroupSettled: false, onSettleUp: {}
            )
        }
    }
    .paperBackground()
}
#endif

private extension GroupHeroSection {
    var names: [PersonID: String] {
        Dictionary(members.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The group's strip as a small chart: each person's slice is what they paid, largest first.
/// Someone who paid nothing keeps a thin sliver, so the strip still shows everyone in the group.
/// With no spending yet, everyone gets an equal slice.
struct PaidStrip: Equatable {
    let people: [PersonID]
    let weights: [Double]?
    private let shares: [PersonID: Double]

    /// The sliver's size, as a share of what everyone paid.
    static let sliver = 0.02

    init(members: [PersonID], paid: [GroupTotals.PersonAmount]) {
        var amounts: [PersonID: Double] = [:]
        for entry in paid where members.contains(entry.personID) {
            amounts[entry.personID, default: 0] += Double(max(entry.paid.minorUnits, 0))
        }
        let total = amounts.values.reduce(0, +)
        guard total > 0 else {
            people = members
            weights = nil
            shares = [:]
            return
        }
        let order = Dictionary(members.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        people = members.sorted {
            let left = amounts[$0] ?? 0, right = amounts[$1] ?? 0
            return left != right ? left > right : (order[$0] ?? 0) < (order[$1] ?? 0)
        }
        weights = people.map { max(amounts[$0] ?? 0, total * Self.sliver) }
        shares = amounts.mapValues { $0 / total }
    }

    /// "Paid: Maya Chen 55%, You 16%, …", or nil-safe plain list when nothing is spent yet.
    func spoken(names: [PersonID: String]) -> String {
        guard weights != nil else {
            return ListFormatter.localizedString(byJoining: people.map { names[$0] ?? "" })
        }
        let parts = people.map { person -> String in
            let percent = Int(((shares[person] ?? 0) * 100).rounded())
            return String(localized: "\(names[person] ?? "") \(percent)%")
        }
        return String(localized: "Paid: \(parts.joined(separator: ", "))")
    }
}
