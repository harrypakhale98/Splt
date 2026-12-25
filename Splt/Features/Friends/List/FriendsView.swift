import SpltCore
import SwiftUI

/// The Friends tab: everyone you split with and what is owed between you.
struct FriendsView: View {
    @Environment(Router.self) private var router
    @Environment(\.dataServices) private var services
    @Namespace private var zoomNamespace

    var body: some View {
        @Bindable var router = router

        NavigationStack(path: $router.friendsPath) {
            Group {
                if let services {
                    FriendsContent(services: services)
                } else {
                    EmptyStateView.dataUnavailable
                }
            }
            .navigationTitle("Friends")
            .environment(\.zoomNamespace, zoomNamespace)
            .routeDestinations()
        }
    }
}

private struct FriendsContent: View {
    @Environment(Router.self) private var router

    @State private var model: FriendsViewModel
    @State private var settleRequest: SettleRequest?
    @State private var remindTarget: RemindTarget?
    @State private var expenseTarget: ExpenseTarget?
    /// The friend the block alert asks about, while it shows.
    @State private var blockTarget: Person?
    @AppStorage("friends.showsSettled") private var showsSettled = false

    init(services: DataServices) {
        _model = State(initialValue: FriendsViewModel(services: services))
    }

    var body: some View {
        @Bindable var model = model
        let sections = model.sections

        List {
            if !model.hasNoFriends, model.query.isEmpty {
                Section {
                    NetPositionHero(
                        scope: .friends,
                        totals: model.totals,
                        owedBy: BalanceParty.owing(you: model.summaries),
                        owedTo: BalanceParty.owed(byYou: model.summaries)
                    )
                    .paperRow(bottom: 16)
                }
                if model.unreadableCount > 0 {
                    Section {
                        NewerVersionNote(count: model.unreadableCount)
                    }
                }
            }
            section("Owes you", sections.owesYou, titled: sections.titlesOpen)
            section("You owe", sections.youOwe, titled: sections.titlesOpen)
            section("Both ways", sections.mixed, titled: sections.titlesOpen)
            settledSection(sections)
            if model.query.isEmpty, !model.hiddenSummaries.isEmpty {
                Section {
                    NavigationLink {
                        HiddenFriendsView(model: model)
                    } label: {
                        LabeledContent("Hidden and Blocked", value: model.hiddenSummaries.count, format: .number)
                    }
                    .raisedRow()
                }
            }
        }
        .listStyle(.plain)
        .listRowSeparatorTint(Ink.hairline)
        .paperBackground()
        .searchable(text: $model.query, prompt: "Search friends")
        .refreshable { model.refresh() }
        .overlay { emptyState(sections) }
        .toolbar {
            AccountToolbarItem()
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Add Friend", systemImage: "person.badge.plus") {
                    router.present(.newFriend)
                }
                addExpenseMenu
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: FriendVisibilityStore.didChange)) { _ in
            model.visibilityDidChange()
        }
        .settleFlow($settleRequest)
        .sheet(item: $remindTarget) { target in
            RemindSheet(friend: target.person, owed: target.owed, groupNames: target.groupNames)
        }
        .sheet(item: $expenseTarget) { target in
            ExpenseFormView(mode: .add(groupID: target.groupID, prefill: nil))
        }
        .closingSheetsOnLink {
            remindTarget = nil
            expenseTarget = nil
        }
        .blockConfirmation(for: $blockTarget) { person in
            Motion.perform { model.setState(.blocked, for: person.id) }
        }
        .alert("Couldn't Finish", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// Starts an expense with one friend, outside any shared group. With nobody to choose it does what it does on
    /// the other tabs, which says how to start when there is no group either.
    @ViewBuilder
    private var addExpenseMenu: some View {
        let friends = model.expenseFriends
        if friends.isEmpty {
            Button("Add Expense", systemImage: "plus") { router.present(.addExpense) }
        } else {
            Menu("Add Expense", systemImage: "plus") {
                Section("Split with") {
                    ForEach(friends) { friend in
                        Button(friend.name) {
                            expenseTarget = model.expenseGroup(with: friend.id).map(ExpenseTarget.init)
                        }
                    }
                }
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ summaries: [FriendSummary], titled: Bool) -> some View {
        if !summaries.isEmpty {
            if titled {
                Section {
                    rows(summaries, isUnderHeader: true)
                } header: {
                    SectionHeader(title).paperHeader()
                }
            } else {
                // the rows say it themselves, so no header repeats it, as on Groups
                Section {
                    rows(summaries, isUnderHeader: false)
                }
            }
        }
    }

    @ViewBuilder
    private func settledSection(_ sections: FriendSections) -> some View {
        if sections.foldsSettled {
            // friends settled this week stay in view; the rest wait behind the button
            section("Settled up", showsSettled ? sections.allSettled : sections.justSettled, titled: sections.titlesSettled)
            Section {
                SettledFoldFooter(
                    hint: "Hiding friends you settled up with over a week ago",
                    showTitle: "Show \(sections.settled.count) Settled-Up Friends",
                    hideTitle: "Hide Settled-Up Friends",
                    isExpanded: $showsSettled
                )
            }
        } else {
            section("Settled up", sections.allSettled, titled: sections.titlesSettled)
        }
    }

    private func rows(_ summaries: [FriendSummary], isUnderHeader: Bool) -> some View {
        RaisedRows {
            ForEach(summaries) { summary in
                NavigationLink(value: Route.friend(summary.id.rawValue)) {
                    FriendRow(summary: summary, isUnderHeader: isUnderHeader)
                }
                .zoomSource(for: .friend(summary.id.rawValue))
                .swipeActions(edge: .leading) {
                    if !summary.isSettled {
                        Button("Settle Up", systemImage: "checkmark.circle") {
                            settleRequest = model.settleRequest(for: summary)
                        }
                        .swipeActionStyle()
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("Hide", systemImage: "eye.slash") {
                        Motion.perform { model.setState(.hidden, for: summary.id) }
                    }
                    .swipeActionStyle()
                    if summary.balance.contains(where: \.isPositive) {
                        Button("Remind", systemImage: "bell") {
                            remindTarget = RemindTarget(summary: summary, model: model)
                        }
                        .swipeActionStyle()
                    }
                }
                .raisedContextMenuShape()
                .contextMenu { menu(for: summary) }
            }
        }
    }

    @ViewBuilder
    private func menu(for summary: FriendSummary) -> some View {
        if !summary.isSettled {
            Button("Settle Up", systemImage: "checkmark.circle") {
                settleRequest = model.settleRequest(for: summary)
            }
        }
        if summary.balance.contains(where: \.isPositive) {
            Button("Remind", systemImage: "bell") {
                remindTarget = RemindTarget(summary: summary, model: model)
            }
        }
        Button("Hide", systemImage: "eye.slash") {
            Motion.perform { model.setState(.hidden, for: summary.id) }
        }
        Button("Block", systemImage: "nosign", role: .destructive) {
            blockTarget = summary.person
        }
    }

    @ViewBuilder
    private func emptyState(_ sections: FriendSections) -> some View {
        if model.hasNoFriends {
            EmptyStateView(
                title: "No Friends Yet",
                systemImage: "person.2",
                description: "Add friends to split bills and see who owes what.",
                actionTitle: "Add Friend",
                action: { router.present(.newFriend) }
            )
        } else if sections.isEmpty, !model.query.isEmpty {
            EmptyStateView.search(query: model.query)
        } else if sections.isEmpty {
            EmptyStateView(
                title: "Everyone Is Hidden",
                systemImage: "eye.slash",
                description: "Your friends are hidden or blocked. Bring them back from Hidden and Blocked."
            )
        }
    }
}

extension BalanceParty {
    init(_ summary: FriendSummary) {
        self.init(person: summary.person, amounts: summary.balance)
    }

    /// The friends who owe you something, in any currency.
    static func owing(you friends: [FriendSummary]) -> [BalanceParty] {
        friends.filter { $0.balance.contains(where: \.isPositive) }.map(BalanceParty.init)
    }

    /// The friends you only owe.
    static func owed(byYou friends: [FriendSummary]) -> [BalanceParty] {
        friends.filter { !$0.isSettled && !$0.balance.contains(where: \.isPositive) }.map(BalanceParty.init)
    }
}

extension BalanceStrip {
    /// The strip of the Friends tab, which the Your Balance widget shows too.
    init(friends: [FriendSummary], unitValues: [String: Double] = [:]) {
        self.init(owedBy: BalanceParty.owing(you: friends), owedTo: BalanceParty.owed(byYou: friends), unitValues: unitValues)
    }
}

/// What the remind sheet needs about one friend.
private struct RemindTarget: Identifiable {
    let person: Person
    let owed: [Money]
    let groupNames: [String]

    var id: PersonID { person.id }

    @MainActor
    init(summary: FriendSummary, model: FriendsViewModel) {
        person = summary.person
        owed = summary.balance.filter(\.isPositive)
        groupNames = SettleLeg.groupNamesForReminder(model.settleRequest(for: summary)?.legs ?? [])
    }
}

#if DEBUG
#Preview("Friends") {
    FriendsView()
        .environment(Router())
        .environment(\.dataServices, SampleData.previewServices())
}

#Preview("Empty") {
    FriendsView()
        .environment(Router())
        .environment(\.dataServices, try? DataServices.inMemory())
}

#Preview("Large text") {
    FriendsView()
        .environment(Router())
        .environment(\.dataServices, SampleData.previewServices())
        .dynamicTypeSize(.accessibility3)
}
#endif
