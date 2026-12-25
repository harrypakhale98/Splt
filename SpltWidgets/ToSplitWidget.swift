import SpltCore
import SwiftUI
import WidgetKit

// MARK: Timeline

struct ToSplitEntry: TimelineEntry {
    let date: Date
    let count: Int
    /// Newest first, as many as the medium size shows.
    var payments: [PendingPayment] = []
    /// A trip that ended lately, offered first as in the app.
    var wrapUp: ToSplitSnapshot.WrapUp?
    /// The group each payment would go to, for the caption.
    var targets: [UUID: String] = [:]
    /// The Face ID lock is on: the count only, never what was bought.
    var hidesDetails = false
}

/// Works out what waits from the inbox file, using what the app last decided about each payment.
/// The timeline steps on as payments turn a week old and wrap-ups end, so it stays right while the app is closed.
struct ToSplitProvider: TimelineProvider {
    static let mostShown = 2

    func placeholder(in context: Context) -> ToSplitEntry {
        Self.sample()
    }

    /// Made-up payments for the widget gallery and previews.
    static func sample(now: Date = Date()) -> ToSplitEntry {
        func sample(_ merchant: String, _ minorUnits: Int64, hoursAgo: Double, _ source: PendingPayment.Source) -> PendingPayment {
            PendingPayment(
                id: UUID(), merchant: merchant, amount: Money(minorUnits: minorUnits, currencyCode: "USD"),
                date: now.addingTimeInterval(-hoursAgo * 3_600), source: source
            )
        }
        return ToSplitEntry(
            date: now, count: 3,
            payments: [sample("Blue Bottle", 1_240, hoursAgo: 2, .wallet), sample("Taqueria", 6_480, hoursAgo: 20, .text),
                       sample("Uber", 2_315, hoursAgo: 30, .screenshot)]
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (ToSplitEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entries(from: Date())[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ToSplitEntry>) -> Void) {
        // asks again after the last hourly entry, so captions keep moving while the app stays closed
        completion(Timeline(entries: entries(from: Date()), policy: .atEnd))
    }

    private func entries(from now: Date) -> [ToSplitEntry] {
        let pending = PaymentInboxFile.shared.read().pending
        let snapshot = ToSplitSnapshot.load(from: PaymentInboxFile.sharedDefaults)
        // every hour for a day as well, so "2 hours ago" and "yesterday" stay true while the app is closed
        let moments = snapshot.timelineMoments(in: pending, from: now)
        return moments.map { moment in
            let toSplit = snapshot.toSplit(in: pending, at: moment)
            return ToSplitEntry(
                date: moment,
                count: toSplit.count,
                payments: snapshot.hidesDetails ? [] : Array(toSplit.prefix(Self.mostShown)),
                wrapUp: snapshot.hidesDetails ? nil : snapshot.wrapUps(in: pending, at: moment).first,
                targets: snapshot.hidesDetails ? [:] : snapshot.targets,
                hidesDetails: snapshot.hidesDetails
            )
        }
    }
}

// MARK: Widget

struct ToSplitWidget: Widget {
    /// The one mark for To Split, on the Lock Screen and the Split Last Payment control: things waiting here.
    /// Not `wallet.pass`, `message` or `photo`, which only ever say where a payment came from.
    static let symbol = "tray.full"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SpltWidgetKind.inbox, provider: ToSplitProvider()) { entry in
            ToSplitWidgetView(entry: entry)
        }
        .configurationDisplayName("To Split")
        .description("The payments waiting to be split. Mark one as yours without opening Splt.")
        // each size says something the others don't: the Lock Screen how many, the Home Screen which ones.
        // Your Balance has the inline slot, and a bare count or a longer list on the Home Screen added nothing.
        .supportedFamilies([.accessoryCircular, .systemMedium])
    }
}

struct ToSplitWidgetView: View {
    let entry: ToSplitEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .widgetURL(SpltWidgetKind.activityURL)
            .containerBackground(for: .widget) {
                if family == .systemMedium { Ink.paper }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if entry.count == 0 {
                    Image(systemName: "checkmark")
                        .font(.title3)
                } else {
                    VStack(spacing: 0) {
                        Text("\(entry.count)")
                            .font(Typeface.hero(size: 22))
                            .monospacedDigit()
                            .widgetAccentable()
                        Image(systemName: ToSplitWidget.symbol)
                            .font(.caption2)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(countSentence)
        default:
            list
        }
    }

    private var countSentence: String {
        entry.count == 0
            ? String(localized: "Nothing to split")
            // a plain String keeps the brackets of the plural, so it goes through AttributedString
            : String(AttributedString(localized: "^[\(entry.count) payment](inflect: true) to split").characters)
    }

    // MARK: Medium

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            // the app's section header: no symbol, which only ever marks where a payment came from
            Text("To Split")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .padding(.bottom, 4)
            if entry.hidesDetails {
                Spacer(minLength: 0)
                Text(countSentence)
                    .font(Typeface.heading)
                    .foregroundStyle(Ink.text)
                if entry.count > 0 {
                    Text("Open Splt to see them.")
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                }
                Spacer(minLength: 0)
            } else if entry.count == 0, entry.wrapUp == nil {
                Spacer(minLength: 0)
                Text("Nothing to split")
                    .font(Typeface.heading)
                    .foregroundStyle(Ink.text)
                Text("Payments you catch wait here.")
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                Spacer(minLength: 0)
            } else {
                let payments = Array(entry.payments.prefix(ToSplitProvider.mostShown - (entry.wrapUp == nil ? 0 : 1)))
                if let wrapUp = entry.wrapUp {
                    WrapUpRow(wrapUp: wrapUp)
                    if !payments.isEmpty { Divider().overlay(Ink.hairline) }
                }
                ForEach(Array(payments.enumerated()), id: \.element.id) { index, payment in
                    if index > 0 { Divider().overlay(Ink.hairline) }
                    PaymentRow(payment: payment, target: entry.targets[payment.id], now: entry.date)
                }
                Spacer(minLength: 0)
                let more = entry.count - payments.count
                if more > 0 {
                    Text("^[\(more) more](inflect: true) in Splt")
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One payment, laid out like a To Split row in the app, with the one action that needs no app.
private struct PaymentRow: View {
    let payment: PendingPayment
    /// The group the app would split it into, as the list's caption names it.
    let target: String?
    /// When the row is shown, so "yesterday" is said as the app would say it then.
    let now: Date

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            // each side brings its own height, so Mine can be a full 44 points tall without making the row taller
            Link(destination: SpltWidgetKind.paymentURL(payment.id)) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol)
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(payment.merchant)
                            .font(.subheadline)
                            .foregroundStyle(Ink.text)
                            .lineLimit(1)
                            .privacySensitive()
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(Ink.secondary)
                            .lineLimit(1)
                            .privacySensitive()
                    }
                    Spacer(minLength: 4)
                    Text(MoneyFormatting.magnitudeString(payment.amount))
                        .font(Typeface.figure)
                        .foregroundStyle(Ink.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .layoutPriority(1)
                        .privacySensitive()
                }
                // a point less than the wrap-up row, since the amount stands taller than the shop's name
                .padding(.vertical, 5)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(payment.merchant), \(MoneyFormatting.magnitudeString(payment.amount)), \(caption)")
                .accessibilityHint("Opens the expense, filled in.")
            }
            // the app's swipe action for the same thing: "Mine", with the person symbol
            // quiet like the app's secondary buttons: a hairline outline, no fill, so the amounts read first
            Button(intent: NotSharedIntent(paymentID: payment.id)) {
                Label("Mine", systemImage: "person")
                    .font(.caption)
                    .foregroundStyle(Ink.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .overlay { Capsule().strokeBorder(Ink.hairline) }
                    // the capsule stays small; the tap area around it reaches 44 points
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mine: \(payment.merchant)")
        }
    }

    /// The list's caption: "2 hours ago · Lisbon", "Nov 14 · Lisbon", or just when it was paid when there is no group to suggest.
    private var caption: String {
        let when = PaymentWhen.text(for: payment, now: now)
        guard let target else { return when }
        return String(localized: "\(when) · \(target)")
    }

    private var symbol: String {
        switch payment.source {
        case .wallet: "wallet.pass"
        case .text: "message"
        case .screenshot: "photo"
        }
    }
}

/// A trip that ended lately, as the app offers it at the top of To Split.
private struct WrapUpRow: View {
    let wrapUp: ToSplitSnapshot.WrapUp

    var body: some View {
        // opens the sheet the same row opens in the app
        Link(destination: SpltWidgetKind.wrapUpURL(wrapUp.groupID)) {
            HStack(spacing: 8) {
                Image(systemName: "suitcase.rolling")
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Wrap Up \(wrapUp.tripName)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Ink.text)
                        .lineLimit(1)
                        .privacySensitive()
                    Text("^[\(wrapUp.paymentIDs.count) payment](inflect: true) from the trip, split in one go")
                        .font(.caption)
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the trip's payments.")
        }
    }
}

#Preview("Medium", as: .systemMedium) {
    ToSplitWidget()
} timeline: {
    ToSplitProvider.sample()
    ToSplitEntry(date: Date(), count: 0)
}
