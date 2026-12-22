import SpltCore
import SwiftUI

/// One friend: balance, settle up, add expense, the groups behind the balance and what you share.
/// Pushed with `Route.friend`.
struct FriendDetailView: View {
    let friendID: PersonID

    @Environment(\.dataServices) private var services

    var body: some View {
        if let services {
            FriendDetailContent(friendID: friendID, services: services)
        } else {
            EmptyStateView.dataUnavailable
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The group a new expense with a friend opens in, as a sheet item.
struct ExpenseTarget: Identifiable {
    let groupID: GroupID
    var id: GroupID { groupID }
}

private struct FriendDetailContent: View {
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dataServices) private var services

    @State private var model: FriendDetailModel
    @State private var settleRequest: SettleRequest?
    @State private var expenseTarget: ExpenseTarget?
    @State private var showsRemind = false
    @State private var showsRename = false
    @State private var showsMerge = false
    /// The group an invite made for this person is being sent for.
    @State private var inviteGroup: SplitGroup?
    /// The person the block dialog asks about, while it shows.
    @State private var blockTarget: Person?
    @State private var newName = ""
    private let visibility = FriendVisibilityStore()

    init(friendID: PersonID, services: DataServices) {
        _model = State(initialValue: FriendDetailModel(friendID: friendID, services: services))
    }

    var body: some View {
        Group {
            if let friend = model.friend {
                List {
                    hero(friend)
                    groupBreakdown
                    timeline
                    paymentHistory
                }
                .listStyle(.plain)
                .listRowSeparatorTint(Ink.hairline)
                .paperBackground()
                .navigationTitle(friend.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar(friend) }
            } else if model.didLoad {
                EmptyStateView(
                    title: "Friend Not Found",
                    systemImage: "person.2",
                    description: "This person may have been removed."
                )
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .settleFlow($settleRequest)
        .sheet(item: $expenseTarget) { target in
            ExpenseFormView(mode: .add(groupID: target.groupID, prefill: nil))
        }
        .sheet(isPresented: $showsRemind) {
            if let friend = model.friend {
                RemindSheet(friend: friend, owed: model.owedToYou, groupNames: model.groupNamesOwedToYou)
            }
        }
        .sheet(isPresented: $showsMerge) {
            if let friend = model.friend, let services {
                MergeFriendView(placeholder: friend, services: services, merger: LivePlaceholderMerger(services: services)) { target in
                    router.replaceTop(with: .friend(target.id.rawValue))
                }
            }
        }
        .sheet(item: $inviteGroup) { group in
            if let friend = model.friend, let services {
                InvitePersonSheet(groupID: group.id, invitee: .person(friend), services: services)
            }
        }
        .closingSheetsOnLink {
            expenseTarget = nil
            showsRemind = false
            showsMerge = false
            inviteGroup = nil
        }
        .alert("Rename", isPresented: $showsRename) {
            TextField("Name", text: $newName)
            Button("Save") { model.rename(to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .blockConfirmation(for: $blockTarget) { _ in setVisibility(.blocked) }
        .alert("Couldn't Finish", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onAppear(perform: openPendingSettle)
        .onChange(of: model.didLoad) { openPendingSettle() }
        .onChange(of: router.pendingSettleFriend) { openPendingSettle() }
    }

    // MARK: Sections

    private func hero(_ friend: Person) -> some View {
        Section {
            FriendHero(
                friend: friend, balance: model.groupRows.flatMap(\.amounts), canSettle: model.settleRequest != nil,
                onSettle: { settleRequest = model.settleRequest },
                onAdd: { expenseTarget = model.expenseGroup().map(ExpenseTarget.init) }
            )
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            NewerVersionNote(count: model.unreadableCount)
        }
    }

    @ViewBuilder
    private var groupBreakdown: some View {
        if !model.groupRows.isEmpty {
            Section {
                RaisedRows {
                    ForEach(model.groupRows) { row in
                        NavigationLink(value: Route.group(row.groupID.rawValue)) {
                            HStack {
                                Text(row.name)
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing) {
                                    ForEach(row.amounts, id: \.currencyCode) { amount in
                                        BalanceFigure(money: amount)
                                    }
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            } header: {
                SectionHeader("By group")
            }
        }
    }

    @ViewBuilder
    private var timeline: some View {
        if model.expenses.isEmpty {
            Section {
                GroupPaperNote("Nothing shared yet.")
            }
        } else {
            ForEach(model.timeline) { section in
                Section {
                    RaisedRows {
                        ForEach(section.expenses, id: \.id) { expense in
                            NavigationLink(value: Route.expense(expense.id.rawValue)) {
                                FriendTimelineRow(
                                    expense: expense, payerName: model.payerText(for: expense),
                                    withFriend: model.netWithFriend(in: expense),
                                    showsDate: model.timelineGrouping == .month
                                )
                            }
                        }
                    }
                } header: {
                    Text(model.timelineTitle(section, locale: locale)).sectionHeaderStyle()
                }
            }
        }
    }

    @ViewBuilder
    private var paymentHistory: some View {
        if !model.payments.isEmpty {
            Section {
                RaisedRows {
                    ForEach(model.payments) { payment in
                        PaymentRow(payment: payment, model: model)
                    }
                }
            } header: {
                SectionHeader("Payments")
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbar(_ friend: Person) -> some ToolbarContent {
        if !model.owedToYou.isEmpty {
            ToolbarItem(placement: .secondaryAction) {
                Button("Remind \(ReminderMessage.firstName(friend.name))", systemImage: "bell") { showsRemind = true }
            }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Rename", systemImage: "pencil") {
                newName = friend.name
                showsRename = true
            }
        }
        // only for a name nobody has joined as: someone who joined as a name is on Splt, like any other friend
        if friend.isWithoutTheApp {
            let groups = invitableGroups(for: friend)
            if groups.count == 1, let group = groups.first {
                ToolbarItem(placement: .secondaryAction) {
                    Button("Invite \(firstName)", systemImage: "person.badge.plus") { inviteGroup = group }
                }
            } else if groups.count > 1 {
                ToolbarItem(placement: .secondaryAction) {
                    Menu("Invite \(firstName)", systemImage: "person.badge.plus") {
                        ForEach(groups) { group in
                            Button(SettleLeg.displayName(of: group)) { inviteGroup = group }
                        }
                    }
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Merge With\u{2026}", systemImage: "person.2.badge.gearshape") { showsMerge = true }
            }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Hide", systemImage: "eye.slash") { setVisibility(.hidden) }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Block\u{2026}", systemImage: "nosign", role: .destructive) { blockTarget = friend }
        }
    }

    // MARK: Helpers

    /// The groups an invite can be sent for: ones this person is in, while iCloud is on.
    private func invitableGroups(for friend: Person) -> [SplitGroup] {
        var canInvite = SyncRuntime.shared.status.isConnected
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sampledata") { canInvite = true }
        #endif
        guard canInvite, let services else { return [] }
        return ((try? services.groups.groups(includeArchived: false)) ?? [])
            .filter { $0.memberIDs.contains(friend.id) }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    private var firstName: String {
        model.friend.map { ReminderMessage.firstName($0.name) } ?? ""
    }

    /// The store tells the Friends list, which refreshes before this screen finishes closing.
    private func setVisibility(_ state: FriendVisibilityStore.State) {
        visibility.set(state, for: model.friendID)
        if state == .blocked {
            // a reminder that is already scheduled must not arrive for someone you blocked
            let friend = model.friendID
            Task { await ReminderScheduler().cancel(for: friend) }
        }
        dismiss()
    }

    private func openPendingSettle() {
        guard router.pendingSettleFriend == model.friendID.rawValue, model.didLoad else { return }
        router.pendingSettleFriend = nil
        // On the next turn: the link that asked for this also closes the sheets that are up, and
        // that must not take this one with it.
        let request = model.settleRequest
        Task { @MainActor in settleRequest = request }
    }
}

private struct PaymentRow: View {
    let payment: Payment
    let model: FriendDetailModel

    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            summary
            if let text = model.conflictText(for: payment.id) {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                // the label fills a 44 point target, so a tap finds the button and not just its word
                Button {
                    model.dismissConflictNote(for: payment.id)
                } label: {
                    Text("OK")
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
        .swipeActions {
            if payment.isDeleted {
                Button("Restore Payment", systemImage: "arrow.uturn.forward") { Motion.perform { model.restore(payment) } }
                    .tint(Ink.text)
            } else {
                Button("Undo Payment", systemImage: "arrow.uturn.backward") { Motion.perform { model.undo(payment) } }
                    .tint(Ink.owe)
            }
        }
    }

    private var summary: some View {
        let isUndone = payment.isDeleted
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(sentence)
                    .strikethrough(isUndone)
                Spacer(minLength: 8)
                Text(MoneyFormatting.magnitudeString(payment.amount, locale: locale))
                    .font(Typeface.figure)
                    .strikethrough(isUndone)
            }
            HStack(spacing: 6) {
                // the short date the expense rows use, with the year only when it isn't this one
                Text(payment.date, format: Calendar.current.isDate(payment.date, equalTo: .now, toGranularity: .year)
                     ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
                if !payment.note.isEmpty {
                    Text(payment.note)
                }
                if isUndone {
                    Text("Undone")
                }
            }
            .font(.footnote)
            .foregroundStyle(Ink.secondary)
        }
        .foregroundStyle(isUndone ? Ink.secondary : Ink.text)
        .accessibilityElement(children: .combine)
    }

    private var sentence: String {
        let payer = model.name(of: payment.payer), receiver = model.name(of: payment.receiver)
        if payment.payer == model.me?.id { return String(localized: "You paid \(receiver)") }
        if payment.receiver == model.me?.id { return String(localized: "\(payer) paid you") }
        return String(localized: "\(payer) paid \(receiver)")
    }
}

/// An amount in a row with a sign and a word, so direction never rests on color.
private struct BalanceFigure: View {
    let money: Money

    @Environment(\.locale) private var locale

    var body: some View {
        Text(MoneyFormatting.string(money, locale: locale, showsSign: true))
            .font(Typeface.figure)
            .foregroundStyle(Ink.direction(of: money.minorUnits))
            .accessibilityLabel(spoken)
    }

    private var spoken: String {
        let amount = MoneyFormatting.magnitudeString(money, locale: locale)
        return money.isPositive ? String(localized: "owes you \(amount)") : String(localized: "you owe \(amount)")
    }
}

#if DEBUG
#Preview("Owes you") {
    let services = SampleData.previewServices()
    let maya = PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000011")!)
    NavigationStack { FriendDetailView(friendID: maya) }
        .environment(Router())
        .environment(\.dataServices, services)
}

#Preview("Large text") {
    let services = SampleData.previewServices()
    let priya = PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000013")!)
    NavigationStack { FriendDetailView(friendID: priya) }
        .environment(Router())
        .environment(\.dataServices, services)
        .dynamicTypeSize(.accessibility3)
}
#endif
