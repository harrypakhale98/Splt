import SpltCore
import SwiftUI
import UniformTypeIdentifiers

/// Imports a group's CSV export as a new group. Settings pushes it, and the empty Groups screen and the tour open it as a sheet.
struct GroupImportView: View {
    /// Called with the new group. Without it the group opens in the Groups tab.
    var onImported: ((GroupID) -> Void)?

    @Environment(\.dataServices) private var services

    var body: some View {
        if let services {
            GroupImportContent(services: services, onImported: onImported)
        } else {
            EmptyStateView.dataUnavailable
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct GroupImportContent: View {
    let onImported: ((GroupID) -> Void)?

    @Environment(Router.self) private var router
    @State private var model: GroupImportViewModel
    @State private var showsPicker = false
    @State private var importCount = 0

    init(services: DataServices, onImported: ((GroupID) -> Void)?) {
        self.onImported = onImported
        let currency = UserDefaults.standard.string(forKey: Preferences.Key.defaultCurrency)
            ?? Preferences.systemCurrencyCode
        _model = State(initialValue: GroupImportViewModel(services: services, defaultCurrencyCode: currency))
    }

    var body: some View {
        Group {
            switch model.step {
            case .instructions:
                instructions
            case .preview:
                previewForm
            }
        }
        .paperBackground()
        .navigationTitle("Import")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showsPicker,
            allowedContentTypes: [.commaSeparatedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { model.loadFile(at: url) }
            case .failure:
                model.errorMessage = String(localized: "Splt couldn't open that file. Choose the CSV export of a group.")
            }
        }
        .alert("Couldn't Import", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .haptic(.success, trigger: importCount)
    }

    // MARK: Instructions

    private var instructions: some View {
        List {
            Section {
                RaisedRows {
                    step(1, "Open the app you used before, on the web.")
                    step(2, "Choose Export.")
                    step(3, "Pick CSV and save the file to Files.")
                    step(4, "Come back here and choose the file.")
                }
            } header: {
                SectionHeader("Export Your Group")
                    .padding(.horizontal, Depth.pageMargin + 4)
            } footer: {
                Text("The file is read on this device and nothing is uploaded.")
                    .sectionFooterStyle()
                    .padding(.horizontal, Depth.pageMargin + 4)
            }
            .raisedSection()
            Section {
                // the screen's one main action
                Button("Choose CSV File") {
                    showsPicker = true
                }
                .buttonStyle(PrimaryButtonStyle())
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .font(.headline.monospacedDigit())
                .foregroundStyle(Ink.text)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Preview

    @ViewBuilder
    private var previewForm: some View {
        @Bindable var model = model

        if let preview = model.preview {
            Form {
                if let existing = model.existingGroupID {
                    Section {
                        RaisedRows {
                            Label("You already imported this file.", systemImage: "checkmark.circle")
                            Button("Open Group") { open(existing) }
                        }
                    } footer: {
                        Text("Importing it again would add every expense twice, so it is turned off.")
                            .sectionFooterStyle()
                            .padding(.horizontal, Depth.pageMargin + 4)
                    }
                    .raisedSection()
                }

                Section {
                    RaisedRows {
                        TextField("Group Name", text: $model.groupName)
                            .textInputAutocapitalization(.words)
                        NavigationLink {
                            GroupCurrencyPickerView(selection: $model.currencyCode)
                        } label: {
                            LabeledContent("Currency", value: model.currencyCode)
                        }
                    }
                } header: {
                    SectionHeader("Group")
                        .padding(.horizontal, Depth.pageMargin + 4)
                }
                .raisedSection()

                Section {
                    RaisedRows {
                        LabeledContent("Expenses") { Text(preview.expenseCount, format: .number).monospacedDigit() }
                        LabeledContent("Payments") { Text(preview.paymentCount, format: .number).monospacedDigit() }
                        ForEach(preview.totals, id: \.currencyCode) { total in
                            // name the currency when there are several, so the rows can be told apart
                            if preview.totals.count > 1 {
                                LabeledContent("Total Spent in \(total.currencyCode)") { MoneyLabel(money: total).font(Typeface.figure) }
                            } else {
                                LabeledContent("Total Spent") { MoneyLabel(money: total).font(Typeface.figure) }
                            }
                        }
                    }
                } header: {
                    SectionHeader("In the file")
                        .padding(.horizontal, Depth.pageMargin + 4)
                }
                .raisedSection()

                membersSection

                if !preview.warnings.isEmpty {
                    Section {
                        RaisedRows {
                            ForEach(preview.warnings, id: \.self) { warning in
                                Text("Line \(warning.line): \(warning.message)")
                                    .font(.subheadline)
                            }
                        }
                    } header: {
                        Text("^[\(preview.warnings.count) row](inflect: true) skipped")
                            .sectionHeaderStyle()
                            .padding(.horizontal, Depth.pageMargin + 4)
                    } footer: {
                        Text("These rows can't be imported. Everything else will be.")
                            .sectionFooterStyle()
                            .padding(.horizontal, Depth.pageMargin + 4)
                    }
                    .raisedSection()
                }

                Section {
                    Button("Choose Another File", systemImage: "arrow.uturn.backward") {
                        model.chooseAnotherFile()
                    }
                    .raisedRow()
                }
                .raisedSection()
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import", action: performImport)
                        .disabled(!model.canImport)
                }
            }
        }
    }

    private var membersSection: some View {
        Section {
            RaisedRows {
                ForEach(model.mappings) { mapping in
                    Picker(mapping.name, selection: Binding(
                        get: { model.choice(for: mapping.name) },
                        set: { model.setChoice($0, for: mapping.name) }
                    )) {
                        Text("New Person").tag(MemberMapping.Choice.newPerson)
                        ForEach(model.candidates) { person in
                            Text(person.isMe ? String(localized: "\(person.name) (You)") : person.name)
                                .tag(MemberMapping.Choice.existing(person.id))
                        }
                    }
                }
            }
        } header: {
            SectionHeader("Match people")
                .padding(.horizontal, Depth.pageMargin + 4)
        } footer: {
            Group {
                if let problem = model.mappingProblem {
                    Text(problem)
                        .foregroundStyle(Ink.owe)
                } else {
                    Text("Match each person in the file to someone you already split with, or add them as a new person.")
                }
            }
            .sectionFooterStyle()
            .padding(.horizontal, Depth.pageMargin + 4)
        }
        .raisedSection()
    }

    // MARK: Actions

    private func performImport() {
        guard let id = model.performImport() else { return }
        importCount += 1
        open(id)
    }

    private func open(_ id: GroupID) {
        if let onImported {
            onImported(id)
        } else {
            router.open(.group(id.rawValue))
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}

#if DEBUG
#Preview {
    NavigationStack { GroupImportView() }
        .environment(Router())
        .environment(\.dataServices, SampleData.previewServices())
}
#endif
