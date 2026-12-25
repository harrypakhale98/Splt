import SpltCore
import SwiftUI
import WidgetKit

// MARK: Timeline

struct BalanceEntry: TimelineEntry {
    let date: Date
    /// Nil before the app has saved one, which happens the first time it opens after an update.
    var snapshot: BalanceWidgetSnapshot?
}

/// Reads what the app last saved. The app reloads the widget whenever that changes, so there is no schedule.
struct BalanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> BalanceEntry {
        Self.sample
    }

    func getSnapshot(in context: Context, completion: @escaping (BalanceEntry) -> Void) {
        completion(context.isPreview ? Self.sample : current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BalanceEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .never))
    }

    private func current() -> BalanceEntry {
        BalanceEntry(date: Date(), snapshot: BalanceWidgetSnapshot.load(from: PaymentInboxFile.sharedDefaults))
    }

    /// Made-up people and amounts for the widget gallery and previews.
    static let sample: BalanceEntry = {
        func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }
        func friend(_ name: String, _ initials: String, _ cents: Int64, _ color: BalanceWidgetSnapshot.PersonColor) -> BalanceWidgetSnapshot.Friend {
            .init(id: UUID(), name: name, balance: [usd(cents)], initials: initials, color: color)
        }
        // three of the app's person hues: plum, indigo, sienna
        return BalanceEntry(date: Date(), snapshot: BalanceWidgetSnapshot(
            owedToYou: [usd(14_250)], youOwe: [usd(3_800)],
            friends: [
                friend("Sam Rivera", "SR", 9_000, .init(lightFill: 0x96437F, lightText: 0xFFFFFF, darkFill: 0xDD9CCB, darkText: 0x0E0E12)),
                friend("Priya Nair", "PN", 5_250, .init(lightFill: 0x4B55A0, lightText: 0xFFFFFF, darkFill: 0xA3A9E8, darkText: 0x0E0E12)),
                friend("Jo Park", "JP", -3_800, .init(lightFill: 0xA85510, lightText: 0xFFFFFF, darkFill: 0xE3A26A, darkText: 0x0E0E12)),
            ],
            strip: [
                .init(lightFill: 0x96437F, lightText: 0xFFFFFF, darkFill: 0xDD9CCB, darkText: 0x0E0E12),
                .init(lightFill: 0x4B55A0, lightText: 0xFFFFFF, darkFill: 0xA3A9E8, darkText: 0x0E0E12),
                .init(lightFill: 0xA85510, lightText: 0xFFFFFF, darkFill: 0xE3A26A, darkText: 0x0E0E12),
            ],
            stripWeights: [9_000, 5_250, 3_800]
        ))
    }()
}

// MARK: Widget

struct BalanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SpltWidgetKind.balance, provider: BalanceProvider()) { entry in
            BalanceWidgetView(entry: entry)
        }
        .configurationDisplayName("Your Balance")
        .description("Where you stand with friends, as on the Friends tab, and who you have the most money with.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

struct BalanceWidgetView: View {
    /// What the widget covers, while there is no figure for the words above it to lead into.
    static let scope: LocalizedStringKey = "With friends"
    /// Shown in place of the balance before the app has saved one, and while the Face ID lock is on.
    static let hiddenNote: LocalizedStringKey = "Open Splt to see your balance."

    let entry: BalanceEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.redactionReasons) private var redactionReasons

    /// What can be shown: nothing before the app has saved, or while the Face ID lock is on.
    private var shown: BalanceWidgetSnapshot? {
        guard let snapshot = entry.snapshot, !snapshot.hidesDetails else { return nil }
        return snapshot
    }

    var body: some View {
        content
            .widgetURL(SpltWidgetKind.friendsURL)
            .containerBackground(for: .widget) {
                if family == .systemSmall || family == .systemMedium { Ink.paper }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryInline:
            if let shown {
                Text(inlineText(shown)).privacySensitive()
            } else {
                Text(Self.hiddenNote)
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                words(shown)
                    .font(.caption)
                    .widgetAccentable()
                if let shown {
                    figure(shown, size: 22)
                        .privacySensitive()
                    if let others = otherAmounts(shown) {
                        Text(others)
                            .font(.caption2)
                            .monospacedDigit()
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .privacySensitive()
                    }
                } else {
                    Text(Self.hiddenNote)
                        .font(.body)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(alignment: .top, spacing: 16) {
                // the rows already say who owes what, so the number stands with the strip instead of the sentence
                summary(heroSize: 34, withRows: !(shown?.friends.isEmpty ?? true))
                if let shown, !shown.friends.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.friends.enumerated()), id: \.element.id) { index, friend in
                            if index > 0 { Divider().overlay(Ink.hairline) }
                            FriendRow(friend: friend, unitValues: shown.unitValues)
                        }
                        Spacer(minLength: 0)
                    }
                    // names come first: the big number shrinks a little before a name is cut short
                    .frame(maxWidth: 196, maxHeight: .infinity, alignment: .topLeading)
                    .layoutPriority(1)
                }
            }
        default:
            summary(heroSize: 34, withRows: false)
        }
    }

    /// The hero of the Friends tab, small: words that say which way the money goes and one big number, with no plus
    /// or minus. Then a quiet sentence when there is more to say, and beside the friend rows, the strip of who the
    /// money is between.
    private func summary(heroSize: CGFloat, withRows: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            words(shown)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let shown {
                Spacer(minLength: 0)
                figure(shown, size: heroSize)
                    .foregroundStyle(Ink.text)
                    .privacySensitive()
                if let sentence = withRows ? otherAmounts(shown) : sentence(shown) {
                    Text(sentence)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        .privacySensitive()
                }
                // right under the number, as under the Friends tab hero
                if withRows, !shown.strip.isEmpty {
                    ShareStrip(
                        colors: shown.strip.map { Ink.dynamic(light: $0.lightFill, dark: $0.darkFill) },
                        weights: shown.stripWeights, isGrooved: true
                    )
                    .widgetAccentable()
                    .padding(.top, 6)
                }
            } else {
                Spacer(minLength: 0)
                Text(Self.hiddenNote)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// "Friends owe you" or "You owe friends", which read on into the figure. Without one, or while iOS hides the
    /// figure, only what the widget covers: which way the money goes is as private as how much.
    private func words(_ snapshot: BalanceWidgetSnapshot?) -> Text {
        guard !redactionReasons.contains(.privacy), let primary = snapshot?.position.primary else { return Text(Self.scope) }
        return Text(NetPosition.friendsWords(isOwed: primary.isPositive))
    }

    /// The figure, or "All settled up" in its place, pressed into the paper as in the app. Only in full color:
    /// a tinted Home Screen and the Lock Screen draw in one color, where the lit lip would blur the digits.
    @ViewBuilder
    private func figure(_ snapshot: BalanceWidgetSnapshot, size: CGFloat) -> some View {
        if renderingMode == .fullColor {
            plainFigure(snapshot, size: size).letterpress()
        } else {
            plainFigure(snapshot, size: size)
        }
    }

    @ViewBuilder
    private func plainFigure(_ snapshot: BalanceWidgetSnapshot, size: CGFloat) -> some View {
        if let primary = snapshot.position.primary {
            Text(MoneyFormatting.magnitudeString(primary))
                .font(Typeface.hero(size: size))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .widgetAccentable()
        } else {
            Text(snapshot.position.settledTitle)
                .font(Typeface.hero(size: size * 0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
    }

    /// The figures in other currencies as one sentence, "You owe €15.00.", since a line each as in the app doesn't fit.
    private func otherAmounts(_ snapshot: BalanceWidgetSnapshot) -> String? {
        let others = snapshot.position.others
        guard !others.isEmpty else { return nil }
        return NetPosition.sentence(owedToYou: others.filter(\.isPositive), youOwe: others.filter { !$0.isPositive })
    }

    /// What the figure leaves out: both sides when it is what is left of them, else the other currencies. Nil when
    /// the words and the figure already say it all.
    private func sentence(_ snapshot: BalanceWidgetSnapshot) -> String? {
        if snapshot.position.primary == nil || NetPosition.netsSomething(owedToYou: snapshot.owedToYou, youOwe: snapshot.youOwe) {
            return NetPosition.sentence(owedToYou: snapshot.owedToYou, youOwe: snapshot.youOwe)
        }
        return otherAmounts(snapshot)
    }

    /// The hero's words, short: "You're owed $508.65".
    private func inlineText(_ snapshot: BalanceWidgetSnapshot) -> String {
        guard let primary = snapshot.position.primary else { return snapshot.position.settledTitle }
        let amount = MoneyFormatting.magnitudeString(primary)
        return primary.minorUnits > 0 ? String(localized: "You're owed \(amount)") : String(localized: "You owe \(amount)")
    }
}

/// A friend as the Friends tab lists them: their avatar, their name, and the amount in the colour of its
/// direction. The widget has no sections, so the Friends tab's caption under the name says which way it goes.
private struct FriendRow: View {
    let friend: BalanceWidgetSnapshot.Friend
    /// What one unit of each currency is worth, so the row leads with the currency the app would.
    var unitValues: [String: Double] = [:]
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        Link(destination: SpltWidgetKind.friendURL(friend.id)) {
            HStack(spacing: 8) {
                avatar
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    // the full name when it fits, else the first name, as the split bar and orbit shorten names
                    ViewThatFits(in: .horizontal) {
                        Text(friend.name)
                        Text(firstName)
                    }
                    .font(.subheadline)
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    if let lead {
                        Text(caption(for: lead))
                            .font(.caption2)
                            .foregroundStyle(Ink.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let lead {
                    Text(MoneyFormatting.magnitudeString(lead))
                        .font(Typeface.figure)
                        // red or green would still say which way it goes under iOS's cover
                        .foregroundStyle(redactionReasons.contains(.privacy) ? Ink.secondary : Ink.direction(of: lead.minorUnits))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(.vertical, 4)
            .privacySensitive()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
        }
    }

    /// Initials on their person color, as `AvatarView` draws them. A tinted Home Screen paints the disc and
    /// its letters one color, so there the disc becomes a ring and the initials stay readable.
    @ViewBuilder
    private var avatar: some View {
        let diameter: CGFloat = 24
        let initials = Text(friend.initials).font(.system(size: 9.6, weight: .medium))
        if renderingMode == .fullColor {
            Circle()
                .fill(Ink.dynamic(light: friend.color.lightFill, dark: friend.color.darkFill))
                .frame(width: diameter, height: diameter)
                .solidDisc(diameter: diameter)
                .overlay { initials.foregroundStyle(Ink.dynamic(light: friend.color.lightText, dark: friend.color.darkText)) }
        } else {
            Circle()
                .strokeBorder(.secondary, lineWidth: 1)
                .frame(width: diameter, height: diameter)
                .overlay { initials }
        }
    }

    /// "Maya Chen" becomes "Maya".
    private var firstName: String {
        friend.name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? friend.name
    }

    /// The currency with the most money in it, by its worth when every currency has a rate.
    private var lead: Money? {
        let weight = NetPosition.weigher(for: friend.balance, unitValues: unitValues)
        return friend.balance.max { weight($0) < weight($1) }
    }

    /// The Friends tab's captions.
    private func caption(for money: Money) -> String {
        money.minorUnits > 0 ? String(localized: "owes you") : String(localized: "you owe")
    }

    /// As VoiceOver reads a Friends tab row: "Maya Chen, owes you $511.85".
    private var accessibilityText: String {
        let lines = friend.balance.map { money in
            let amount = MoneyFormatting.magnitudeString(money)
            return money.minorUnits > 0 ? String(localized: "owes you \(amount)") : String(localized: "you owe \(amount)")
        }
        return "\(friend.name), " + ListFormatter.localizedString(byJoining: lines)
    }
}

#Preview("Medium", as: .systemMedium) {
    BalanceWidget()
} timeline: {
    BalanceProvider.sample
    BalanceEntry(date: Date(), snapshot: BalanceWidgetSnapshot())
    BalanceEntry(date: Date(), snapshot: .hidden)
}
