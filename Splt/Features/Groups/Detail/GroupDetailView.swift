import SpltCore
import SwiftUI

/// One group: your balance, its expenses, who owes whom and the totals. Pushed with `Route.group`.
struct GroupDetailView: View {
    let groupID: GroupID

    @Environment(\.dataServices) private var services

    var body: some View {
        if let services {
            GroupDetailContent(groupID: groupID, services: services)
        } else {
            EmptyStateView.dataUnavailable
                .navigationTitle("Group")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct GroupDetailContent: View {
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var model: GroupDetailViewModel
    @State private var showsAddExpense = false
    /// Group Settings, and where it opens: at its member list when the joined line asked for it.
    @State private var settings: SettingsOpening?
    @State private var showsCustomRange = false
    @State private var settleRoute: SettleRoute?
    @State private var summary: String?
    @State private var showsRecap = false
    @State private var showsBalanceLink = false

    init(groupID: GroupID, services: DataServices) {
        _model = State(initialValue: GroupDetailViewModel(groupID: groupID, services: services))
    }

    var body: some View {
        @Bindable var model = model

        Group {
            if let group = model.group {
                ScrollViewReader { proxy in
                List {
                    segmentPicker
                    if model.segment == .expenses {
                        GroupHeroSection(
                            group: group,
                            members: model.members,
                            totals: model.myTotals,
                            canSettle: !model.yourTransfers.isEmpty,
                            isGroupSettled: model.transfers.isEmpty,
                            paid: model.primaryTotals?.byPerson ?? [],
                            joined: model.joinedSummary,
                            onShowMembers: { settings = .members },
                            onSettleUp: { settleRoute = model.settleRouteForYou() }
                        )
                    }
                    content
                }
                .namedInBar(model.title)
                .paperBackground()
                // every switch, from the picker, a bar on Spending or a search, is the same cross-fade
                // under a picker that stays put
                .motion(Motion.smooth, value: model.segment)
                // always attached, so the screen keeps its shape on every tab; searching from Balances
                // or Spending opens Expenses
                .searchable(text: $model.filter.query, prompt: "Search expenses")
                .toolbar { toolbar }
                // a bar on Totals opened its expenses: bring the filtered list into view from its top
                .onChange(of: model.drillRevision) {
                    Motion.perform(Motion.smooth) { proxy.scrollTo(Self.listTop, anchor: .top) }
                }
                }
            } else if model.didLoad {
                EmptyStateView(
                    title: "Group Not Found",
                    systemImage: "person.3",
                    description: "This group may have been deleted."
                )
                .paperBackground()
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onChange(of: model.filter.query) {
            if !model.filter.query.isEmpty { model.segment = .expenses }
        }
        .task(id: model.insightInput) {
            guard let input = model.insightInput else {
                summary = nil
                return
            }
            summary = await InsightSummarizer().summarize(input)
        }
        .fullScreenCover(isPresented: $showsRecap) {
            if let group = model.group, let stats = model.recapStats {
                TripRecapStoryView(group: group, stats: stats, members: group.memberIDs, summary: summary)
            } else {
                RecapUnavailable()
            }
        }
        .sheet(isPresented: $showsAddExpense) {
            ExpenseFormView(mode: .add(groupID: model.groupID, prefill: nil))
        }
        .sheet(item: $settings) { opening in
            GroupSettingsView(groupID: model.groupID, opensAtMembers: opening == .members, onGroupRemoved: { dismiss() })
        }
        .sheet(isPresented: $showsCustomRange) {
            DateRangeSheet(start: model.filter.customStart, end: model.filter.customEnd) { start, end in
                Motion.perform(Motion.smooth) {
                    model.filter.customStart = start
                    model.filter.customEnd = end
                    model.filter.period = .custom
                }
            }
        }
        .sheet(item: $settleRoute) { route in
            SettleUpSheet(route: route)
        }
        .sheet(isPresented: $showsBalanceLink) {
            if let group = model.group {
                ShareBalanceLinkView(
                    group: group, me: model.me?.id, people: model.peopleByID,
                    expenses: model.expenses, balances: model.balances
                )
            }
        }
        .closingSheetsOnLink {
            showsRecap = false
            showsAddExpense = false
            settings = nil
            showsCustomRange = false
            settleRoute = nil
            showsBalanceLink = false
        }
        .alert("Couldn't Finish", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    // MARK: Content

    /// The first thing on every tab, so it sits in the same place whichever is open and never
    /// moves under your finger. What is below it cross-fades.
    @ViewBuilder
    private var segmentPicker: some View {
        @Bindable var model = model

        Section {
            Group {
                if typeSize.isAccessibilitySize {
                    ViewMenu("Show", options: GroupDetailViewModel.Segment.allCases, selection: $model.segment) { Text($0.title) }
                } else {
                    Picker("Show", selection: $model.segment) {
                        ForEach(GroupDetailViewModel.Segment.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            // on both kinds, or the menu would sit in a box of the system's own grey
            .paperRow(top: 4)
            .id(Self.listTop)
            // only while offline, so changes made here are known to be safe until they sync
            if let offline = OfflineNote.current {
                offline.paperRow(top: 0)
            }
        }
        .raisedSection()
    }

    private static let listTop = "group-list-top"

    @ViewBuilder
    private var content: some View {
        switch model.segment {
        case .expenses:
            expensesContent
        case .balances:
            GroupBalancesSection(model: model, onSettle: { settleRoute = model.settleRoute(for: $0) })
        case .totals:
            GroupSpendingSection(model: model, onRecap: { showsRecap = true })
        }
    }

    @ViewBuilder
    private var expensesContent: some View {
        let sections = model.sections
        let query = model.filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        // with nothing left to show, the line below says so and offers the same button
        let isFilteredOut = sections.isEmpty && query.isEmpty && !model.expenses.isEmpty
        if model.filter.isFiltering, !isFilteredOut {
            Section {
                // says what the list is narrowed to, so a tap on a chart never leaves you guessing
                HStack(spacing: 12) {
                    Text(model.filterDescription(locale: locale) ?? "")
                        .font(.subheadline)
                        .foregroundStyle(Ink.text)
                    Spacer(minLength: 8)
                    Button("Clear") {
                        Motion.perform(Motion.smooth) { model.filter.clearFilters() }
                    }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Clear Filters")
                }
                // the Clear button is already 44pt tall, so the row adds no padding of its own
                .raisedRow(padding: EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            }
            .raisedSection()
        }
        if model.unreadableCount > 0 {
            Section {
                NewerVersionNote(count: model.unreadableCount)
            }
            .raisedSection()
        }
        if model.expenses.isEmpty, model.isJustYou {
            Section {
                GroupPaperNote("Add the people you split with.")
            }
            .raisedSection()
            Section {
                addPeopleButton
                    .labelStyle(.cardRow)
                    .raisedRow()
            }
            .raisedSection()
        } else if model.expenses.isEmpty {
            Section {
                GroupPaperNote("Add the first expense to start splitting.")
            }
            .raisedSection()
        } else if isFilteredOut {
            Section {
                NothingMatchesNote { model.filter.clearFilters() }
            }
            .raisedSection()
        } else if sections.isEmpty {
            Section {
                EmptyStateView.search(query: query)
                    .paperRow()
            }
            .raisedSection()
        } else {
            ForEach(sections) { section in
                Section {
                    RaisedRows {
                        ForEach(section.expenses) { expense in
                            NavigationLink(value: Route.expense(expense.id.rawValue)) {
                                ExpenseRowView(
                                    expense: expense, summary: model.rowSummary(for: expense),
                                    memberIDs: model.group?.memberIDs ?? [], showsDate: model.rowsShowDates
                                )
                            }
                        }
                    }
                } header: {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                        : AnyLayout(HStackLayout())
                    layout {
                        Text(model.sectionTitle(section, locale: locale))
                        if !typeSize.isAccessibilitySize { Spacer() }
                        if let total = section.total {
                            Text(section.totalText(locale: locale) ?? "")
                                .accessibilityLabel(SignedAmount.spoken(total, locale: locale))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .sectionHeaderStyle()
                    .paperHeader()
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
                .raisedSection()
            }
        }
    }

    /// Opens Group Settings at the member list, where people are added.
    private var addPeopleButton: some View {
        Button("Add People", systemImage: "person.badge.plus") { settings = .members }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.segment == .expenses { filterMenu }
            Button("Add Expense", systemImage: "plus") {
                showsAddExpense = true
            }
        }
        ToolbarItemGroup(placement: .secondaryAction) {
            // a friend's one-to-one group stays the two of you
            if model.group?.kind != .friend {
                addPeopleButton
            }
            // in here rather than in the bar, where a fourth button leaves no room for the group's name
            if let group = model.group, group.memberIDs.contains(where: { $0 != model.me?.id }) {
                Button("Share as a Link", systemImage: "square.and.arrow.up") { showsBalanceLink = true }
            }
            Button("Activity", systemImage: "clock") {
                router.push(.groupActivity(model.groupID.rawValue))
            }
            Button("Recurring Expenses", systemImage: "arrow.triangle.2.circlepath") {
                router.push(.recurringExpenses(model.groupID.rawValue))
            }
            Button("Group Settings", systemImage: "gearshape") {
                settings = .top
            }
        }
    }

    private var filterMenu: some View {
        @Bindable var model = model

        return Menu {
            Picker("Paid by", selection: $model.filter.payer.motion()) {
                Text("Anyone").tag(PersonID?.none)
                ForEach(model.payers) { person in
                    Text(model.name(of: person.id)).tag(Optional(person.id))
                }
            }
            Picker("Category", selection: $model.filter.category.motion()) {
                Text("All Categories").tag(ExpenseCategory?.none)
                ForEach(model.categories, id: \.self) { category in
                    Label(category.title, systemImage: category.symbolName).tag(Optional(category))
                }
            }
            Picker("Date", selection: presetPeriod.motion()) {
                ForEach(ExpenseFilter.Period.allCases.filter { $0 != .custom }) { Text($0.title).tag(Optional($0)) }
            }
            // a button rather than a picker choice, so the range can be opened again and Cancel changes nothing
            Button {
                showsCustomRange = true
            } label: {
                if model.filter.period == .custom {
                    Label("Custom Range", systemImage: "checkmark")
                } else {
                    Text("Custom Range")
                }
            }
            if model.filter.isFiltering {
                Button("Clear Filters", systemImage: "xmark.circle") {
                    Motion.perform(Motion.smooth) { model.filter.clearFilters() }
                }
            }
        } label: {
            // the filled icon is the only sign of a filter, so VoiceOver hears what it narrows the list to, as
            // in Activity
            Label {
                if let filter = model.filterDescription(locale: locale) {
                    Text("Filter: \(filter)", comment: "VoiceOver, a filter button while a filter is on. The placeholder is what it shows, such as a group's name or \"Paid by you\".")
                } else {
                    Text("Filter")
                }
            } icon: {
                Image(systemName: model.filter.isFiltering
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle")
            }
        }
    }

    /// The preset periods. Nil while a custom range is applied, so no preset shows as chosen.
    private var presetPeriod: Binding<ExpenseFilter.Period?> {
        Binding(
            get: { model.filter.period == .custom ? nil : model.filter.period },
            set: { if let period = $0 { model.filter.period = period } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}

/// Where Group Settings opens: at the top from the menu, or at the member list from Add People or the joined line.
private enum SettingsOpening: Identifiable {
    case top, members

    var id: Self { self }
}

/// Two dates for the custom filter period. Nothing changes until Apply.
private struct DateRangeSheet: View {
    let onApply: (Date, Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draftStart: Date
    @State private var draftEnd: Date

    init(start: Date, end: Date, onApply: @escaping (Date, Date) -> Void) {
        self.onApply = onApply
        _draftStart = State(initialValue: start)
        _draftEnd = State(initialValue: end)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RaisedRows {
                        DatePicker("From", selection: $draftStart, displayedComponents: .date)
                        DatePicker("To", selection: $draftEnd, in: draftStart..., displayedComponents: .date)
                    }
                }
                .raisedSection()
            }
            .paperBackground()
            .navigationTitle("Custom Range")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        onApply(draftStart, max(draftEnd, draftStart))
                        dismiss()
                    }
                }
            }
        }
        .halfHeightSheet()
    }
}

/// One plain sentence on paper, for a list with nothing in it yet.
struct GroupPaperNote: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Ink.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paperRow()
    }
}

/// What a list says when its filters hide everything: one line, and the way out. In a group and in Activity.
struct NothingMatchesNote: View {
    let clear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nothing matches these filters.")
                .foregroundStyle(Ink.secondary)
            Button {
                Motion.perform(Motion.smooth, clear)
            } label: {
                Text("Clear Filters")
                    .fontWeight(.semibold)
                    .foregroundStyle(Ink.text)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperRow()
    }
}

/// Says how many expenses came from a newer version of Splt and are left out of the balances. Shows nothing at zero.
struct NewerVersionNote: View {
    let count: Int

    var body: some View {
        if count == 1 {
            GroupPaperNote("One expense here came from a newer version of Splt and isn't counted yet. Update Splt to see it.")
        } else if count > 1 {
            GroupPaperNote("\(count) expenses here came from a newer version of Splt and aren't counted yet. Update Splt to see them.")
        }
    }
}

/// Shown if the recap opens without anything to tell, so the cover can always be closed.
private struct RecapUnavailable: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EmptyStateView(
                title: "No Recap Yet",
                systemImage: "play.rectangle",
                description: "The recap appears once the group has expenses."
            )
            .paperBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                }
            }
        }
    }
}

#if DEBUG
#Preview("Trip") {
    let services = SampleData.previewServices()
    let trip = (try? services.groups.groups(includeArchived: false).first { $0.kind == .trip }) ?? nil
    NavigationStack {
        if let trip {
            GroupDetailView(groupID: trip.id)
        }
    }
    .environment(Router())
    .environment(\.dataServices, services)
}

#Preview("Flat") {
    let services = SampleData.previewServices()
    let flat = (try? services.groups.groups(includeArchived: false).first { $0.name == "Flat 4B" }) ?? nil
    NavigationStack {
        if let flat {
            GroupDetailView(groupID: flat.id)
        }
    }
    .environment(Router())
    .environment(\.dataServices, services)
}
#endif
