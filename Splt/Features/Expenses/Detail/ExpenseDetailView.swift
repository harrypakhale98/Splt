import SpltCore
import SwiftUI
import Translation

/// Everything about one expense. Pushed with `Route.expense`.
struct ExpenseDetailView: View {
    let expenseID: ExpenseID

    @Environment(\.dataServices) private var services

    var body: some View {
        if let services {
            ExpenseDetailScreen(expenseID: expenseID, services: services)
        } else {
            EmptyStateView.dataUnavailable
                .navigationTitle("Expense")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct ExpenseDetailScreen: View {
    @State private var model: ExpenseDetailModel
    @State private var showsEditor = false
    @State private var showsDuplicate = false
    @State private var picksItems = false
    @State private var confirmsDelete = false
    @State private var translating: String?

    init(expenseID: ExpenseID, services: DataServices) {
        _model = State(initialValue: ExpenseDetailModel(expenseID: expenseID, services: services))
    }

    var body: some View {
        Group {
            if model.failed {
                EmptyStateView(
                    title: "Expense Not Found",
                    systemImage: "questionmark.circle",
                    description: "This expense may have been deleted."
                )
                .paperBackground()
            } else if let expense = model.expense {
                content(expense)
            } else {
                // it loads from this iPhone at once, so there is nothing to wait for
                Ink.paper.ignoresSafeArea()
            }
        }
        .namedInBar(model.expense?.title ?? String(localized: "Expense"))
        .toolbar { toolbar }
        // an alert, since the menu that asks has closed and leaves a dialog nothing to point at
        .alert("Delete Expense?", isPresented: $confirmsDelete) {
            Button("Delete Expense", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It leaves everyone's balances. You can restore it from Activity.")
        }
        .alert("Couldn't Finish", isPresented: Binding(
            get: { model.actionError != nil }, set: { if !$0 { model.dismissError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.actionError ?? "")
        }
        .sheet(isPresented: $showsEditor, onDismiss: model.reload) {
            ExpenseFormView(mode: .edit(model.expenseID))
        }
        .sheet(isPresented: $showsDuplicate) {
            if let groupID = model.expense?.groupID {
                ExpenseFormView(mode: .add(groupID: groupID, prefill: model.duplicateDraft))
            }
        }
        .closingSheetsOnLink {
            showsEditor = false
            showsDuplicate = false
            picksItems = false
        }
        .translationPresentation(isPresented: Binding(
            get: { translating != nil }, set: { if !$0 { translating = nil } }
        ), text: translating ?? "")
    }

    /// Deletes once the question has left the screen, since the alert for a failure can't open while it is closing.
    private func delete() {
        Task {
            await PresentedScreens.waitForAlertToClose()
            // a delete that failed shows its alert, with no haptic or announcement saying it worked
            guard !model.isDeleted, model.delete() else { return }
            DeletionFeedback.give(String(localized: "Expense deleted"))
        }
    }

    private func content(_ expense: Expense) -> some View {
        List {
            ExpenseHeaderSection(model: model, expense: expense)
            if let text = model.conflictText {
                Section {
                    RaisedRows {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(text)
                                .font(.subheadline)
                                .foregroundStyle(Ink.secondary)
                            // the label fills a 44 point target, so a tap finds the button and not just its word
                            Button {
                                model.dismissConflictNote()
                            } label: {
                                Text("OK")
                                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            ShareBreakdownSection(model: model, expense: expense)
            if model.showsItemPicks, let split = model.itemizedSplit {
                ItemPicksSection(model: model, split: split, isPicking: $picksItems)
            }
            PaidBySection(model: model)
            ReceiptSection(model: model)
            if !expense.note.isEmpty {
                Section {
                    RaisedRows { Text(expense.note.drawable) }
                } header: {
                    SectionHeader("Note").paperHeader()
                }
            }
            if model.isPartOfRecurring, let groupID = expense.groupID {
                Section {
                    RaisedRows {
                        NavigationLink(value: Route.recurringExpenses(groupID.rawValue)) {
                            Label("Part of a recurring expense", systemImage: "arrow.triangle.2.circlepath")
                                .labelStyle(.cardRow)
                        }
                    }
                } header: {
                    SectionHeader("Repeats").paperHeader()
                }
            }
            CommentsSection(model: model) { translating = $0 }
            ExpenseHistorySection(model: model)
        }
        .listStyle(.plain)
        .listRowSeparatorTint(Ink.hairline)
        .paperBackground()
        // an inset and not a bar, whose blur would wash out the rows between the banner and the tab bar
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.isDeleted {
                // no button when the expense can't come back, because you left its group or the group was deleted
                UndoBanner(
                    message: String(localized: "Expense deleted"),
                    actionTitle: model.wasDeletedHere ? "Undo" : "Restore",
                    undo: model.canRestore ? { model.undoDelete() } : nil
                )
                // as far in as the tab bar under it, where Settle Up's Undo sits
                .padding(.horizontal, Depth.paperMargin)
                .padding(.bottom, 8)
                .motionTransition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .motion(Motion.settle, value: model.isDeleted)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let expense = model.editableExpense {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { showsEditor = true }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    // the copy goes in the same group, so without one there is nowhere to put it
                    if expense.groupID != nil {
                        Button("Duplicate", systemImage: "plus.square.on.square") { showsDuplicate = true }
                    }
                    ShareLink(item: model.shareText, subject: Text(expense.title)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
    }
}

#if DEBUG
#Preview("Shared equally") {
    let scene = ExpensePreviewSupport.scene()
    NavigationStack { ExpenseDetailView(expenseID: scene.expense("airbnb")) }
        .environment(\.dataServices, scene.services)
}

#Preview("Itemized") {
    let scene = ExpensePreviewSupport.scene()
    NavigationStack { ExpenseDetailView(expenseID: scene.expense("seafood")) }
        .environment(\.dataServices, scene.services)
}

#Preview("Deleted") {
    let scene = ExpensePreviewSupport.scene()
    NavigationStack { ExpenseDetailView(expenseID: scene.expense("mistake")) }
        .environment(\.dataServices, scene.services)
}

#Preview("Refund") {
    let scene = ExpensePreviewSupport.scene()
    NavigationStack { ExpenseDetailView(expenseID: scene.expense("refund")) }
        .environment(\.dataServices, scene.services)
}

#Preview("Large text") {
    let scene = ExpensePreviewSupport.scene()
    NavigationStack { ExpenseDetailView(expenseID: scene.expense("beachbar")) }
        .environment(\.dataServices, scene.services)
        .dynamicTypeSize(.accessibility3)
}

#Preview("Not found") {
    NavigationStack { ExpenseDetailView(expenseID: ExpenseID()) }
}
#endif
