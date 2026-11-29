import SpltCore
import SwiftUI

enum FormSheet: String, Identifiable {
    case category, date, note, receipt, repeating, currency, more
    /// The receipt items alone, opened from the items tray.
    case items
    /// Who is in the split, opened from "Edit people".
    case people

    var id: String { rawValue }
}

/// The options under the split: category, date and More. Currency, note, receipt and repeat live in
/// More, and join the row only once they are set, so the row fits on screen until there is
/// something to show. It wraps rather than scrolling sideways.
struct FormChipsRow: View {
    let model: ExpenseFormModel
    var open: (FormSheet) -> Void

    var body: some View {
        FlowLayout(spacing: 20) {
            chip(.category, model.category.title, model.category.symbolName, isAutomatic: model.category == model.autoCategory)
            if !model.isEditingRecurring {
                chip(.date, dateText, "calendar")
            }
            if model.currencyCode != model.groupCurrencyCode {
                chip(.currency, model.currencyCode, "coloncurrencysign.circle")
            }
            if !model.note.isEmpty {
                chip(.note, String(localized: "Note added"), "note.text")
            }
            if model.canAttachReceipt, !model.receipt.isEmpty {
                chip(.receipt, String(localized: "Receipt added"), "doc.text.image.fill")
            }
            if let frequency = model.repeatChoice.frequency, showsRepeat {
                chip(.repeating, frequency.shortTitle, "repeat")
            }
            chip(.more, String(localized: "More"), "ellipsis")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Repeat is offered for a new expense and for a recurring one being edited.
    static func showsRepeat(for model: ExpenseFormModel) -> Bool {
        if case .add = model.mode { return true }
        return model.isEditingRecurring
    }

    private var showsRepeat: Bool { Self.showsRepeat(for: model) }

    private var dateText: String {
        if Calendar.current.isDateInToday(model.date) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(model.date) { return String(localized: "Yesterday") }
        return model.date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// `isAutomatic` marks a value Splt filled in by itself with a small sparkle, so it is easy to check.
    private func chip(_ sheet: FormSheet, _ title: String, _ symbol: String, isAutomatic: Bool = false) -> some View {
        Button { open(sheet) } label: {
            HStack(spacing: 4) {
                Label(title, systemImage: symbol)
                if isAutomatic {
                    Image(systemName: "sparkles")
                        .font(.caption2)
                        .foregroundStyle(Ink.secondary)
                        .transition(.opacity)
                }
            }
            .font(.subheadline)
            .foregroundStyle(Ink.text)
            .lineLimit(1)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .animation(.default, value: isAutomatic)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isAutomatic ? Text("Picked automatically") : Text(""))
        .accessibilityIdentifier("chip-\(sheet.rawValue)")
    }
}

extension RecurrenceFrequency {
    var shortTitle: String {
        switch self {
        case .daily: String(localized: "Daily")
        case .weekly: String(localized: "Weekly")
        case .biweekly: String(localized: "Every 2 weeks")
        case .semiMonthly: String(localized: "Twice a month")
        case .monthly: String(localized: "Monthly")
        case .quarterly: String(localized: "Quarterly")
        case .yearly: String(localized: "Yearly")
        }
    }
}
