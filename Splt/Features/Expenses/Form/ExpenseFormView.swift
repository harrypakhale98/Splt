import SpltCore
import SwiftUI

/// Adds or edits an expense. Present it in a sheet; it brings its own navigation stack.
struct ExpenseFormView: View {
    let mode: ExpenseFormMode
    /// Told about the saved expense, as when a payment from To Split becomes one.
    var onSaved: (@MainActor (Expense) -> Void)?

    @Environment(\.dataServices) private var services
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let services {
            ExpenseFormScreen(mode: mode, services: services, onSaved: onSaved)
        } else {
            NavigationStack {
                EmptyStateView.dataUnavailable
                    .navigationTitle("Expense")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", role: .close) { dismiss() }
                        }
                    }
            }
        }
    }
}

private struct ExpenseFormScreen: View {
    @Environment(Router.self) private var router: Router?
    @State private var model: ExpenseFormModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @FocusState private var focus: ExpenseFormField?
    @State private var keypadOpen: Bool
    @State private var formHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .title) private var baseKeyHeight: CGFloat = 48
    /// The inline pad's row height, fitted to the room under the form.
    @State private var keyHeight: CGFloat = 44
    /// Keys grow only before the first one is pressed, so they never move under a finger.
    @State private var keysCanGrow = true
    @State private var sheet: FormSheet?
    @State private var fineTune: PersonSelection?
    @State private var confirmsDiscard = false
    @State private var confirmsDuplicate = false
    /// True from Save Anyway until the form closes, or the save fails, so a second tap can't ask or save again.
    @State private var isSaving = false
    @State private var dictation = DictationController()
    private let onSaved: (@MainActor (Expense) -> Void)?

    init(mode: ExpenseFormMode, services: DataServices, onSaved: (@MainActor (Expense) -> Void)? = nil) {
        self.onSaved = onSaved
        let model = ExpenseFormModel(mode: mode, services: services)
        _model = State(initialValue: model)
        _keypadOpen = State(initialValue: !model.isEditing && model.total == nil)
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.loadFailed {
                    EmptyStateView(
                        title: "Expense Not Found",
                        systemImage: "questionmark.circle",
                        description: "The group or expense may have been deleted."
                    )
                } else {
                    content
                }
            }
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(navigationTitle)
            // the group line under the amount names it when it can be changed
            .navigationSubtitle(model.switchableGroups.isEmpty ? model.groupDisplayName : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .modifier(UnsavedChangesGuard(model: model, router: router))
        .onDisappear { router?.hasUnsavedForm = false }
        // an alert, since nothing on the form is left to point at once Save has been tapped
        .alert("Possible Duplicate", isPresented: $confirmsDuplicate) {
            Button("Save Anyway", action: saveAnyway)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(duplicateMessage)
        }
        .alert("Couldn't Save", isPresented: Binding(get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.saveError ?? "")
        }
        .sheet(item: $sheet) { sheet in
            FormSheetContent(model: model, sheet: sheet) { self.sheet = nil }
                .modifier(FormSheetHeight(sheet: sheet))
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $fineTune) { selection in
            FineTuneSheet(model: model, personID: selection.id) { fineTune = nil }
                // on a short screen the medium height ends above the plus and minus buttons
                .presentationDetents(formHeight < 700 ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .haptics(.success, trigger: model.saveCount)
        .task(id: model.rateKey) { await model.refreshRate() }
    }

    // MARK: Content

    /// Where an inline number pad would leave no room for the form: the largest text sizes and landscape.
    private var keypadUsesSheet: Bool {
        typeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    /// The pad shares the screen with the form, and its promise is that it never covers the split.
    /// So while it is up, on a screen where both do not fit as they are, the sections sit closer,
    /// and the keys take whatever room is left under the form, between a tap's minimum and a calculator's.
    private var padIsInline: Bool { keypadOpen && !keypadUsesSheet }
    private var isSnug: Bool { formHeight < 840 }
    private var isPacked: Bool { padIsInline && isSnug }
    /// iPhone SE and iPhone Duo, where the keys at their lowest still covered half the split bar. The rows are
    /// 44 points tall for a finger, so they need no more space between them.
    private var isTight: Bool { padIsInline && formHeight < 700 }

    /// The room under the form's last row, with the pad at its present height. Below zero, the form is taller than the screen.
    /// The container is what shows between the navigation bar and the pad, as both are bars at its edges.
    private static func spareRoom(_ geometry: ScrollGeometry) -> CGFloat {
        geometry.containerSize.height - geometry.contentSize.height
    }

    /// Gives the spare room to the four rows of keys. They shrink whenever the form needs the room back,
    /// as when a notice appears, but grow only while none has been pressed since the pad opened.
    private func fitKeys(toSpareRoom spare: CGFloat) {
        guard padIsInline else { return }
        let heights = NumberPad.keyHeights(scaledTo: baseKeyHeight)
        let fitted = min(max((spare + keyHeight * 4) / 4, heights.lowerBound), heights.upperBound).rounded(.down)
        if fitted < keyHeight {
            Motion.perform(Motion.settle) { keyHeight = fitted }
        } else if fitted > keyHeight, keysCanGrow {
            keyHeight = fitted
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: isTight ? 4 : isPacked ? 12 : 24) {
                if !model.possibleDuplicates.isEmpty {
                    DuplicateBanner(model: model)
                }
                if model.split.method != .itemized, let notice = model.scanNotice {
                    Label(notice, systemImage: "doc.text.viewfinder")
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(spacing: isTight ? 0 : 8) {
                    AmountHero(model: model, keypadOpen: keypadOpen && !keypadUsesSheet) {
                        Motion.perform(Motion.settle) { keypadOpen.toggle() }
                        focus = nil
                    } onCurrency: {
                        closeKeypad()
                        focus = nil
                        sheet = .currency
                    }
                    TitleField(model: model, dictation: dictation, focus: $focus)
                    GroupAndPayerLine(model: model) { closeKeypad() }
                }
                if model.split.method == .itemized {
                    WhoIsInSection(model: model) { closeKeypad() }
                    ItemsTray(model: model) {
                        closeKeypad()
                        focus = nil
                        sheet = .items
                    }
                }
                SplitBarSection(model: model, isTight: isTight, onFineTune: { fineTune = PersonSelection(id: $0) }, onEditPeople: { sheet = .people }) {
                    closeKeypad()
                    focus = nil
                }
                FormChipsRow(model: model) { opened in
                    closeKeypad()
                    focus = nil
                    sheet = opened
                }
            }
            .padding(.horizontal, Depth.paperMargin)
            .padding(.top, isPacked ? 0 : 8)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { formHeight = $0 }
        .onScrollGeometryChange(for: CGFloat.self, of: Self.spareRoom) { _, spare in fitKeys(toSpareRoom: spare) }
        .onChange(of: keypadOpen) { _, open in if open { keysCanGrow = true } }
        // the duplicate check reads the store, so it waits for a pause in typing instead of running per key
        .task(id: model.refreshKey) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            model.refreshDuplicates()
        }
        .onChange(of: model.amountText) { model.refollowPayments() }
        #if DEBUG
        .onAppear { model.applySampleReceiptIfAsked() }
        #endif
        .onChange(of: focus) { _, new in if new != nil { closeKeypad() } }
        // the bar has its own fade, and the system's blur on top of it smeared what was behind
        .scrollEdgeEffectHidden(true, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            // while the title is typed in, the keyboard's Done is the one button, and Save comes back once it closes
            if padIsInline || focus == nil {
                VStack(spacing: isTight ? 8 : 16) {
                    if padIsInline {
                        NumberPad(exponent: Currency.minorUnitExponent(for: model.currencyCode), keyHeight: keyHeight) { key in
                            keysCanGrow = false
                            model.amountText = AmountKeypad.apply(
                                key, to: model.amountText, exponent: Currency.minorUnitExponent(for: model.currencyCode),
                                locale: model.locale
                            )
                        }
                        .padding(.horizontal, Depth.paperMargin)
                        .motionTransition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if focus == nil {
                        SaveBar(summary: model.summaryLine, hint: saveHint, canSave: model.canSave && !model.isReading) {
                            Task { await saveWhenFilled() }
                        }
                    }
                }
                .padding(.top, !padIsInline ? BottomBarFade.height : isPacked ? 4 : 8)
                .bottomBarGap(fixed: padIsInline ? 4 : nil)
                .bottomBarSurface(fades: !padIsInline)
            }
        }
        .sheet(isPresented: Binding(
            get: { keypadOpen && keypadUsesSheet }, set: { if !$0 { keypadOpen = false } }
        )) {
            NavigationStack {
                // in landscape the amount sits beside the pad, as four rows of keys and the amount do not fit on top of each other
                (verticalSizeClass == .compact ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 16))) {
                    let shown = AmountKeypad.display(model.signedAmountText, locale: model.locale)
                    Text(shown.isEmpty ? AmountKeypad.digit(0, locale: model.locale) : shown)
                        .font(Typeface.hero(size: 48))
                        .monospacedDigit()
                        .foregroundStyle(shown.isEmpty ? Ink.secondary : Ink.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                    NumberPad(exponent: Currency.minorUnitExponent(for: model.currencyCode)) { key in
                        model.amountText = AmountKeypad.apply(
                            key, to: model.amountText, exponent: Currency.minorUnitExponent(for: model.currencyCode),
                            locale: model.locale
                        )
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .paperBackground()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { keypadOpen = false } }
                }
            }
            .presentationDetents([.large])
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", role: .cancel) {
                // Save Anyway was just tapped, and the form is about to close by itself
                guard !isSaving else { return }
                if model.isDirty { confirmsDiscard = true } else { dismiss() }
            }
            // on the button, so the question comes from the tap it is about
            .confirmationDialog("Discard Changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") { focus = nil }
        }
    }

    /// What is wrong with the split, if anything. A missing amount or title needs no sentence.
    private var saveHint: String? {
        switch model.issue {
        case nil, .missingAmount?, .missingTitle?: nil
        default: model.blockingReason
        }
    }

    private var navigationTitle: LocalizedStringKey {
        switch model.mode {
        case .add: "New Expense"
        case .edit: "Edit Expense"
        case .editRecurring: "Edit Recurring Expense"
        }
    }

    private var duplicateMessage: String {
        guard let match = model.possibleDuplicates.first else { return "" }
        let date = ListDates.day(match.date)
        return String(localized: "\(match.title) for the same amount was added on \(date).")
    }

    /// Lowers the number pad with the same motion that raised it, so the save bar slides rather than jumps.
    private func closeKeypad() {
        guard keypadOpen else { return }
        Motion.perform(Motion.settle) { keypadOpen = false }
    }

    /// A title still being typed, or still being read, may fill the form. Save waits for that fill, and when it
    /// changed anything the form stays open so the person sees what it filled before anything is stored.
    private func saveWhenFilled() async {
        let fills = model.fillCount
        await dictation.finish()
        if focus == .title { focus = nil }
        if let fill = model.describeFromTitle() { await fill.value }
        guard model.fillCount == fills, !isSaving else { return }
        if model.possibleDuplicates.isEmpty { save() } else { confirmsDuplicate = true }
    }

    /// Saves once the question has left the screen, since the form can't close, or say why it didn't save,
    /// while the alert is still closing.
    private func saveAnyway() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            await PresentedScreens.waitForAlertToClose()
            save()
        }
    }

    private func save() {
        isSaving = true
        do {
            let saved = try model.save()
            if !model.isEditing { ReviewPrompt.shared.expenseAdded() }
            onSaved?(saved)
            dismiss()
        } catch {
            isSaving = false
            model.saveError = model.message(for: error)
        }
    }
}

private struct DuplicateBanner: View {
    let model: ExpenseFormModel

    var body: some View {
        if let match = model.possibleDuplicates.first {
            Label {
                Text("\(match.title) for the same amount was added on \(ListDates.day(match.date)).")
                    .font(.footnote)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(Ink.hairline).frame(height: 1) }
            .accessibilityElement(children: .combine)
        }
    }
}

#if DEBUG
#Preview("New expense") {
    let scene = ExpensePreviewSupport.scene()
    ExpenseFormView(mode: .add(groupID: scene.trip.trip.id, prefill: nil))
        .environment(\.dataServices, scene.services)
}

#Preview("Prefilled") {
    let scene = ExpensePreviewSupport.scene()
    let draft = ExpenseDraft(title: "Taxi to Belem", total: Money(minorUnits: 1850, currencyCode: "EUR"), category: .transport)
    ExpenseFormView(mode: .add(groupID: scene.trip.trip.id, prefill: draft))
        .environment(\.dataServices, scene.services)
}

#Preview("Edit itemized") {
    let scene = ExpensePreviewSupport.scene()
    ExpenseFormView(mode: .edit(scene.expense("seafood")))
        .environment(\.dataServices, scene.services)
}

#Preview("Edit with several payers") {
    let scene = ExpensePreviewSupport.scene()
    ExpenseFormView(mode: .edit(scene.expense("beachbar")))
        .environment(\.dataServices, scene.services)
}

#Preview("Large text") {
    let scene = ExpensePreviewSupport.scene()
    ExpenseFormView(mode: .edit(scene.expense("groceries")))
        .environment(\.dataServices, scene.services)
        .dynamicTypeSize(.accessibility3)
}

#Preview("No data") {
    ExpenseFormView(mode: .add(groupID: GroupID(), prefill: nil))
}
#endif

/// Keeps a sheet with unsaved changes from being swiped away. Working out whether the form changed reads every
/// field, so it happens here, in a modifier of its own: a key or a drag of the split bar re-runs this, not the
/// whole form.
private struct UnsavedChangesGuard: ViewModifier {
    let model: ExpenseFormModel
    let router: Router?

    func body(content: Content) -> some View {
        let isDirty = model.isDirty
        content
            .interactiveDismissDisabled(isDirty)
            .onChange(of: isDirty, initial: true) { router?.hasUnsavedForm = isDirty }
    }
}
