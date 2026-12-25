import SpltCore
import SwiftUI

/// The amount as the big serif figure. Tapping it opens the number pad; tapping the currency symbol
/// beside it changes the currency.
struct AmountHero: View {
    let model: ExpenseFormModel
    let keypadOpen: Bool
    var onTap: () -> Void
    var onCurrency: () -> Void = {}

    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 56
    @Environment(\.locale) private var locale

    /// The figure stops growing here, and the caret and the symbol beside it stop with it.
    private var figureSize: CGFloat { min(size, 80) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if symbolLeads { symbolButton }
                Button(action: onTap) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(shown.isEmpty ? AmountKeypad.digit(0, locale: locale) : shown)
                            .font(Typeface.hero(size: figureSize))
                            .monospacedDigit()
                            .foregroundStyle(shown.isEmpty ? Ink.secondary : Ink.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.4)
                            // rolls by size, so typing more on a refund rolls up as it does for a purchase
                            .contentTransition(.numericText(value: Double(abs(model.total?.minorUnits ?? 0))))
                            .motion(Motion.quick, value: model.amountText)
                            .letterpress()
                        if keypadOpen {
                            Rectangle()
                                .fill(Ink.text)
                                .frame(width: 2, height: figureSize * 0.6)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Amount in \(model.currencyCode)")
                .accessibilityValue(spokenAmount)
                .accessibilityHint(keypadOpen ? String(localized: "Use the number pad to change it") : String(localized: "Opens the number pad"))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("expense-amount")
                if !symbolLeads { symbolButton }
            }
            // long amounts shrink rather than run under the hide button
            .padding(.horizontal, keypadOpen ? 56 : 0)
            .frame(maxWidth: .infinity)
            // the space either side of the figure opens the pad too, as it always has
            .background { Color.clear.contentShape(.rect).onTapGesture(perform: onTap) }
            .overlay(alignment: .trailing) {
                if keypadOpen {
                    Button(action: onTap) {
                        Image(systemName: "chevron.down")
                            .font(.body)
                            .foregroundStyle(Ink.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide number pad")
                }
            }

            conversion
        }
    }

    private var rateDay: Date? {
        guard let group = model.group else { return nil }
        return RatesService.notableRateDay(
            for: model.activeRates, from: model.currencyCode, to: group.currencyCode, expenseDate: model.date, now: Date()
        )
    }

    private var shown: String { AmountKeypad.display(model.signedAmountText, locale: locale) }

    private var symbolLeads: Bool { AmountKeypad.symbolLeads(currencyCode: model.currencyCode, locale: locale) }

    /// The symbol keeps its place beside the figure; the button is a 44 point square laid over it, so the
    /// larger target never pushes the amount off centre.
    private var symbolButton: some View {
        Text(symbol)
            .font(Typeface.hero(size: figureSize * 0.45))
            .foregroundStyle(Ink.secondary)
            .accessibilityHidden(true)
            .overlay {
                Button(action: onCurrency) {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Currency")
                .accessibilityValue(model.currencyCode)
                .accessibilityHint("Choose the currency")
                .accessibilityIdentifier("expense-currency")
            }
    }

    /// The amount as money, which VoiceOver reads as dollars and cents, or what is typed so far.
    /// A refund says "minus", as the figure shows its sign.
    private var spokenAmount: String {
        if model.amountText.isEmpty { return String(localized: "Empty") }
        return model.total.map { SignedAmount.spoken($0, locale: locale) } ?? shown
    }

    /// Currency symbols already looked up, by locale and currency, so a keypress never builds a formatter.
    @MainActor private static var symbols: [String: String] = [:]

    private var symbol: String {
        let key = locale.identifier + "|" + model.currencyCode
        if let cached = Self.symbols[key] { return cached }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .currency
        formatter.currencyCode = model.currencyCode
        let symbol = formatter.currencySymbol ?? model.currencyCode
        Self.symbols[key] = symbol
        return symbol
    }

    @ViewBuilder
    private var conversion: some View {
        if let converted = model.convertedTotal {
            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    Text("About")
                    // a refund converts to money back, so it keeps its minus sign
                    SignedAmount(money: converted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .layoutPriority(1)
                    if let rate = model.rateText { Text("(\(rate))") }
                }
                // an old or later rate says so, so the converted figure isn't taken as that day's
                if let day = rateDay {
                    Text("Rate from \(ListDates.day(day, locale: locale))")
                }
            }
            .font(.footnote)
            .foregroundStyle(Ink.secondary)
            .accessibilityElement(children: .combine)
        } else if model.isFindingRate {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Getting the exchange rate…").font(.footnote).foregroundStyle(Ink.secondary)
            }
        } else if model.lacksRate {
            Text("No exchange rate for \(model.currencyCode) yet. The amount stays in \(model.currencyCode).")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
        }
    }
}
