import SpltCore
import SwiftUI

/// The New Friend sheet: add by name, pick from Contacts, or accept an invite an older version sent.
struct AddFriendView: View {
    @Environment(\.dataServices) private var services
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let services {
            AddFriendContent(services: services)
        } else {
            NavigationStack {
                EmptyStateView.dataUnavailable
                    .navigationTitle("New Friend")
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

private struct AddFriendContent: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router

    @State private var model: AddFriendModel
    @State private var showsContacts = false
    @State private var addedCount = 0
    @State private var didFocusName = false
    @FocusState private var nameFocused: Bool

    init(services: DataServices) {
        _model = State(initialValue: AddFriendModel(services: services))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let invite = router.pendingInvite {
                    invitationSection(invite)
                }
                addSection
            }
            .paperBackground()
            .navigationTitle("New Friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { close() }
                }
            }
            .contactPicker(isPresented: $showsContacts, waitsForClose: true) { finish(model.add(contacts: [$0])) }
            .alert("Couldn't Add Friend", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .haptic(.success, trigger: addedCount)
            .onAppear {
                // only the first time, and an invitation is answered with a tap, not typing
                guard !didFocusName else { return }
                didFocusName = true
                nameFocused = router.pendingInvite == nil
            }
        }
        .presentationDetents([.large])
    }

    // MARK: Sections

    private func invitationSection(_ invite: FriendInvite) -> some View {
        Section {
            Button {
                if let result = model.accept(invite) { finish([result]) }
            } label: {
                Label("Add \(invite.name)", systemImage: "person.badge.plus")
                    .labelStyle(.cardRow)
            }
            .raisedRow()
        } header: {
            SectionHeader("Invite").paperHeader()
        }
        .raisedSection()
    }

    /// The same rows as Members in New Group and Group Settings.
    private var addSection: some View {
        @Bindable var model = model

        return Section {
            RaisedRows {
                HStack {
                    TextField("Add by Name", text: $model.name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($nameFocused)
                        .onSubmit(addTyped)
                    // Borderless, so tapping the field's row doesn't press it.
                    Button("Add", systemImage: "plus.circle.fill", action: addTyped)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Add Friend")
                        .accessibilityIdentifier("friend.add")
                        .disabled(!model.canAddByName)
                }
                FriendSuggestionRows(
                    query: model.name,
                    matches: model.suggestions,
                    isAdded: { _ in false },
                    offersNewPerson: model.offersNewPerson,
                    hint: String(localized: "Opens this friend"),
                    pick: { finish([model.choose($0)]) },
                    addNewPerson: addByName
                )
                Button("Add from Contacts", systemImage: "person.crop.circle.badge.plus") {
                    showsContacts = true
                }
                .labelStyle(.cardRow)
            }
        } footer: {
            Text("The app only sees the contacts you pick.")
                .paperFooter()
        }
        .raisedSection()
    }

    // MARK: Actions

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    private func addTyped() {
        guard let result = model.addTyped() else { return }
        finish([result])
    }

    private func addByName() {
        guard let result = model.addByName() else { return }
        finish([result])
    }

    /// Closes the sheet and opens the friend when exactly one was added.
    private func finish(_ results: [AddFriendModel.Result]) {
        guard !results.isEmpty else { return }
        addedCount += 1
        router.pendingInvite = nil
        let single = results.count == 1 ? results.first?.person : nil
        dismiss()
        if let single {
            router.friendsPath = [.friend(single.id.rawValue)]
        }
        router.selectedTab = .friends
    }

    private func close() {
        router.pendingInvite = nil
        dismiss()
    }
}

#if DEBUG
#Preview {
    AddFriendView()
        .environment(Router())
        .environment(\.dataServices, SampleData.previewServices())
}
#endif
