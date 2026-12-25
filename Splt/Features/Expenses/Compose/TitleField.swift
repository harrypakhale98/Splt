import SpltCore
import SwiftUI

/// The title, centered under the amount on a hairline. On a new expense it is also "Describe it":
/// type, dictate or paste something like "Dinner 60 with Maya" and leaving the field fills in the
/// rest. One button beside it dictates or pastes; receipts have their own chip under the split. A
/// category found for the title but not set is offered beside it.
struct TitleField: View {
    @Bindable var model: ExpenseFormModel
    /// The form's, so Save can wait for the last words.
    let dictation: DictationController
    var focus: FocusState<ExpenseFormField?>.Binding

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    private var isAdding: Bool {
        if case .add = model.mode { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 8) {
            row
                .frame(minHeight: 48)
                .overlay(alignment: .bottom) { Rectangle().fill(Ink.hairline).frame(height: 1) }
            notices
        }
        .onChange(of: focus.wrappedValue) { old, new in
            if new == .title {
                dictation.cancel()
                model.cancelTitleFill()
            }
            if old == .title, new != .title { fill() }
        }
        .onDisappear { dictation.cancel() }
        .onChange(of: model.filledNotice) { _, notice in
            if let notice { AccessibilityNotification.Announcement(notice).post() }
        }
    }

    @ViewBuilder
    private var row: some View {
        if typeSize.isAccessibilitySize {
            // the buttons sit under the field, so a long title keeps the full width and never truncates
            VStack(alignment: .leading, spacing: 8) {
                titleField
                HStack(spacing: 8) {
                    categoryOffer
                    if isAdding { fillButton }
                }
            }
        } else {
            HStack(spacing: 8) {
                titleField
                categoryOffer
            }
            // the button rides in the margin, so a short title stays centered under the amount
            .padding(.horizontal, isAdding ? 44 : 0)
            .overlay(alignment: .trailing) {
                if isAdding { fillButton }
            }
        }
    }

    @ViewBuilder
    private var titleField: some View {
        let alignment: TextAlignment = model.offeredCategory == nil && !typeSize.isAccessibilitySize ? .center : .leading
        if typeSize.isAccessibilitySize {
            TextField("Title", text: $model.title, prompt: prompt, axis: .vertical)
                .lineLimit(1...4)
                .font(.title3)
                .multilineTextAlignment(alignment)
                .focused(focus, equals: .title)
                .onChange(of: model.title) {
                    // this field wraps, so Return arrives as a line break: treat it as finishing the title
                    if model.title.contains(where: \.isNewline) {
                        model.title = model.title.split(whereSeparator: \.isNewline).joined(separator: " ")
                        focus.wrappedValue = nil
                    }
                    titleChanged()
                }
                .accessibilityIdentifier("expense-title")
                .modifier(DescribeHint(isAdding: isAdding))
        } else {
            TextField("Title", text: $model.title, prompt: prompt)
                .font(.title3)
                .multilineTextAlignment(alignment)
                .submitLabel(.done)
                .focused(focus, equals: .title)
                .onChange(of: model.title) { titleChanged() }
                .accessibilityIdentifier("expense-title")
                .modifier(DescribeHint(isAdding: isAdding))
        }
    }

    /// Before an amount is typed the prompt shows what a description looks like, using the group's own people.
    private var prompt: Text {
        guard isAdding, model.total == nil else { return Text("What was it for?") }
        // one name, so the example fits on the line beside the button
        let other = model.members.first { $0.id != model.me?.id }
        guard let name = other?.name.split(separator: " ").first.map(String.init) else { return Text("Dinner 60") }
        return Text("Dinner 60 with \(name)")
    }

    @ViewBuilder
    private var categoryOffer: some View {
        if let suggestion = model.offeredCategory {
            Button {
                model.acceptSuggestedCategory()
            } label: {
                Label(suggestion.title, systemImage: suggestion.symbolName)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Use \(suggestion.title)")
            .accessibilityHint("Suggested category for this title")
        }
    }

    /// One button for the ways to fill the form without typing: dictate, or paste a description or bank text.
    @ViewBuilder
    private var fillButton: some View {
        Group {
            if model.isReading {
                ProgressView()
            } else if dictation.isPreparing {
                // the microphone is not on yet, so no stop button that says it is listening; a tap still stops it
                Button(action: toggleDictation) {
                    ProgressView()
                }
                .accessibilityLabel("Stop dictating")
                .accessibilityValue("Getting ready to listen…")
            } else if dictation.isListening {
                // the words heard so far fill the title, so this stays until the person stops
                Button(action: toggleDictation) {
                    Image(systemName: "stop.circle.fill")
                }
                .accessibilityLabel("Stop dictating")
            } else {
                Menu {
                    if DictationController.isSupported {
                        Button("Dictate", systemImage: "mic", action: toggleDictation)
                    }
                    // a copied bank text fills the form; anything else is read like a typed description
                    PasteButton(payloadType: String.self) { strings in
                        guard let text = strings.first else { return }
                        Task { @MainActor in await model.fill(fromPasted: text) }
                    }
                } label: {
                    Image(systemName: "wand.and.sparkles")
                }
                .accessibilityLabel("Fill In")
                .accessibilityHint("Dictate or paste to fill in the form")
                .accessibilityIdentifier("expense-fill")
            }
        }
        .font(.body)
        .foregroundStyle(Ink.secondary)
        .buttonStyle(.borderless)
        // grows with the symbol, which at the largest text is taller than 44 points and ran into the line below
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
    }

    /// Centered under the title like everything above the split. The fill's line carries Undo, and every
    /// line about the fill goes once the person changes the form.
    @ViewBuilder
    private var notices: some View {
        let lines = noticeLines
        if !lines.isEmpty || model.canUndoFill {
            let large = typeSize.isAccessibilitySize
            VStack(alignment: large ? .leading : .center, spacing: 2) {
                if let notice = model.filledNotice, model.showsFillNotice {
                    // at accessibility sizes Undo gets its own line under the notice, like the member rows
                    let layout = large
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                        : AnyLayout(HStackLayout(spacing: 8))
                    layout {
                        Text(notice)
                        if model.canUndoFill {
                            Button("Undo") {
                                Haptics.play(.tick)
                                Motion.perform(Motion.snappy) { model.undoFill() }
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Ink.text)
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                            .accessibilityHint(
                                model.undoesScan
                                    ? Text("Puts back what you had before the scan")
                                    : Text("Puts back what you typed and how it was split")
                            )
                            .accessibilityIdentifier("expense-undo-fill")
                        }
                    }
                }
                ForEach(lines, id: \.self) { line in
                    Text(line)
                }
            }
            .font(.footnote)
            .foregroundStyle(Ink.secondary)
            .multilineTextAlignment(large ? .leading : .center)
            .frame(maxWidth: .infinity, alignment: large ? .leading : .center)
            .motionTransition(.opacity)
        }
    }

    /// Lines about what filling in could not do, or how dictation is doing.
    private var noticeLines: [String] {
        var lines: [String] = []
        // only once it takes a while: a quick start would flash the line by under the spinner
        if dictation.isSlowToStart { lines.append(String(localized: "Getting ready to listen…")) }
        if let notice = dictation.notice { lines.append(notice) }
        guard model.showsFillNotice else { return lines }
        let unmatched = model.unmatchedNames
        switch unmatched.count {
        case 0: break
        case 1:
            lines.append(String(localized: "\(unmatched[0]) isn't in this group, so they were left out."))
        default:
            lines.append(String(localized: "\(unmatched.formatted(.list(type: .and))) aren't in this group, so they were left out."))
        }
        if !model.ambiguousNames.isEmpty {
            let names = model.ambiguousNames.formatted(.list(type: .and))
            lines.append(String(localized: "More than one person here is called \(names). Choose who you mean in the split."))
        }
        return lines
    }

    private func titleChanged() {
        // typed while the microphone is on: the typing wins, so nothing heard later replaces it
        if dictation.isActive, model.title != model.dictatedTitle { dictation.cancel() }
        model.titleDidChange()
    }

    /// The model owns the fill, so Save can wait for it and a second blur never starts another.
    private func fill() {
        model.describeFromTitle()
    }

    private func toggleDictation() {
        if !dictation.isActive { model.beginDictation() }
        dictation.toggle(locale: locale, update: { model.hear($0) }, finished: {
            // leaving the field fills the form, so only fill here when it was not in the field
            if focus.wrappedValue == .title { focus.wrappedValue = nil } else { fill() }
        })
    }
}

/// The hint that the title can describe the expense, only where it can: a field with nothing to say
/// gets no hint at all rather than an empty one.
private struct DescribeHint: ViewModifier {
    let isAdding: Bool

    func body(content: Content) -> some View {
        if isAdding {
            content.accessibilityHint("Or describe it, such as dinner 60 with a name, and the form fills itself in.")
        } else {
            content
        }
    }
}
