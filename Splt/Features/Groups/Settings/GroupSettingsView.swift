import PhotosUI
import SpltCore
import SwiftUI

/// Rename, change the cover photo, symbol, currency and trip details, manage members, invite, export, leave or delete.
struct GroupSettingsView: View {
    let groupID: GroupID
    /// Opens scrolled to the member list, for the group screen's "2 of 5 joined".
    var opensAtMembers = false
    /// Called after the group is deleted or you leave it, so the screen behind can step back.
    var onGroupRemoved: () -> Void = {}

    @Environment(\.dataServices) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router: Router?

    var body: some View {
        NavigationStack { content }
            // set by the form below; cleared here because the form also disappears under a pushed picker
            .onDisappear { router?.hasUnsavedForm = false }
    }

    @ViewBuilder
    private var content: some View {
        if let services {
            GroupSettingsForm(
                groupID: groupID, services: services, opensAtMembers: opensAtMembers, onGroupRemoved: onGroupRemoved
            )
        } else {
            EmptyStateView.dataUnavailable
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", role: .close) { dismiss() }
                    }
                }
        }
    }
}

/// The cover photo, members, archive and exports take effect as soon as they are tapped, so there is no
/// Cancel to suggest otherwise. Done saves the name, symbol, currency, trip fields and default split.
private struct GroupSettingsForm: View {
    let opensAtMembers: Bool
    let onGroupRemoved: () -> Void

    private var canInvite: Bool { GroupInvites.canSend }

    /// A member, and for someone still waiting to get the group, an Invite that sends a link made for them.
    private func memberRow(_ row: GroupSettingsViewModel.MemberRow) -> some View {
        MemberStatusRow(
            person: row.person,
            name: row.isMe ? String(localized: "You") : row.person.name,
            memberIDs: model.memberRows.map(\.person.id),
            status: model.status(of: row),
            invite: canInvite ? { invite(.person(row.person)) } : nil
        )
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.groupSharing) private var sharing
    @Environment(\.locale) private var locale
    @Environment(Router.self) private var router: Router?
    @State private var model: GroupSettingsViewModel
    @State private var showsContacts = false
    @State private var contactsAdded = 0
    @State private var showsDeleteConfirmation = false
    /// A shared group waiting for the person to say archiving it for everyone is what they want.
    @State private var showsArchiveConfirmation = false
    @State private var showsLeaveConfirmation = false
    @State private var newMemberName = ""
    @FocusState private var memberFocused: Bool
    @State private var showsPhotoPicker = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showsCamera = false
    /// The invite being sent: for one member still waiting, or for anyone.
    @State private var inviteRequest: InviteRequest?
    @State private var access = ManageAccess()
    /// Your name is asked for before Manage Access too, since it can send an invite itself.
    @State private var asksNameForAccess = false
    private let services: DataServices

    init(groupID: GroupID, services: DataServices, opensAtMembers: Bool, onGroupRemoved: @escaping () -> Void) {
        self.opensAtMembers = opensAtMembers
        self.onGroupRemoved = onGroupRemoved
        self.services = services
        _model = State(initialValue: GroupSettingsViewModel(groupID: groupID, services: services))
    }

    var body: some View {
        @Bindable var model = model

        Group {
            if model.group != nil {
                form
            } else if model.didLoad {
                EmptyStateView(
                    title: "Group Not Found",
                    systemImage: "person.3",
                    description: "This group may have been deleted."
                )
                .paperBackground()
            }
        }
        .navigationTitle("Group Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.group != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: save)
                        .disabled(!model.canSave)
                }
            } else {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                }
            }
        }
        // a swipe would drop a saveable edit, so only Done closes it then; an edit that can't be
        // saved (an empty name) can still be swiped away, so the sheet never traps you
        .interactiveDismissDisabled(model.hasFieldEdits && model.canSave)
        // a link waits for the same edits instead of closing the sheet over them
        .onChange(of: model.hasFieldEdits && model.canSave, initial: true) { _, unsaved in
            router?.hasUnsavedForm = unsaved
        }
        .onAppear { model.locale = locale }
        .task { await model.loadSharing(using: sharing) }
        // making the first invite shares the group, which is when Manage Access appears
        .inviteSheet($inviteRequest, services: services, onClose: reloadSharing)
        .manageAccessSheet(access, onClose: reloadSharing)
        .inviteNameQuestion($asksNameForAccess, services: services) { Task { await openAccess() } }
        .contactPicker(isPresented: $showsContacts) { contact in
            guard model.addMember(named: contact.name, contactHint: contact.contactHint) else { return sayWhyOnceContactsClose() }
            contactsAdded += 1
            ContactAdded.confirm(contact.name)
        }
        .alert("Can't Remove", isPresented: blockedBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.blockedMessage ?? "")
        }
        .keptAccessAlert($model.keptAccess) {
            Task {
                // the sheet can't open while the alert is still closing
                await PresentedScreens.waitForAlertToClose()
                await openAccess()
            }
        }
        .alert("Can't Leave", isPresented: leaveBlockedBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.leaveBlockedMessage ?? "")
        }
        .alert("Couldn't Finish", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var form: some View {
        @Bindable var model = model

        return Form {
            Section {
                RaisedRows {
                    // a one-to-one group is called after the other person, so there is no name to change
                    if !model.isDirect {
                        TextField("Group Name", text: $model.name)
                            .textInputAutocapitalization(.words)
                    }
                    if model.canHaveCover {
                        coverRow
                    }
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
                    NavigationLink {
                        GroupCurrencyPickerView(selection: $model.currencyCode)
                    } label: {
                        LabeledContent("Currency", value: CurrencyCatalog.name(for: model.currencyCode))
                    }
                }
            } footer: {
                if model.canHaveCover {
                    Text("The photo shows on the group and in your list of groups. Without a photo, the symbol shows.")
                        .paperFooter()
                }
            }
            .raisedSection()

            if model.isTrip {
                tripSection
            }

            membersSection

            GroupInviteSection(
                canInvite: canInvite, isSharedByMe: model.isSharedByMe, isPreparingAccess: access.isPreparing,
                invite: { invite(.everyone) }, manageAccess: { Task { await openAccess() } }
            )

            defaultSplitSection

            exportSection

            Section {
                RaisedRows {
                    if model.group?.isArchived == true {
                        Button("Restore Group", systemImage: "tray.and.arrow.up") {
                            model.toggleArchived()
                        }
                    } else {
                        Button("Archive Group", systemImage: "archivebox") {
                            // a group other people have asks first; one that is only yours goes straight away
                            if model.asksBeforeArchiving {
                                showsArchiveConfirmation = true
                            } else {
                                model.toggleArchived()
                            }
                        }
                        .archiveConfirmation(isPresented: $showsArchiveConfirmation) { model.toggleArchived() }
                    }
                    // you leave a group you joined and delete one of your own, never the other way round
                    if model.canLeave {
                        Button(role: .destructive) {
                            if let reason = model.leaveBlock {
                                model.leaveBlockedMessage = reason
                            } else {
                                showsLeaveConfirmation = true
                            }
                        } label: {
                            Label("Leave Group", systemImage: "rectangle.portrait.and.arrow.right")
                                .foregroundStyle(Ink.owe)
                        }
                        .confirmationDialog("Leave Group?", isPresented: $showsLeaveConfirmation, titleVisibility: .visible) {
                            Button("Leave Group", role: .destructive, action: leave)
                        } message: {
                            Text("You stop seeing this group. The others keep it.")
                        }
                        .dropsQuestionWhenGone($showsLeaveConfirmation)
                    }
                    if model.canDelete {
                        Button(role: .destructive) {
                            showsDeleteConfirmation = true
                        } label: {
                            Label("Delete Group", systemImage: "trash")
                                .foregroundStyle(Ink.owe)
                        }
                        .confirmationDialog("Delete Group?", isPresented: $showsDeleteConfirmation, titleVisibility: .visible) {
                            Button("Delete Group", role: .destructive, action: delete)
                        } message: {
                            Text("Every expense and payment in this group is removed for everyone. This can't be undone.")
                        }
                        .dropsQuestionWhenGone($showsDeleteConfirmation)
                    }
                }
                .labelStyle(.cardRow)
            }
            .raisedSection()
        }
        .keepsFriendSuggestionsInView(
            query: newMemberName, showing: !model.friendSuggestions(for: newMemberName).isEmpty
        )
        .keepsContactsRowInView(count: contactsAdded)
        .opensScrolled(to: model.memberRows.first?.id, when: opensAtMembers)
        .paperBackground()
        .onChange(of: model.tripStart) { model.tripStartChanged() }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await model.setCover(data)
                } else {
                    model.errorMessage = String(localized: "That photo couldn't be read. Try another one.")
                }
            }
        }
        .fullScreenCover(isPresented: $showsCamera) {
            CameraPicker(
                onFinish: { data in
                    showsCamera = false
                    Task { await model.setCover(data) }
                },
                onCancel: { showsCamera = false }
            )
            .ignoresSafeArea()
        }
    }

    /// Opens a menu to pick, take or remove the photo. Shows the photo itself, or Add without one.
    private var coverRow: some View {
        Menu {
            Button("Choose from Photos", systemImage: "photo.on.rectangle") { showsPhotoPicker = true }
            if CameraPicker.isSupported {
                Button("Take Photo", systemImage: "camera") { showsCamera = true }
            }
            if model.coverFileName != nil {
                Divider()
                Button("Remove Photo", systemImage: "trash", role: .destructive) { model.removeCover() }
            }
        } label: {
            HStack {
                Text("Cover Photo")
                    .foregroundStyle(Ink.text)
                Spacer()
                if model.isChangingCover {
                    ProgressView()
                } else if let cover = model.coverFileName {
                    // until the photo arrives from another phone, a plain photo mark stands in
                    CoverThumbnail(fileName: cover, store: .covers, side: 32) {
                        Image(systemName: "photo").foregroundStyle(Ink.secondary)
                    }
                } else {
                    Text("Add")
                        .foregroundStyle(Ink.secondary)
                }
                RowChevron(kind: .actions)
            }
            .contentShape(Rectangle())
        }
        .disabled(model.isChangingCover)
        .accessibilityLabel("Cover Photo")
        .accessibilityValue(model.coverFileName == nil ? String(localized: "None") : String(localized: "Photo"))
    }

    private var defaultSplitSection: some View {
        @Bindable var model = model

        return Section {
            RaisedRows {
                NavigationLink {
                    DefaultSplitEditor(draft: $model.splitDraft, people: model.memberRows.map(\.person), me: model.myRow?.person.id)
                } label: {
                    LabeledContent("Default Split", value: model.splitDraft.method.title)
                }
            }
        } footer: {
            Text("New expenses in this group start with this split.")
                .paperFooter()
        }
        .raisedSection()
    }

    private var tripSection: some View {
        @Bindable var model = model

        return Section {
            RaisedRows {
                DatePicker("Starts", selection: $model.tripStart, displayedComponents: .date)
                DatePicker("Ends", selection: $model.tripEnd, in: model.tripStart..., displayedComponents: .date)
                Toggle("Pin Exchange Rate", isOn: $model.pinsRate.motion())
                    .tint(Ink.switchOn)
                if model.pinsRate {
                    NavigationLink {
                        GroupCurrencyPickerView(selection: $model.rateCurrencyCode)
                    } label: {
                        LabeledContent("Other Currency", value: CurrencyCatalog.name(for: model.rateCurrencyCode))
                    }
                    LabeledContent("1 \(model.rateCurrencyCode) in \(model.currencyCode)") {
                        TextField("Rate", text: $model.rateText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            // typed here, so not the grey of a value that is only read
                            .foregroundStyle(Ink.text)
                    }
                }
            }
        } header: {
            SectionHeader("Trip").paperHeader()
        } footer: {
            if model.pinsRate {
                Text("Expenses in the other currency show what they come to at this rate, not the daily one. Balances stay in each currency.")
                    .paperFooter()
            }
        }
        .raisedSection()
    }

    private var membersSection: some View {
        Section {
            RaisedRows {
                ForEach(model.memberRows) { row in
                    memberRow(row)
                    .swipeActions(edge: .trailing) {
                        if !row.isMe, !model.isDirect {
                            Button("Remove", systemImage: "person.badge.minus", role: .destructive) {
                                model.remove(row)
                            }
                            .swipeActionStyle()
                        }
                    }
                    // where the joined line on the group screen opens the sheet
                    .id(row.id)
                }
                // one-to-one expenses are always the two of you
                if !model.isDirect { addMemberRows }
            }
        } header: {
            SectionHeader("Members").paperHeader()
        } footer: {
            if !model.isDirect {
                Text("Someone can be removed once they are settled up.")
                    .paperFooter()
            }
        }
        .raisedSection()
    }

    @ViewBuilder
    private var addMemberRows: some View {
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
            isAdded: { model.isMember($0) },
            offersNewPerson: model.offersNewPerson(for: newMemberName),
            pick: { friend in
                model.addFriend(friend)
                memberAdded()
            },
            addNewPerson: {
                if model.addMember(named: newMemberName) { memberAdded() }
            }
        )
        if !model.friends.isEmpty {
            // the same picker as New Group. A tap adds the friend straight away. Someone already in
            // the group is ticked and can't be tapped, because removing is a swipe on the member list.
            NavigationLink {
                FriendPickerView(
                    friends: model.friends, isSelected: { model.isMember($0) }, toggle: { model.addFriend($0) },
                    canToggle: { !model.isMember($0) }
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

    private var exportSection: some View {
        Section {
            RaisedRows {
                GroupExportRow(
                    groupName: model.title, leftOut: model.exportLeftOut, state: { model.exportState($0) }
                ) { kind in
                    Task { await model.prepareExport(kind) }
                }
            }
        }
        .raisedSection()
    }

    private var blockedBinding: Binding<Bool> {
        Binding(get: { model.blockedMessage != nil }, set: { if !$0 { model.blockedMessage = nil } })
    }

    private var leaveBlockedBinding: Binding<Bool> {
        Binding(get: { model.leaveBlockedMessage != nil }, set: { if !$0 { model.leaveBlockedMessage = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    private func invite(_ invitee: Invitee) {
        inviteRequest = InviteRequest(groupID: model.groupID, invitee: invitee)
    }

    private func openAccess() async {
        guard !InviteNameQuestion().isDue(services: services) else {
            asksNameForAccess = true
            return
        }
        await access.open(group: model.groupID, symbol: model.symbol, coverFileName: model.coverFileName)
    }

    /// Asks iCloud again whose group this is and who has it, after a sheet that can change that.
    private func reloadSharing() {
        Task { await model.loadSharing(using: sharing) }
    }

    /// An alert raised while the contact picker is still up or closing is lost, so the reason a contact wasn't
    /// added waits until the picker has gone.
    private func sayWhyOnceContactsClose() {
        let reason = model.errorMessage
        model.errorMessage = nil
        Task {
            await PresentedScreens.waitForContactPickerToClose()
            model.errorMessage = reason
        }
    }

    private func addTypedMember() {
        if model.addTypedMember(newMemberName) { memberAdded() }
    }

    /// Clears the field and keeps the keyboard up for the next name, as in New Group.
    private func memberAdded() {
        newMemberName = ""
        memberFocused = true
    }

    private func delete() {
        if model.delete() {
            DeletionFeedback.give(String(localized: "Group deleted"))
            dismiss()
            onGroupRemoved()
        }
    }

    private func leave() {
        Task {
            if await model.leave(using: sharing) {
                dismiss()
                onGroupRemoved()
            }
        }
    }

    private func save() {
        // deleted on another phone while this was open: the sheet now says so, and can be closed
        guard model.checkGroupExists() else { return }
        // a name typed but not added yet would be lost with the sheet
        guard model.addLeftoverMember(newMemberName) else { return }
        newMemberName = ""
        do {
            try model.save()
            dismiss()
        } catch {
            model.errorMessage = GroupErrorMessage.text(for: error)
        }
    }
}

private extension View {
    /// Says someone just removed still has the group, or may, and where the owner ends that.
    func keptAccessAlert(
        _ kept: Binding<GroupSettingsViewModel.KeptAccess?>, manageAccess: @escaping () -> Void
    ) -> some View {
        alert(
            kept.wrappedValue?.title ?? "",
            isPresented: Binding(get: { kept.wrappedValue != nil }, set: { if !$0 { kept.wrappedValue = nil } }),
            presenting: kept.wrappedValue
        ) { shown in
            if shown.canManageAccess {
                Button("Manage Access", action: manageAccess)
                Button("Not Now", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { shown in
            Text(shown.message)
        }
    }

    /// Scrolls the form to the row with `id` as it first shows, when `isOn`. Coming back from a picker
    /// leaves it where it is.
    func opensScrolled<ID: Hashable & Sendable>(to id: ID?, when isOn: Bool) -> some View {
        modifier(OpensScrolled(id: id, isOn: isOn))
    }
}

private struct OpensScrolled<ID: Hashable & Sendable>: ViewModifier {
    let id: ID?
    let isOn: Bool
    @State private var didScroll = false

    /// Room above the row for its section's header. A list scrolls a row to just under the sheet's bar,
    /// which leaves the header above it under the bar's blur, so a sheet that opens scrolled starts its
    /// rows this much lower. It grows with the text, as the header does.
    @ScaledMetric(relativeTo: .subheadline) private var headerRoom: CGFloat = 48

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            withRoom(content).task {
                guard isOn, !didScroll, let id else { return }
                didScroll = true
                // after the first layout, or there is nothing to scroll to yet. No animation: the sheet
                // rises already showing the members.
                await Task.yield()
                proxy.scrollTo(id, anchor: .top)
            }
        }
    }

    @ViewBuilder
    private func withRoom(_ content: Content) -> some View {
        if isOn {
            content.safeAreaPadding(.top, headerRoom)
        } else {
            content
        }
    }
}

#if DEBUG
#Preview {
    let services = SampleData.previewServices()
    let trip = (try? services.groups.groups(includeArchived: false).first { $0.kind == .trip }) ?? nil
    if let trip {
        GroupSettingsView(groupID: trip.id)
            .environment(\.dataServices, services)
    }
}
#endif
