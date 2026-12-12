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
    /// The friend the block dialog asks about, while it shows.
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
                        scope: "With friends",
                        totals: model.totals,
                        owedBy: model.summaries.filter { $0.balance.contains(where: \.isPositive) }.map(\.person),
                        owedTo: model.summaries.filter { !$0.isSettled && !$0.balance.contains(where: \.isPositive) }.map(\.person)
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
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

    /// Starts an expense with one friend, outside any shared group.
    private var addExpenseMenu: some View {
        let friends = model.expenseFriends
        return Menu("Add Expense", systemImage: "plus") {
            Section("Split With") {
                ForEach(friends) { friend in
                    Button(friend.name) {
                        expenseTarget = model.expenseGroup(with: friend.id).map(ExpenseTarget.init)
                    }
                }
            }
        }
        .disabled(friends.isEmpty)
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ summaries: [FriendSummary], titled: Bool) -> some View {
        if !summaries.isEmpty {
            if titled {
                Section {
                    rows(summaries)
                } header: {
                    SectionHeader(title)
                }
            } else {
                // the hero and the rows already say it, so no header repeats it, as on Groups
                Section {
                    rows(summaries)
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

    private func rows(_ summaries: [FriendSummary]) -> some View {
        RaisedRows {
            ForEach(summaries) { summary in
                NavigationLink(value: Route.friend(summary.id.rawValue)) {
                    FriendRow(summary: summary)
                }
                .zoomSource(for: .friend(summary.id.rawValue))
                .swipeActions(edge: .leading) {
                    if !summary.isSettled {
                        Button("Settle Up", systemImage: "checkmark.circle") {
                            settleRequest = model.settleRequest(for: summary)
                        }
                        .tint(Ink.text)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("Hide", systemImage: "eye.slash") {
                        Motion.perform { model.setState(.hidden, for: summary.id) }
                    }
                    .tint(Ink.secondary)
                    if summary.balance.contains(where: \.isPositive) {
                        Button("Remind", systemImage: "bell") {
                            remindTarget = RemindTarget(summary: summary, model: model)
                        }
                        .tint(Ink.text)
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
        Button("Block\u{2026}", systemImage: "nosign", role: .destructive) {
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
        groupNames = model.settleRequest(for: summary)?.legs
            .filter { !$0.youOwe }.map(\.groupName).uniqued() ?? []
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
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
