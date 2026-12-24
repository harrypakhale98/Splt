import SpltCore
import SwiftUI

/// The Activity tab: what happened in your groups, newest first.
struct ActivityView: View {
    @Environment(Router.self) private var router
    @Environment(\.dataServices) private var services

    var body: some View {
        @Bindable var router = router

        NavigationStack(path: $router.activityPath) {
            Group {
                if let services {
                    ActivityContent(services: services)
                } else {
                    EmptyStateView.dataUnavailable
                }
            }
            .navigationTitle("Activity")
            .routeDestinations()
        }
    }
}

private struct ActivityContent: View {
    @Environment(Router.self) private var router
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var model: ActivityModel
    @State private var spending: SpendingModel
    @State private var inbox: InboxController
    // the To Split section reads these too; here they keep the empty state off while it shows the Wallet offer
    @AppStorage(PaymentInbox.manualAddsKey) private var manualAdds = 0
    @AppStorage(PaymentInbox.offerDismissedKey) private var offerDismissed = false

    init(services: DataServices) {
        _model = State(initialValue: ActivityModel(services: services))
        _spending = State(initialValue: SpendingModel(services: services, range: .thisMonth))
        _inbox = State(initialValue: InboxController(services: services))
    }

    var body: some View {
        List {
            InboxSection(controller: inbox)
            // a filter on a quiet group leaves no entries, and the header and picker stay so it can be changed
            if !model.entries.isEmpty || model.isFiltering {
                spendingHeader
                typePicker
            }
            // a row, since over the list it would cover To Split, and the picker at the largest text sizes
            if nothingMatches {
                Section {
                    nothingMatchesState
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            ActivityFeed(model: model) { router.push($0, in: .activity) }
        }
        .listStyle(.plain)
        .paperBackground()
        .overlay { emptyState }
        .inboxPresentation(inbox)
        .toolbar { toolbar }
        .alert("Couldn't Finish", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// True when To Split shows nothing either, so the empty state never sits on top of it.
    private var inboxIsEmpty: Bool {
        !InboxSection.hasContent(inbox.review, controller: inbox, manualAdds: manualAdds, offerDismissed: offerDismissed)
    }

    /// True when a filter is on and hides everything.
    private var nothingMatches: Bool {
        model.didLoad && model.isFiltering && model.sections.isEmpty
    }

    private var nothingMatchesState: some View {
        EmptyStateView(
            title: "Nothing Matches",
            systemImage: "line.3.horizontal.decrease.circle",
            description: "Try a different filter.",
            actionTitle: "Clear Filters",
            action: { Motion.perform(Motion.smooth) { model.clearFilters() } }
        )
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.entries.isEmpty, !model.isFiltering, model.didLoad, inboxIsEmpty {
            // without a group, Add Expense could only ask for one, so this asks for it directly
            if model.hasGroupToAddTo {
                EmptyStateView(
                    title: "No Activity Yet",
                    systemImage: "list.bullet.rectangle",
                    description: "Expenses and payments from your groups will show up here.",
                    actionTitle: "Add Expense",
                    action: { router.present(.addExpense) }
                )
            } else {
                EmptyStateView(
                    title: "No Activity Yet",
                    systemImage: "list.bullet.rectangle",
                    description: "Expenses and payments from your groups will show up here.",
                    actionTitle: "Create Group",
                    action: { router.present(.newGroup) }
                )
            }
        }
    }

    /// Your share this month, in the label-and-figure pattern of the Groups balance. Not a card:
    /// it sits on the paper, and "See Spending" opens the whole picture.
    private var spendingHeader: some View {
        Section {
            // no gap, and a smaller bottom inset, so the 44pt link keeps the header's old height
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your share in \(Date().formatted(.dateTime.month(.wide).locale(locale)))")
                        .font(.subheadline)
                        .foregroundStyle(Ink.secondary)
                    HeroAmount(spending.share, showsSign: spending.share.minorUnits < 0)
                    let left = spending.notConvertedAmounts
                    if !left.isEmpty {
                        Text("Also \(ListFormatter.localizedString(byJoining: left.map { MoneyFormatting.string($0, locale: locale, showsSign: $0.minorUnits < 0) }))")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Ink.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                Button {
                    router.push(.spending, in: .activity)
                } label: {
                    HStack(spacing: 3) {
                        Text("See Spending")
                            .foregroundStyle(Ink.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Ink.tertiary)
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
        }
    }

    /// Switches the kind of event shown, like the group screen's picker: segmented, and scrolling with the feed.
    @ViewBuilder
    private var typePicker: some View {
        @Bindable var model = model

        Section {
            Group {
                if typeSize.isAccessibilitySize {
                    Picker("Show", selection: $model.typeFilter.motion()) {
                        ForEach(ActivityTypeFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .accessibilityLabel("Show")
                } else {
                    // five equal segments would cut "Comments" short on most iPhones
                    ContentWidthSegments(
                        String(localized: "Show"),
                        options: ActivityTypeFilter.allCases,
                        selection: $model.typeFilter.motion()
                    ) { $0.shortTitle }
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: Depth.pageMargin, bottom: 8, trailing: Depth.pageMargin))
        }
    }

    /// Narrows the feed to one group, from the toolbar, the way the group screen filters its expenses.
    private var groupFilterMenu: some View {
        @Bindable var model = model

        return Menu {
            Picker("Group", selection: $model.groupFilter.motion()) {
                Text("All Groups").tag(GroupID?.none)
                ForEach(model.filterGroups) { group in
                    Label(group.name, systemImage: group.symbol).tag(Optional(group.id))
                }
            }
        } label: {
            // the filled icon is the only sign of a filter, so VoiceOver hears the group by name. It is in the
            // label because a toolbar button doesn't pass on an accessibility value
            Label {
                if let name = filteredGroupName {
                    Text("Filter: \(name)", comment: "VoiceOver, the Activity filter button while a filter is on. The placeholder is the group's name.")
                } else {
                    Text("Filter")
                }
            } icon: {
                Image(systemName: model.groupFilter != nil
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle")
            }
        }
    }

    private var filteredGroupName: String? {
        model.groupFilter.flatMap { id in model.filterGroups.first { $0.id == id }?.name }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        AccountToolbarItem()
        ToolbarItemGroup(placement: .primaryAction) {
            // a filter that is on always has the menu that takes it off
            if model.filterGroups.count > 1 || model.groupFilter != nil { groupFilterMenu }
            Button("Mark All Read", systemImage: "envelope.open") { model.markAllRead() }
                .disabled(model.unreadCount == 0)
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Add Expense", systemImage: "plus") { router.present(.addExpense) }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}

#if DEBUG
#Preview("Feed") {
    ActivityView()
        .environment(Router())
        .environment(\.dataServices, SampleData.previewServices())
}

#Preview("Empty") {
    ActivityView()
        .environment(Router())
        .environment(\.dataServices, try? DataServices.inMemory())
}

#Preview("Large text") {
    ActivityView()
        .environment(Router())
        .environment(\.dataServices, SampleData.previewServices())
        .dynamicTypeSize(.accessibility3)
}
#endif
