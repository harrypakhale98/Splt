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
            if !model.entries.isEmpty {
                spendingHeader
                typePicker
            }
            ForEach(model.sections) { section in
                Section {
                    RaisedRows(padding: EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)) {
                        ForEach(section.entries, id: \.id) { entry in
                            Button { open(entry) } label: {
                                ActivityRowView(
                                    entry: entry,
                                    text: model.text(for: entry, locale: locale),
                                    groupName: model.groupName(for: entry)
                                )
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .leading) {
                                if !entry.isRead {
                                    Button("Read", systemImage: "envelope.open") { model.markRead(entry) }
                                        .tint(Ink.text)
                                }
                            }
                            .swipeActions(edge: .trailing) { rowAction(for: entry) }
                            .onAppear { model.loadMore(after: entry) }
                        }
                    }
                } header: {
                    Text(model.title(for: section, locale: locale))
                        .sectionHeaderStyle()
                        // a pinned plain header has no backing of its own, so rows would draw through the date
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Depth.pageMargin + 4)
                        .padding(.vertical, 6)
                        .background(Ink.paper)
                        .listRowInsets(EdgeInsets())
                }
            }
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

    /// Undo or restore a payment, or restore a deleted expense, from the newest row about it.
    @ViewBuilder
    private func rowAction(for entry: ActivityEntry) -> some View {
        if model.restorableExpenses.contains(entry.id) {
            Button("Restore Expense", systemImage: "arrow.uturn.forward") { Motion.perform { model.restoreExpense(on: entry) } }
                .tint(Ink.text)
        } else {
            paymentAction(for: entry)
        }
    }

    @ViewBuilder
    private func paymentAction(for entry: ActivityEntry) -> some View {
        switch model.paymentActions[entry.id] {
        case .undo:
            // the new entry slides in as the To Split rows above move when swiped
            Button("Undo Payment", systemImage: "arrow.uturn.backward") { Motion.perform { model.perform(.undo, on: entry) } }
                .tint(Ink.owe)
        case .restore:
            Button("Restore Payment", systemImage: "arrow.uturn.forward") { Motion.perform { model.perform(.restore, on: entry) } }
                .tint(Ink.text)
        case nil:
            EmptyView()
        }
    }

    /// True when To Split shows nothing either, so the empty state never sits on top of it.
    private var inboxIsEmpty: Bool {
        !InboxSection.hasContent(inbox.review, controller: inbox, manualAdds: manualAdds, offerDismissed: offerDismissed)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.entries.isEmpty, model.didLoad, inboxIsEmpty {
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
        } else if !model.entries.isEmpty, model.sections.isEmpty, model.didLoad {
            EmptyStateView(
                title: "Nothing Matches",
                systemImage: "line.3.horizontal.decrease.circle",
                description: "Try a different filter.",
                actionTitle: "Clear Filters",
                action: { Motion.perform(Motion.smooth) { model.clearFilters() } }
            )
        }
    }

    /// Your share this month, in the label-and-figure pattern of the Groups balance. Not a card:
    /// it sits on the paper, and "See spending" opens the whole picture.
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
                        Text("See spending")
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
                    Picker("Show", selection: $model.typeFilter.motion()) {
                        ForEach(ActivityTypeFilter.allCases) { Text($0.shortTitle).tag($0) }
                    }
                    .pickerStyle(.segmented)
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
            Label(
                "Filter",
                systemImage: model.groupFilter != nil
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        // the filled icon is the only sign of a filter, so VoiceOver hears the group by name
        .accessibilityValue(
            model.groupFilter.flatMap { id in model.filterGroups.first { $0.id == id }?.name }
                ?? String(localized: "All Groups")
        )
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        AccountToolbarItem()
        ToolbarItemGroup(placement: .primaryAction) {
            if model.filterGroups.count > 1 { groupFilterMenu }
            Button("Mark All Read", systemImage: "envelope.open") { model.markAllRead() }
                .disabled(model.unreadCount == 0)
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Add Expense", systemImage: "plus") { router.present(.addExpense) }
        }
    }

    private func open(_ entry: ActivityEntry) {
        model.markRead(entry)
        if let route = model.destination(for: entry) {
            router.push(route, in: .activity)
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
