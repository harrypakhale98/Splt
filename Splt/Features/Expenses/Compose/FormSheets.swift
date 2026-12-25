import PhotosUI
import SpltCore
import SwiftUI

/// The small sheets behind the chips.
struct FormSheetContent: View {
    @Bindable var model: ExpenseFormModel
    let sheet: FormSheet
    var onDone: () -> Void

    var body: some View {
        NavigationStack {
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onDone)
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch sheet {
        case .category:
            CategorySheet(model: model, onDone: onDone).navigationTitle("Category")
        case .date:
            DateSheet(model: model, onDone: onDone).navigationTitle("Date")
        case .note:
            NoteSheet(model: model).navigationTitle("Note")
        case .receipt:
            ReceiptSheet(model: model, onDone: onDone).navigationTitle("Receipt")
        case .repeating:
            Form { RepeatSection(model: model) }.paperBackground().navigationTitle("Repeat")
        case .currency:
            ExpenseCurrencyPicker(
                selection: Binding(get: { model.currencyCode }, set: { model.changeCurrency(to: $0) }),
                groupCurrencyCode: model.groupCurrencyCode
            )
        case .more:
            MoreOptionsSheet(model: model).navigationTitle("More")
        case .items:
            Form { ItemizedSplitEditor(model: model) }.paperBackground().navigationTitle("Items")
        case .people:
            PeopleSheet(model: model).navigationTitle("People")
        }
    }
}

/// Half the screen for the short sheets, and all of it for the two long lists.
struct FormSheetHeight: ViewModifier {
    let sheet: FormSheet

    @ViewBuilder
    func body(content: Content) -> some View {
        switch sheet {
        case .currency, .more: content.presentationDetents([.large])
        case .category, .date, .note, .receipt, .repeating, .items, .people: content.halfHeightSheet()
        }
    }
}

private struct CategorySheet: View {
    let model: ExpenseFormModel
    var onDone: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    /// At accessibility sizes each category gets the full width, so its name does not break mid word.
    private var columns: [GridItem] {
        [typeSize.isAccessibilitySize ? GridItem(.flexible()) : GridItem(.adaptive(minimum: 88), spacing: 8)]
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(ExpenseCategory.allCases, id: \.self) { category in
                    let selected = category == model.category
                    Button {
                        model.pickCategory(category)
                        onDone()
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: category.symbolName).font(.title2)
                            Text(category.title).font(.caption.weight(.medium)).lineLimit(typeSize.isAccessibilitySize ? nil : 2).multilineTextAlignment(.center)
                            if category == model.suggestedCategory, !selected {
                                Text("Suggested").font(.caption2).foregroundStyle(Ink.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 72)
                        .padding(.vertical, 6)
                        .foregroundStyle(selected ? Ink.paper : Ink.text)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: Depth.controlRadius, style: .continuous).fill(Ink.text)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: Depth.controlRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(12)
            // one card for the grid, as for a group's symbols
            .cardSurface()
            .padding(Depth.pageMargin)
        }
        .paperBackground()
    }
}

private struct DateSheet: View {
    @Bindable var model: ExpenseFormModel
    var onDone: () -> Void

    var body: some View {
        // the calendar is taller than the medium height on small phones
        ScrollView {
            DatePicker("Date", selection: $model.date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding(.horizontal, Depth.paperMargin)
        }
        .scrollBounceBehavior(.basedOnSize)
        .paperBackground()
        // Picking a day is the whole job, as with a category. Paging months leaves the date alone.
        .onChange(of: model.date) { onDone() }
    }
}

private struct NoteSheet: View {
    @Bindable var model: ExpenseFormModel
    @FocusState private var isFocused: Bool

    var body: some View {
        // a card's row, as the note is in More
        Form {
            Section {
                RaisedRows {
                    TextField("Note", text: $model.note, prompt: Text("Add a note"), axis: .vertical)
                        .lineLimit(3...10)
                        .focused($isFocused)
                }
            }
            .raisedSection()
        }
        .paperBackground()
        .onAppear { isFocused = true }
    }
}

private struct ReceiptSheet: View {
    let model: ExpenseFormModel
    var onDone: () -> Void

    @State private var sheetHeight: CGFloat = 0

    var body: some View {
        // centered when it fits; with a receipt on a small phone it is taller than the medium height, so it scrolls
        ScrollView {
            VStack(spacing: 20) {
                if model.receipt.isEmpty {
                    Text("Scan a receipt to split it by item.")
                        .font(.subheadline)
                        .foregroundStyle(Ink.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    ReceiptThumbnail(
                        fileName: model.receipt.storedFileName, pendingImage: model.receipt.pendingImage,
                        store: model.dependencies.receipts, side: 160
                    )
                    Button(role: .destructive, action: model.clearReceipt) {
                        Text("Remove Receipt").foregroundStyle(Ink.owe)
                    }
                }
                HStack(spacing: 12) {
                    ReceiptActions(model: model)
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(ReceiptActionButtonStyle())
                }
                if model.isScanning {
                    HStack {
                        ProgressView()
                        Text("Reading the receipt…")
                            .foregroundStyle(Ink.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: sheetHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { sheetHeight = $0 }
        .paperBackground()
        .onChange(of: model.isScanning) { was, now in
            if was, !now { onDone() }
        }
    }
}

/// A receipt action on its own rather than in a card's row, which would give it a tap's height.
private struct ReceiptActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct MoreOptionsSheet: View {
    @Bindable var model: ExpenseFormModel

    /// What people come here for first, the currency, a note, the receipt and repeating, sits at the top;
    /// who paid and the split, which the main screen already shows, follow in full.
    var body: some View {
        Form {
            DetailsSection(model: model)
            if FormChipsRow.showsRepeat(for: model) {
                RepeatSection(model: model)
            }
            PayerSection(model: model)
            SplitSection(model: model)
        }
        .paperBackground()
    }
}

/// Everyone in the group with a switch for whether they are in the split, and Everyone or None at the top.
/// It is the one place to take someone out, whatever the bar looks like.
private struct PeopleSheet: View {
    let model: ExpenseFormModel

    private var allIn: Bool { model.participants.count == model.members.count }

    var body: some View {
        let ids = model.members.map(\.id)
        Form {
            Section {
                RaisedRows {
                    ForEach(model.members) { person in
                        PersonSwitch(
                            person: person, name: model.displayName(for: person.id), members: ids,
                            isOn: model.participants.contains(person.id)
                        ) {
                            // the bar above the sheet moves as it does when someone is tapped on it
                            Motion.perform(Motion.snappy) { model.toggleParticipant(person.id) }
                        }
                    }
                }
            } header: {
                HStack(alignment: .firstTextBaseline) {
                    SectionHeader("In the split")
                    Spacer()
                    Button(allIn ? "None" : "Everyone") {
                        Haptics.play(.tick)
                        Motion.perform(Motion.snappy) {
                            if allIn { model.participants = [] } else { model.selectEveryone() }
                        }
                    }
                    .headerActionStyle()
                    .accessibilityIdentifier("people-everyone")
                }
                .paperHeader(hasAction: true)
            }
            .raisedSection()
        }
        .paperBackground()
    }
}
