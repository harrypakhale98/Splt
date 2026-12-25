import SpltCore
import SwiftUI

/// The top of the settle sheet, on paper: the people joined by an arc, who pays whom and one large amount. It plays the ceremony.
struct SettleHeroCard: View {
    let model: SettleModel
    let ceremony: SettleCeremony

    @Environment(\.locale) private var locale
    @Environment(\.dataServices) private var services

    private var unitValues: [String: Double] { services?.rates.snapshot.unitValues() ?? [:] }

    /// The totals with the largest by worth first, as the heroes lead, so ¥5,000 does not lead over $40.
    private var rankedTotals: [Money] {
        let weight = NetPosition.weigher(for: model.totals, unitValues: unitValues)
        return model.totals.sorted { weight($0) != weight($1) ? weight($0) > weight($1) : $0.currencyCode < $1.currencyCode }
    }

    /// While the amount rolls it moves toward what is still owed, which is zero for a full payment.
    private func shownAmount(leading lead: SettleModel.DirectionTotal?) -> Money? {
        guard let amount = lead?.amount ?? model.amount ?? rankedTotals.first else { return nil }
        guard ceremony.rolled, !model.isReversed else { return amount }
        return model.remaining ?? Money.zero(currencyCode: amount.currencyCode)
    }

    var body: some View {
        // money both ways shows each side on its own line, the largest as the big figure
        let directions = model.directionTotals(unitValues: unitValues)

        VStack(spacing: 10) {
            SettleStage(
                layout: stageLayout, members: model.memberIDs, fraction: model.fraction, isAdjustable: canDrag,
                contraction: ceremony.contraction, ring: ceremony.ring,
                onFraction: { model.setFraction($0) }, onStep: { model.nudge(by: $0) }
            )
            caption
            if let amount = shownAmount(leading: directions.first) {
                VStack(spacing: 0) {
                    // it keeps its place while the amount rolls, so the figure doesn't jump
                    if let lead = directions.first, !ceremony.finished {
                        directionCaption(lead)
                            .opacity(ceremony.rolled ? 0 : 1)
                    }
                    HeroAmount(amount, showsSign: false)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenAmount(amount, leading: directions.first))
            }
            if !ceremony.rolled {
                ForEach(directions.dropFirst()) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        directionCaption(line)
                        Text(MoneyFormatting.magnitudeString(line.amount, locale: locale))
                            .font(Typeface.figure)
                            .foregroundStyle(Ink.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: line.spoken(locale: locale)))
                }
            }
            if !ceremony.rolled, directions.isEmpty, let otherTotals {
                Text("Also \(otherTotals)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
            }
            if ceremony.finished {
                if let note = model.outcomeNote {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(Ink.secondary)
                        .motionTransition(.opacity)
                }
            } else if !ceremony.rolled, let remaining = model.remaining {
                Text("\(MoneyFormatting.magnitudeString(remaining, locale: locale)) will still be owed")
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
    }

    private func directionCaption(_ line: SettleModel.DirectionTotal) -> some View {
        Text(verbatim: line.title)
            .font(.subheadline)
            .foregroundStyle(Ink.secondary)
    }

    /// The big figure in words: with its direction when money goes both ways, until it rolls to what is left.
    private func spokenAmount(_ amount: Money, leading lead: SettleModel.DirectionTotal?) -> Text {
        if let lead, !ceremony.rolled { return Text(verbatim: lead.spoken(locale: locale)) }
        return Text("Amount \(MoneyFormatting.magnitudeString(amount, locale: locale))")
    }

    /// The other currencies of several debts that all go one way, which the one big figure can't hold.
    private var otherTotals: String? {
        guard model.amount == nil, model.totals.count > 1 else { return nil }
        return ListFormatter.localizedString(
            byJoining: rankedTotals.dropFirst().map { MoneyFormatting.magnitudeString($0, locale: locale) }
        )
    }

    private var caption: some View {
        Text(model.headline)
            .font(.headline)
            .foregroundStyle(ceremony.finished ? Ink.secondary : Ink.text)
    }

    private var stageLayout: SettleStage.Layout {
        let people = model.participants
        if people.count == 2, !model.isBatch { return .pair(payer: people[0], receiver: people[1]) }
        return .group(people)
    }

    private var canDrag: Bool {
        guard !model.isBatch, !model.isReversed, model.receipt == nil, let full = model.fullAmount else { return false }
        return full.minorUnits > model.step
    }
}
