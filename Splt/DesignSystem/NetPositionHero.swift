import SpltCore
import SwiftUI

extension NetPosition {
    init(totals: BalanceTotals) {
        self.init(owedToYou: totals.owedToYou, youOwe: totals.youOwe)
    }
}

/// The hero of the Groups and Friends tabs: where you stand in words and one big number, a quiet sentence when
/// money goes both ways, and a strip of who it is between.
struct NetPositionHero: View {
    /// What the number covers. The words above it say that too, and read on into the figure.
    enum Scope {
        case groups
        case friends

        func words(isOwed: Bool) -> String {
            switch (self, isOwed) {
            case (.groups, true): String(localized: "Across all groups, you're owed")
            case (.groups, false): String(localized: "Across all groups, you owe")
            // the Your Balance widget says the same
            case (.friends, _): NetPosition.friendsWords(isOwed: isOwed)
            }
        }

        /// For the other currencies under it, which needn't say again what they cover.
        func shortWords(isOwed: Bool) -> String {
            switch self {
            case .groups: isOwed ? String(localized: "You're owed") : String(localized: "You owe")
            case .friends: words(isOwed: isOwed)
            }
        }
    }

    let scope: Scope
    let totals: BalanceTotals
    var owedBy: [BalanceParty] = []
    var owedTo: [BalanceParty] = []

    @Environment(\.locale) private var locale
    @Environment(\.dataServices) private var services

    var body: some View {
        let unitValues = services?.rates.snapshot.unitValues() ?? [:]
        let position = NetPosition(owedToYou: totals.owedToYou, youOwe: totals.youOwe, unitValues: unitValues)
        VStack(alignment: .leading, spacing: 10) {
            figure(position)
            if position.primary == nil || NetPosition.netsSomething(owedToYou: totals.owedToYou, youOwe: totals.youOwe) {
                Text(NetPosition.sentence(owedToYou: totals.owedToYou, youOwe: totals.youOwe, locale: locale))
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let strip = BalanceStrip(owedBy: owedBy, owedTo: owedTo, unitValues: unitValues)
            if !strip.people.isEmpty {
                ShareStrip(people: strip.people, weights: strip.weights, isGrooved: true)
                    .padding(.top, 6)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func figure(_ position: NetPosition) -> some View {
        if let primary = position.primary {
            BalanceStatement(
                main: .init(words: scope.words(isOwed: primary.isPositive), money: primary),
                others: position.others.map { .init(words: scope.shortWords(isOwed: $0.isPositive), money: $0) }
            )
        } else {
            SettledStatement(words: position.settledTitle)
        }
    }

}

#if DEBUG
#Preview {
    let people = ["Sam Rivera", "Priya Nair", "Alex Chen", "Jo Park"].map { Person(name: $0) }
    ScrollView {
        NetPositionHero(
            scope: .groups,
            totals: BalanceTotals(
                owedToYou: [Money(minorUnits: 60_000, currencyCode: "EUR")],
                youOwe: [Money(minorUnits: 8_815, currencyCode: "EUR"), Money(minorUnits: 1_500, currencyCode: "USD")]
            ),
            owedBy: people.prefix(3).map { BalanceParty(person: $0, amounts: [Money(minorUnits: 20_000, currencyCode: "EUR")]) },
            owedTo: [BalanceParty(person: people[3], amounts: [Money(minorUnits: -8_815, currencyCode: "EUR")])]
        )
        .padding()
    }
    .background(Ink.paper)
}
#endif
