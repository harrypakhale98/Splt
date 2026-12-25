import PhotosUI
import SpltCore
import SwiftUI

enum FormSheet: String, Identifiable {
    case category, date, note, receipt, repeating, currency, more
    /// The receipt items alone, opened from the items tray.
    case items
    /// Who is in the split, opened from "Edit People".
    case people

    var id: String { rawValue }
}

/// The options under the split, centered: category, date, receipt and More. Currency, note and repeat
/// live in More and join the row only once they are set, so the row fits on screen until there is
/// something to show. It wraps rather than scrolling sideways.
struct FormChipsRow: View {
    let model: ExpenseFormModel
    var open: (FormSheet) -> Void

    @State private var showsScanner = false
    @State private var showsPhotos = false
    @State private var pickedPhoto: PhotosPickerItem?

    var body: some View {
        FlowLayout(spacing: 20, alignment: .center) {
            chip(.category, model.category.title, model.category.symbolName, isAutomatic: model.category == model.autoCategory)
            if !model.isEditingRecurring {
                chip(.date, dateText, "calendar", isAutomatic: model.filledFields.contains(.date))
            }
            if model.canAttachReceipt {
                receiptChip
            }
            if model.currencyCode != model.groupCurrencyCode {
                chip(
                    .currency, model.currencyCode, "coloncurrencysign.circle",
                    isAutomatic: model.filledFields.contains(.currency)
                )
            }
            if !model.note.isEmpty {
                chip(.note, String(localized: "Note added"), "note.text")
            }
            if let frequency = model.repeatChoice.frequency, showsRepeat {
                chip(.repeating, frequency.shortTitle, "repeat")
            }
            chip(.more, String(localized: "More"), "ellipsis")
        }
        .frame(maxWidth: .infinity)
        .fullScreenCover(isPresented: $showsScanner) {
            DocumentCameraView(
                onFinish: { pages in
                    showsScanner = false
                    Task { await model.importReceipt(pageImages: pages) }
                },
                onCancel: { showsScanner = false },
                onFail: {
                    showsScanner = false
                    model.scannerFailed()
                }
            )
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showsPhotos, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task { await model.importReceipt { try? await item.loadTransferable(type: Data.self) } }
        }
    }

    /// With no receipt yet, a menu straight to the camera or the photo library; once one is attached,
    /// the sheet that shows it and can remove or replace it.
    @ViewBuilder
    private var receiptChip: some View {
        if model.isScanning {
            // Save waits for the scan, so a slow one can be given up here
            Menu {
                Button("Cancel", systemImage: "xmark") { model.cancelScan() }
            } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Reading…")
                }
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reading the receipt")
            .accessibilityIdentifier("chip-reading")
        } else if model.receipt.isEmpty {
            Menu {
                if DocumentCameraView.isSupported {
                    Button("Scan Receipt", systemImage: "doc.viewfinder") { showsScanner = true }
                }
                Button("Choose Receipt Photo", systemImage: "photo.on.rectangle") { showsPhotos = true }
            } label: {
                chipLabel(String(localized: "Receipt"), "doc.text.viewfinder")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Receipt")
            .accessibilityHint("Scan a receipt or choose a photo of one, to split it by item")
            .accessibilityIdentifier("chip-receipt")
        } else {
            chip(.receipt, String(localized: "Receipt added"), "doc.text.image.fill")
        }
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
        return ListDates.day(model.date)
    }

    /// `isAutomatic` marks a value Splt filled in by itself with a small sparkle, so it is easy to check.
    private func chip(_ sheet: FormSheet, _ title: String, _ symbol: String, isAutomatic: Bool = false) -> some View {
        Button { open(sheet) } label: {
            chipLabel(title, symbol, isAutomatic: isAutomatic)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isAutomatic ? Text("Picked automatically") : Text(""))
        .accessibilityIdentifier("chip-\(sheet.rawValue)")
    }
}

extension FormChipsRow {
    /// One chip's look, shared by the buttons and the receipt menu so they sit as one row.
    fileprivate func chipLabel(_ title: String, _ symbol: String, isAutomatic: Bool = false) -> some View {
        HStack(spacing: 4) {
            Label(title, systemImage: symbol)
            if isAutomatic { FilledSparkle() }
        }
        .font(.subheadline)
        .foregroundStyle(Ink.text)
        .lineLimit(1)
        .frame(minHeight: 44)
        .contentShape(.rect)
        .motion(Motion.quick, value: isAutomatic)
    }
}

/// The small sparkle beside a value Splt filled in by itself. Its button says "Picked automatically" to VoiceOver.
struct FilledSparkle: View {
    var body: some View {
        Image(systemName: "sparkles")
            .font(.caption2)
            .foregroundStyle(Ink.secondary)
            .accessibilityHidden(true)
            .motionTransition(.opacity)
    }
}

extension RecurrenceFrequency {
    var shortTitle: String {
        switch self {
        case .daily: String(localized: "Daily")
        case .weekly: String(localized: "Weekly")
        case .biweekly: String(localized: "Every 2 Weeks")
        case .semiMonthly: String(localized: "Twice a Month")
        case .monthly: String(localized: "Monthly")
        case .quarterly: String(localized: "Quarterly")
        case .yearly: String(localized: "Yearly")
        }
    }
}
