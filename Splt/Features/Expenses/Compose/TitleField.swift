import PhotosUI
import SpltCore
import SwiftUI

/// The title, centered under the amount on a hairline. On a new expense it is also "Describe it":
/// type, dictate or paste something like "Dinner 60 with Maya" and leaving the field fills in the
/// rest. One button beside it dictates, pastes or reads a receipt. A category found for the title
/// but not set is offered beside it.
struct TitleField: View {
    @Bindable var model: ExpenseFormModel
    var focus: FocusState<ExpenseFormField?>.Binding

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @State private var dictation = DictationController()
    @State private var showsScanner = false
    @State private var showsPhotos = false
    @State private var pickedPhoto: PhotosPickerItem?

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
        .fullScreenCover(isPresented: $showsScanner) {
            DocumentCameraView(
                onFinish: { pages in
                    showsScanner = false
                    Task { await model.importReceipt(pageImages: pages) }
                },
                onCancel: { showsScanner = false }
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
                    model.titleDidChange()
                }
                .accessibilityIdentifier("expense-title")
                .modifier(DescribeHint(isAdding: isAdding))
        } else {
            TextField("Title", text: $model.title, prompt: prompt)
                .font(.title3)
                .multilineTextAlignment(alignment)
                .submitLabel(.done)
                .focused(focus, equals: .title)
                .onChange(of: model.title) { model.titleDidChange() }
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

    /// One button for every way to fill the form without typing: dictate, paste or read a receipt.
    @ViewBuilder
    private var fillButton: some View {
        Group {
            if model.isReading || model.isScanning {
                ProgressView()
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
                    if model.canAttachReceipt {
                        Section {
                            if DocumentCameraView.isSupported {
                                Button("Scan Receipt", systemImage: "doc.viewfinder") { showsScanner = true }
                            }
                            Button("Choose Receipt Photo", systemImage: "photo.on.rectangle") { showsPhotos = true }
                        }
                    }
                } label: {
                    Image(systemName: "wand.and.sparkles")
                }
                .accessibilityLabel("Fill In")
                .accessibilityHint("Dictate, paste or scan a receipt to fill in the form")
                .accessibilityIdentifier("expense-fill")
            }
        }
        .font(.body)
        .foregroundStyle(Ink.secondary)
        .buttonStyle(.borderless)
        .frame(width: 44, height: 44)
        .contentShape(.rect)
    }

    /// Centered under the title like everything above the split. The fill's line carries Undo, and every
    /// line about the fill goes once the person changes the form.
    @ViewBuilder
    private var notices: some View {
        let lines = noticeLines
        if !lines.isEmpty || model.canUndoFill {
            VStack(spacing: 2) {
                if let notice = model.filledNotice, model.showsFillNotice {
                    HStack(spacing: 8) {
                        Text(notice)
                        if model.canUndoFill {
                            Button("Undo") {
                                Haptics.play(.tick)
                                Motion.perform(Motion.snappy) { model.undoFill() }
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Ink.text)
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                            .accessibilityHint("Puts back what you typed and how it was split")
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
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .motionTransition(.opacity)
        }
    }

    /// Lines about what filling in could not do, or why dictation stopped.
    private var noticeLines: [String] {
        var lines: [String] = []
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

    /// The model owns the fill, so Save can wait for it and a second blur never starts another.
    private func fill() {
        model.describeFromTitle()
    }

    private func toggleDictation() {
        dictation.toggle(locale: locale, update: { model.title = $0 }, finished: {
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
