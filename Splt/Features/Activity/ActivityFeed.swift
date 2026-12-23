import SpltCore
import SwiftUI

/// The feed's rows under their day headings, inside a List. The Activity tab and a group's own Activity
/// screen both use it, so a row opens, swipes and shows the same menu in both.
struct ActivityFeed: View {
    let model: ActivityModel
    /// Off on a group's own screen, where every row would repeat its name.
    var showsGroupNames = true
    let onOpen: (Route) -> Void

    @Environment(\.locale) private var locale

    /// A row pads itself above and below, so its whole height can be tapped.
    private static let rowPadding = EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)

    var body: some View {
        ForEach(model.sections) { section in
            Section {
                RaisedRows(padding: Self.rowPadding) {
                    ForEach(section.entries, id: \.id) { entry in
                        row(entry)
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

    private func row(_ entry: ActivityEntry) -> some View {
        Button { open(entry) } label: {
            ActivityRowView(
                entry: entry,
                text: model.text(for: entry, locale: locale),
                groupName: showsGroupNames ? model.groupName(for: entry) : nil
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
        .raisedContextMenuShape(padding: Self.rowPadding)
        .contextMenu { rowAction(for: entry) }
        .onAppear { model.loadMore(after: entry) }
    }

    private func open(_ entry: ActivityEntry) {
        model.markRead(entry)
        if let route = model.destination(for: entry) { onOpen(route) }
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
}
