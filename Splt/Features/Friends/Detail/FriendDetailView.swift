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
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var model: FriendDetailModel
    @State private var settleRequest: SettleRequest?
    @State private var expenseTarget: ExpenseTarget?
    @State private var showsRemind = false
    @State private var showsEdit = false
    @State private var showsMerge = false
    /// The invite made for this person, while it is being sent.
    @State private var inviteRequest: InviteRequest?
    /// The person the block alert asks about, while it shows.
    @State private var blockTarget: Person?
    @State private var asksToDelete = false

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
                .paperBackground()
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
        .sheet(isPresented: $showsEdit, onDismiss: model.refresh) {
            if let friend = model.friend, let services {
                EditFriendView(friend: friend, services: services)
            }
        }
        .sheet(isPresented: $showsMerge) {
            if let friend = model.friend, let services {
                MergeFriendView(placeholder: friend, services: services, merger: LivePlaceholderMerger(services: services)) { target in
                    router.replaceTop(with: .friend(target.id.rawValue))
                }
            }
        }
        .inviteSheet($inviteRequest, services: services)
        .closingSheetsOnLink {
            expenseTarget = nil
            showsRemind = false
            showsMerge = false
            showsEdit = false
            inviteRequest = nil
        }
        .blockConfirmation(for: $blockTarget) { _ in
            model.perform(.block)
            dismiss()
        }
        // an alert, as for Block: both are asked from the menu
        .alert("Delete \(ReminderMessage.firstName(model.friend?.name ?? ""))?", isPresented: $asksToDelete) {
            Button("Delete", role: .destructive) { if model.delete() { dismiss() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You don't share a group or any expenses. This can't be undone.")
        }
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
                invite: model.inviteOffer(canSend: GroupInvites.canSend), inviteProblem: GroupInvites.unavailableReason,
                groupNames: model.groupNames,
                onInvite: { inviteRequest = model.inviteRequest(for: $0) },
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
                            // large text has no room beside the name, so the amounts go underneath it
                            let stacked = typeSize.isAccessibilitySize
                            let layout = stacked
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
                            layout {
                                Text(row.name)
                                if !stacked { Spacer(minLength: 8) }
                                VStack(alignment: stacked ? .leading : .trailing) {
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
                SectionHeader("By group").plainListHeader()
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
                                    expense: expense, payerText: model.payerText(for: expense),
                                    withFriend: model.netWithFriend(in: expense),
                                    showsDate: model.timelineGrouping == .month
                                )
                            }
                        }
                    }
                } header: {
                    Text(model.timelineTitle(section, locale: locale)).sectionHeaderStyle().plainListHeader()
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
                SectionHeader("Payments").plainListHeader()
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
            Button("Edit\u{2026}", systemImage: "pencil") { showsEdit = true }
        }
        // only for a name nobody has joined as: someone who joined as a name is on Splt, like any other friend
        if friend.isWithoutTheApp {
            ToolbarItem(placement: .secondaryAction) {
                Button("Merge With\u{2026}", systemImage: "person.2.badge.gearshape") { showsMerge = true }
            }
        }
        ToolbarItemGroup(placement: .secondaryAction) {
            ForEach(model.visibilityActions, id: \.self) { action in
                visibilityButton(action, for: friend)
            }
        }
        if model.canDelete {
            ToolbarItem(placement: .secondaryAction) {
                Button("Delete Friend\u{2026}", systemImage: "trash", role: .destructive) { asksToDelete = true }
            }
        }
    }

    /// The words and symbols Hidden and Blocked uses.
    @ViewBuilder
    private func visibilityButton(_ action: FriendDetailModel.VisibilityAction, for friend: Person) -> some View {
        switch action {
        case .show:
            Button("Show in Friends", systemImage: "eye") { model.perform(.show) }
        case .unblock:
            Button("Unblock", systemImage: "hand.raised.slash") { model.perform(.unblock) }
        case .hide:
            Button("Hide", systemImage: "eye.slash") {
                model.perform(.hide)
                dismiss()
            }
        case .block:
            Button("Block\u{2026}", systemImage: "nosign", role: .destructive) { blockTarget = friend }
        }
    }

    // MARK: Helpers

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var asks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // only the payment itself is the button, so OK under a note keeps its own tap
            Button { asks = true } label: {
                summary
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(payment.isDeleted ? Text("Restore Payment") : Text("Undo Payment"))
            .confirmationDialog(sentence, isPresented: $asks, titleVisibility: .visible) {
                if payment.isDeleted {
                    Button("Restore Payment") { Motion.perform { model.restore(payment) } }
                } else {
                    Button("Undo Payment", role: .destructive) { Motion.perform { model.undo(payment) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: MoneyFormatting.magnitudeString(payment.amount, locale: locale))
            }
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
                    .tint(Ink.whiteLabelFill)
            } else {
                Button("Undo Payment", systemImage: "arrow.uturn.backward") { Motion.perform { model.undo(payment) } }
                    .tint(Ink.whiteLabelFill)
            }
        }
    }

    private var summary: some View {
        let isUndone = payment.isDeleted
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 2) {
            layout {
                Text(sentence)
                    .strikethrough(isUndone)
                if !stacked { Spacer(minLength: 8) }
                Text(MoneyFormatting.magnitudeString(payment.amount, locale: locale))
                    .font(Typeface.figure)
                    .strikethrough(isUndone)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .layoutPriority(1)
            }
            Text(verbatim: caption.drawable)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
        }
        .foregroundStyle(isUndone ? Ink.secondary : Ink.text)
        .accessibilityElement(children: .combine)
    }

    /// "Nov 14 · Cash · Undone", with the short date the expense rows use.
    private var caption: String {
        var parts = [ListDates.day(payment.date, locale: locale)]
        if !payment.note.isEmpty { parts.append(payment.note) }
        if payment.isDeleted { parts.append(String(localized: "Undone")) }
        return parts.joined(separator: " \u{00B7} ")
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
            .lineLimit(1)
            .minimumScaleFactor(0.6)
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
