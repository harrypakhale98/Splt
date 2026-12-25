import SpltCore
import SwiftUI

/// The Groups tab: your balance in every group, with search, archive and a way to start a new one.
struct GroupsListView: View {
    @Environment(Router.self) private var router
    @Environment(\.dataServices) private var services
    @Namespace private var zoomNamespace

    var body: some View {
        @Bindable var router = router

        NavigationStack(path: $router.groupsPath) {
            Group {
                if let services {
                    GroupsListContent(services: services)
                } else {
                    EmptyStateView.dataUnavailable
                        .navigationTitle("Groups")
                }
            }
            .environment(\.zoomNamespace, zoomNamespace)
            .routeDestinations()
        }
    }
}

private struct GroupsListContent: View {
    @Environment(Router.self) private var router
    @Environment(\.groupSharing) private var sharing
    @State private var model: GroupsListViewModel
    /// The group whose row is asking about deleting it.
    @State private var pendingDelete: GroupID?
    /// A shared group waiting for the person to say archiving it for everyone is what they want.
    @State private var pendingArchive: GroupID?
    @State private var settingsGroup: SplitGroup?
    @AppStorage("groups.showsSettled") private var showsSettled = false

    init(services: DataServices) {
        _model = State(initialValue: GroupsListViewModel(services: services))
    }

    var body: some View {
        @Bindable var model = model

        List {
            if model.hasGroups && !model.isSearching {
                Section {
                    NetPositionHero(scope: "Across all groups", totals: model.totals, owedBy: model.owedBy, owedTo: model.owedTo)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            if !model.active.isEmpty {
                Section {
                    ForEach(model.active) { summary in
                        row(summary)
                    }
                }
            }
            if !model.settled.isEmpty && model.active.isEmpty {
                // with nothing above them the hero already says they are settled, so no header repeats it
                Section {
                    ForEach(model.settled) { summary in
                        row(summary)
                    }
                }
            } else if !model.settled.isEmpty {
                if showsSettled || !model.foldsSettled {
                    Section {
                        ForEach(model.settled) { summary in
                            row(summary)
                        }
                    } header: {
                        SectionHeader("Settled up").plainListHeader()
                    }
                }
                if model.foldsSettled {
                    Section {
                        SettledFoldFooter(
                            hint: "Hiding groups settled up over a week ago",
                            showTitle: "Show \(model.settled.count) Settled-Up Groups",
                            hideTitle: "Hide Settled-Up Groups",
                            isExpanded: $showsSettled
                        )
                    }
                }
            }
            if !model.archived.isEmpty {
                Section {
                    ForEach(model.archived) { summary in
                        row(summary)
                    }
                } header: {
                    SectionHeader("Archived").plainListHeader()
                }
            }
        }
        .listStyle(.plain)
        .listRowSeparatorTint(Ink.hairline)
        .paperBackground()
        .overlay { emptyState }
        .navigationTitle("Groups")
        .searchable(text: $model.query, prompt: "Search groups")
        .refreshable { model.refresh() }
        .toolbar {
            AccountToolbarItem()
            ToolbarItemGroup(placement: .primaryAction) {
                Button("New Group", systemImage: "person.2.badge.plus") {
                    router.present(.newGroup)
                }
                Button("Add Expense", systemImage: "plus") {
                    router.present(.addExpense)
                }
                .disabled(!model.hasGroups)
            }
        }
        // a sheet, as from the group screen, so Done is the one way out and nothing is dropped by Back
        .sheet(item: $settingsGroup) { group in
            GroupSettingsView(groupID: group.id, onGroupRemoved: { model.refresh() })
        }
        .closingSheetsOnLink {
            settingsGroup = nil
        }
        .onAppear { model.refresh() }
        // again when sync connects, which is when it first knows whose group is whose
        .task(id: SharingQuestion(groups: model.listedIDs, isConnected: SyncRuntime.shared.status.isConnected)) {
            await model.loadSharing(using: sharing)
        }
        .alert("Couldn't Finish", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let sync = SyncRuntime.shared
        switch model.emptyState(fetchingFirstTime: sync.isFetchingForTheFirstTime, status: sync.status) {
        case .waitingForICloud:
            EmptyStateView(
                title: "Waiting for iCloud",
                systemImage: "icloud",
                description: "iCloud is still bringing your groups to this iPhone.",
                showsProgress: true
            )
        case .noGroups(let iCloudNote):
            EmptyStateView(
                title: "No Groups Yet",
                systemImage: "person.3",
                description: "Create a group for a trip, a home or a night out.",
                actionTitle: "Create Group",
                action: { router.present(.newGroup) },
                secondaryTitle: "Import",
                secondaryAction: { router.present(.importGroup) },
                note: iCloudNote
            )
        case .noResults:
            EmptyStateView.search(query: model.query)
        case nil:
            EmptyView()
        }
    }

    private func row(_ summary: GroupSummary) -> some View {
        let id = summary.group.id
        let asksToDelete = $pendingDelete.isAsking(about: id)

        return NavigationLink(value: Route.group(summary.group.id.rawValue)) {
            GroupRowView(summary: summary)
        }
        .raisedRow()
        .zoomSource(for: .group(summary.group.id.rawValue))
        // the row moves between sections the way hiding a friend moves theirs
        .swipeActions(edge: .trailing) {
            if summary.group.isArchived {
                Button("Restore", systemImage: "tray.and.arrow.up") {
                    Motion.perform { model.restore(summary.group.id) }
                }
                .tint(Ink.whiteLabelFill)
            } else {
                Button("Archive", systemImage: "archivebox") { archive(summary.group) }
                    .tint(Ink.whiteLabelFill)
            }
        }
        .raisedContextMenuShape()
        .contextMenu {
            if summary.group.isArchived {
                Button("Restore", systemImage: "tray.and.arrow.up") {
                    Motion.perform { model.restore(summary.group.id) }
                }
            } else {
                Button("Archive", systemImage: "archivebox") { archive(summary.group) }
            }
            Button("Group Settings", systemImage: "gearshape") {
                settingsGroup = summary.group
            }
            // a group someone else shared is left from its settings, where balances are checked
            if model.canDelete(summary.group.id) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    pendingDelete = summary.group.id
                }
            }
        }
        // on the row, so the question comes from the group it is about
        .confirmationDialog("Delete Group?", isPresented: asksToDelete, titleVisibility: .visible) {
            Button("Delete Group", role: .destructive) {
                Motion.perform { model.delete(id) }
            }
        } message: {
            Text("Every expense and payment in this group is removed for everyone. This can't be undone.")
        }
        .dropsQuestionWhenGone(asksToDelete)
        .archiveConfirmation(isPresented: $pendingArchive.isAsking(about: id)) {
            Motion.perform { model.archive(id) }
        }
    }

    /// A group other people have asks first; one that is only yours goes straight away.
    private func archive(_ group: SplitGroup) {
        if model.asksBeforeArchiving(group.id) {
            pendingArchive = group.id
        } else {
            Motion.perform { model.archive(group.id) }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}

#if DEBUG
#Preview("Sample data") {
    GroupsListView()
        .environment(Router())
        .environment(\.dataServices, SampleData.previewServices())
}

#Preview("Empty") {
    GroupsListView()
        .environment(Router())
        .environment(\.dataServices, try? DataServices.inMemory())
}
#endif

/// What the list last asked about sharing, so it asks again when either part changes.
private struct SharingQuestion: Hashable {
    let groups: Set<GroupID>
    let isConnected: Bool
}
