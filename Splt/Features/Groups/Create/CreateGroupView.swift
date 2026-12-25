import SpltCore
import SwiftUI

/// The new group sheet. Brings its own navigation stack. After Create it can offer to invite the people
/// who don't have the group yet (`InviteStep`), then opens the group.
struct CreateGroupView: View {
    /// Opens the new group: called once it is saved, or once the invite step is done, before the sheet closes.
    var onCreated: (GroupID) -> Void = { _ in }

    @Environment(\.dataServices) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router: Router?
    @State private var inviteStep: InviteStep?
    /// The group the invite step is for, kept apart from the step so closing the sheet can still open it.
    @State private var invitingFor: GroupID?
    /// The links the router had opened when the invite step showed. One opened since then wins over the group.
    @State private var linksBeforeStep: Int?
    @State private var didOpenGroup = false
    /// Whether the form holds work that isn't saved yet.
    @State private var hasUnsavedWork = false

    var body: some View {
        let isUnsaved = hasUnsavedWork
        NavigationStack {
            if let services {
                CreateGroupForm(services: services, hasUnsavedWork: $hasUnsavedWork, onCreated: { id in created(id, services: services) })
                    .navigationDestination(item: $inviteStep) { step in
                        InviteGroupStepView(step: step, services: services) {
                            openGroup(step.groupID)
                            dismiss()
                        }
                    }
            } else {
                EmptyStateView.dataUnavailable
                    .navigationTitle("New Group")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", role: .close) { dismiss() }
                        }
                    }
            }
        }
        .guardsUnsavedWork { isUnsaved }
        // the group is saved, so swiping the sheet away from the invite step opens it, as Done does
        .onDisappear {
            guard let invitingFor, router?.openedLinks == linksBeforeStep else { return }
            openGroup(invitingFor)
        }
    }

    private func created(_ id: GroupID, services: DataServices) {
        // saved, so nothing holds links back, this group's own among them. One that was waiting opens now,
        // which closes this sheet, and it wins over the group as it would after any other form.
        hasUnsavedWork = false
        if router?.formWasSaved() == true { return }
        guard let step = InviteStep(groupID: id, services: services, canInvite: GroupInvites.canSend) else {
            openGroup(id)
            dismiss()
            return
        }
        invitingFor = id
        linksBeforeStep = router?.openedLinks
        inviteStep = step
    }

    private func openGroup(_ id: GroupID) {
        guard !didOpenGroup else { return }
        didOpenGroup = true
        onCreated(id)
    }
}

private struct CreateGroupForm: View {
    @Binding var hasUnsavedWork: Bool
    let onCreated: (GroupID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model: CreateGroupViewModel
    @State private var newMemberName = ""
    @State private var showsContacts = false
    @State private var contactsAdded = 0
    @State private var errorMessage: String?
    @State private var confirmsDiscard = false
    @State private var didFocusName = false
    @FocusState private var nameFocused: Bool
    @FocusState private var memberFocused: Bool

    init(services: DataServices, hasUnsavedWork: Binding<Bool>, onCreated: @escaping (GroupID) -> Void) {
        _hasUnsavedWork = hasUnsavedWork
        self.onCreated = onCreated
        let currency = UserDefaults.standard.string(forKey: Preferences.Key.defaultCurrency)
            ?? Preferences.systemCurrencyCode
        _model = State(initialValue: CreateGroupViewModel(services: services, defaultCurrencyCode: currency))
    }

    var body: some View {
        @Bindable var model = model

        Form {
            Section {
                RaisedRows {
                    TextField("Group Name", text: $model.name)
                        .focused($nameFocused)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                    NavigationLink {
                        SymbolPickerView(selection: Binding(get: { model.symbol }, set: { model.chooseSymbol($0) }))
                    } label: {
                        HStack {
                            Text("Symbol")
                            Spacer()
                            Image(systemName: model.symbol)
                                .foregroundStyle(Ink.text)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(GroupSymbols.spokenName(for: model.symbol))
                }
            }
            .raisedSection()

            Section {
                RaisedRows {
                    Picker(selection: Binding(get: { model.template }, set: { template in Motion.perform { model.selectTemplate(template) } })) {
                        ForEach(GroupTemplate.allCases) { template in
                            Label(template.title, systemImage: template.systemImage).tag(template)
                        }
                    } label: {
                        Text("Type")
                    } currentValueLabel: {
                        // words alone, so the largest text sizes have room for them
                        Text(model.template.title)
                    }
                    NavigationLink {
                        GroupCurrencyPickerView(selection: $model.currencyCode)
                    } label: {
                        LabeledContent("Currency", value: CurrencyCatalog.name(for: model.currencyCode))
                    }
                }
            }
            .raisedSection()

            // laid out as in Group Settings: the dates get their own section
            if model.template == .trip {
                Section {
                    RaisedRows {
                        DatePicker("Starts", selection: $model.tripStart, displayedComponents: .date)
                        DatePicker("Ends", selection: $model.tripEnd, in: model.tripStart..., displayedComponents: .date)
                    }
                } header: {
                    SectionHeader("Trip").paperHeader()
                }
                .raisedSection()
            }

            membersSection

            Section {
                Toggle("Simplify Debts", isOn: $model.simplifiesDebts)
                    .tint(Ink.switchOn)
                    .raisedRow()
            } footer: {
                Text("Combines debts so the group settles with as few payments as possible.")
                    .paperFooter()
            }
            .raisedSection()
        }
        .keepsFriendSuggestionsInView(
            query: newMemberName, showing: !model.friendSuggestions(for: newMemberName).isEmpty
        )
        .keepsContactsRowInView(count: contactsAdded)
        .paperBackground()
        .navigationTitle("New Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) {
                    if hasUnsavedWork { confirmsDiscard = true } else { dismiss() }
                }
                // on Cancel itself, so the question points at the button that asked
                .confirmationDialog("Discard Changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                    Button("Discard Changes", role: .destructive) { dismiss() }
                    Button("Keep Editing", role: .cancel) {}
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create", action: create)
                    .disabled(!model.canCreate)
            }
        }
        .onChange(of: model.hasUnsavedWork(typing: newMemberName)) { _, unsaved in hasUnsavedWork = unsaved }
        .onChange(of: model.name) { model.nameChanged() }
        .onChange(of: model.tripStart) { model.tripStartChanged() }
        .contactPicker(isPresented: $showsContacts) { contact in
            guard model.addContact(contact) else { return sayWhyOnceContactsClose() }
            contactsAdded += 1
            ContactAdded.confirm(contact.name)
        }
        .alert("Couldn't Finish", isPresented: alreadyAddedBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alreadyAddedMessage ?? "")
        }
        .alert("Couldn't Create Group", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            // only the first time: coming back from a picker shouldn't pull the keyboard up again
            guard !didFocusName else { return }
            didFocusName = true
            nameFocused = true
        }
    }

    private var membersSection: some View {
        Section {
            RaisedRows {
                HStack(spacing: 12) {
                    // the name follows, here and below, so the disc would only repeat it
                    Group {
                        if let me = model.me {
                            AvatarView(person: me, size: 28)
                        } else {
                            AvatarView(name: String(localized: "You"), hue: PersonPalette.meIndex, size: 28)
                        }
                    }
                    .accessibilityHidden(true)
                    Text("You")
                }
                .accessibilityElement(children: .combine)
                ForEach(model.members) { member in
                    HStack(spacing: 12) {
                        // a person keeps the hue they will have everywhere; a new name stays neutral
                        // until it is created, since its hue is only assigned then
                        if let id = member.existingID {
                            AvatarView(name: member.name, id: id, size: 28)
                                .accessibilityHidden(true)
                        } else {
                            DraftAvatar(name: member.name)
                        }
                        Text(member.name)
                    }
                    .accessibilityElement(children: .combine)
                    .swipeActions(edge: .trailing) {
                        Button("Remove", systemImage: "person.badge.minus", role: .destructive) {
                            if let index = model.members.firstIndex(where: { $0.id == member.id }) {
                                model.removeMembers(at: IndexSet(integer: index))
                            }
                        }
                        .swipeActionStyle()
                    }
                }

                HStack {
                    TextField("Add by Name", text: $newMemberName)
                        .focused($memberFocused)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .onSubmit(addTypedMember)
                    Button("Add", systemImage: "plus.circle.fill", action: addTypedMember)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Add Person")
                        .disabled(newMemberName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .id(FriendSuggestionRows.fieldID)
                FriendSuggestionRows(
                    query: newMemberName,
                    matches: model.friendSuggestions(for: newMemberName),
                    isAdded: { model.isSelected($0) },
                    offersNewPerson: model.offersNewPerson(for: newMemberName),
                    pick: { friend in
                        model.toggle(friend)
                        memberAdded()
                    },
                    addNewPerson: {
                        if model.addMember(named: newMemberName) { memberAdded() }
                    }
                )
                if !model.friends.isEmpty {
                    NavigationLink {
                        FriendPickerView(
                            friends: model.friends, isSelected: { model.isSelected($0) }, toggle: { model.toggle($0) }
                        )
                    } label: {
                        Label("Add from Friends", systemImage: "person.2").labelStyle(.cardRow)
                    }
                }
                Button("Add from Contacts", systemImage: "person.crop.circle.badge.plus") {
                    showsContacts = true
                }
                .labelStyle(.cardRow)
                .id(ContactAdded.rowID)
            }
        } header: {
            SectionHeader("Members").paperHeader()
        } footer: {
            Text(GroupInvites.unavailableReason ?? String(localized: "You can invite people after you create the group."))
                .paperFooter()
        }
        .raisedSection()
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private var alreadyAddedBinding: Binding<Bool> {
        Binding(get: { model.alreadyAddedMessage != nil }, set: { if !$0 { model.alreadyAddedMessage = nil } })
    }

    /// An alert raised while the contact picker is still up or closing is lost, so the reason a contact wasn't
    /// added waits until the picker has gone.
    private func sayWhyOnceContactsClose() {
        let reason = model.alreadyAddedMessage
        model.alreadyAddedMessage = nil
        Task {
            await PresentedScreens.waitForContactPickerToClose()
            model.alreadyAddedMessage = reason
        }
    }

    private func addTypedMember() {
        if model.addTypedMember(newMemberName) { memberAdded() }
    }

    /// Clears the field and keeps the keyboard up for the next name.
    private func memberAdded() {
        newMemberName = ""
        memberFocused = true
    }

    private func create() {
        guard !model.hasCreated else { return }
        // cleared, so trying again after an error doesn't read the same text as someone else
        let leftover = newMemberName
        newMemberName = ""
        do {
            let id = try model.create(leftoverName: leftover)
            Haptics.play(.success)
            onCreated(id)
        } catch {
            errorMessage = GroupErrorMessage.text(for: error)
        }
    }
}

/// A neutral disc for a name that isn't a person yet.
private struct DraftAvatar: View {
    let name: String

    @ScaledMetric(relativeTo: .body) private var scaled: CGFloat = 28

    var body: some View {
        let diameter = AvatarView.diameter(scaled: scaled, base: 28)
        Circle()
            .fill(Ink.tertiary)
            .frame(width: diameter, height: diameter)
            .overlay {
                Text(AvatarStyle.initials(for: name))
                    .font(.system(size: diameter * 0.4, weight: .medium))
                    .foregroundStyle(Ink.text)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
            .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview {
    CreateGroupView()
        .environment(\.dataServices, SampleData.previewServices())
}
#endif
