import SpltCore
import SwiftUI

/// The one big number of a screen: serif numerals that roll when the value changes.
struct HeroAmount: View {
    let money: Money
    var showsSign = true
    /// Defaults to the primary text color. Never use color as the only sign of direction.
    var tint: Color?
    /// Whether a sign says who owes whom. Off for what something came to, where a minus is money back,
    /// such as a refund: VoiceOver then says "minus" rather than "You owe".
    private var isBalance = true

    /// The hero's size at the default text size, and the most it grows to with larger text.
    static let baseSize: CGFloat = 52
    static let maxSize: CGFloat = 80

    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = HeroAmount.baseSize
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ money: Money, showsSign: Bool = true, tint: Color? = nil) {
        self.money = money
        self.showsSign = showsSign
        self.tint = tint
    }

    /// What something came to: an expense's total, or your share of the spending. It shows a minus sign,
    /// and VoiceOver says "minus", only when it is money back.
    init(cost money: Money) {
        self.money = money
        showsSign = money.isNegative
        isBalance = false
    }

    var body: some View {
        Text(MoneyFormatting.string(money, locale: locale, showsSign: showsSign))
            .font(Typeface.hero(size: min(size, Self.maxSize)))
            .monospacedDigit()
            .foregroundStyle(tint ?? Ink.text)
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .contentTransition(.numericText(value: Double(money.minorUnits)))
            // rolls smoothly by itself, but a change that brings its own animation, such as the
            // settle roll, keeps it rather than being overridden
            .transaction(value: money) { transaction in
                if transaction.animation == nil {
                    transaction.animation = Motion.animation(Motion.smooth, reduceMotion: reduceMotion)
                }
            }
            .letterpress()
            .accessibilityLabel(spokenText(locale: locale))
    }

    func spokenText(locale: Locale) -> String {
        guard isBalance else { return SignedAmount.spoken(money, locale: locale) }
        return showsSign ? MoneyLabel.spokenBalance(money, locale: locale) : MoneyFormatting.magnitudeString(money, locale: locale)
    }
}

#Preview {
    VStack(spacing: 24) {
        HeroAmount(Money(minorUnits: 12_850, currencyCode: "USD"))
        HeroAmount(Money(minorUnits: -4_075, currencyCode: "EUR"))
        HeroAmount(Money(minorUnits: 0, currencyCode: "USD"))
    }
    .padding()
}
