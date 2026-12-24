import SpltCore
import SwiftUI

/// The To Split list at the top of Activity: payments caught from Wallet, bank texts and screenshots,
/// waiting to be split or kept. Nothing shows until there is something to decide.
struct InboxSection: View {
    let controller: InboxController

    @Environment(Router.self) private var router
    @AppStorage(PaymentInbox.manualAddsKey) private var manualAdds = 0
    @AppStorage(PaymentInbox.offerDismissedKey) private var offerDismissed = false

    private static let rowPadding = EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)

    var body: some View {
        if let review = controller.review, hasContent(review) {
            Section {
                RaisedRows(padding: Self.rowPadding) {
                    ForEach(review.wrapUps) { wrapUp in
                        wrapUpRow(wrapUp)
                    }
                    if showsOffer {
                        offerRow
                    }
                    ForEach(review.toSplit) { row in
                        paymentRow(row)
                    }
                    if !review.everythingElse.isEmpty {
                        foldToggle("Everything Else (\(review.everythingElse.count))", isShown: controller.showsEverythingElse) {
                            controller.showsEverythingElse.toggle()
                        }
                        if controller.showsEverythingElse {
                            ForEach(review.everythingElse) { row in
                                paymentRow(row)
                            }
                        }
                    }
                    if !review.markedMine.isEmpty {
                        foldToggle("Marked Mine (\(review.markedMine.count))", isShown: controller.showsMarkedMine) {
                            controller.showsMarkedMine.toggle()
                        }
                        if controller.showsMarkedMine {
                            ForEach(review.markedMine) { payment in
                                markedMineRow(payment)
                            }
                        }
                    }
                    if let notice = controller.undoNotice {
                        undoRow(notice)
                    }
                    if !review.rows.isEmpty {
                        Button("Missed One? Add It") { router.present(.addExpense) }
                            .font(.subheadline)
                            .foregroundStyle(Ink.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("inbox.addMissed")
                    }
                }
            } header: {
                Text("To Split")
                    .sectionHeaderStyle()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Depth.pageMargin + 4)
                    .padding(.vertical, 6)
                    .background(Ink.paper)
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private func hasContent(_ review: InboxReview) -> Bool {
        Self.hasContent(review, controller: controller, manualAdds: manualAdds, offerDismissed: offerDismissed)
    }

    /// Whether the section shows anything, so Activity can leave its empty state off while it does.
    static func hasContent(_ review: InboxReview?, controller: InboxController, manualAdds: Int, offerDismissed: Bool) -> Bool {
        guard let review else { return false }
        // a payment marked Mine by mistake can be put back even when nothing else waits
        return !review.rows.isEmpty || !review.wrapUps.isEmpty || !review.markedMine.isEmpty || controller.undoNotice != nil
            || showsOffer(controller: controller, manualAdds: manualAdds, offerDismissed: offerDismissed)
    }

    private var showsOffer: Bool {
        Self.showsOffer(controller: controller, manualAdds: manualAdds, offerDismissed: offerDismissed)
    }

    /// Setup is offered once you have added a few expenses by hand and Wallet hasn't sent anything yet.
    private static func showsOffer(controller: InboxController, manualAdds: Int, offerDismissed: Bool) -> Bool {
        manualAdds >= 3 && controller.inbox.state.lastWalletCaptureAt == nil && !offerDismissed
    }

    private func paymentRow(_ row: InboxReview.Row) -> some View {
        let targetName = row.target.map { SplitTargetName.of($0, services: controller.services) }
        return Button {
            if !controller.open(row) { router.present(.newGroup) }
        } label: {
            InboxRowView(row: row, targetName: targetName)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading) {
            if let targetName { splitButton(row, with: targetName).tint(Ink.owed) }
        }
        .swipeActions(edge: .trailing) { mineButton(row).tint(Ink.secondary) }
        .raisedContextMenuShape(padding: Self.rowPadding)
        .contextMenu {
            if let targetName { splitButton(row, with: targetName) }
            mineButton(row)
        }
        .accessibilityAction(named: "Mine") { Motion.perform(Motion.smooth) { controller.dismiss(row) } }
    }

    // the swipes and the long-press menu share these, so both ask "Already Added?" and both offer Undo
    private func splitButton(_ row: InboxReview.Row, with targetName: String) -> some View {
        Button("Split with \(targetName)", systemImage: "person.2") {
            Motion.perform(Motion.smooth) { controller.quickSplit(row) }
        }
    }

    private func mineButton(_ row: InboxReview.Row) -> some View {
        Button("Mine", systemImage: "person") {
            Motion.perform(Motion.smooth) { controller.dismiss(row) }
        }
    }

    private func wrapUpRow(_ wrapUp: InboxReview.WrapUp) -> some View {
        Button {
            controller.wrapping = wrapUp
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "suitcase.rolling")
                    .foregroundStyle(Ink.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Wrap Up \(wrapUp.trip.name)")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Ink.text)
                    Text("^[\(wrapUp.payments.count) payment](inflect: true) from the trip, split in one go")
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Ink.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var offerRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("You've added \(manualAdds) expenses by hand. Splt can catch Apple Pay payments as you pay, so they're waiting here.")
                .font(.subheadline)
                .foregroundStyle(Ink.text)
            // each label fills a 44 point tall target, so a tap or VoiceOver finds the button and not just its word
            HStack(spacing: 16) {
                Button { controller.showsSetup = true } label: {
                    Text("Set Up").frame(minHeight: 44).contentShape(Rectangle())
                }
                .font(.subheadline.weight(.semibold))
                Button { Motion.perform(Motion.smooth) { offerDismissed = true } } label: {
                    Text("Not Now").frame(minHeight: 44).contentShape(Rectangle())
                }
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.top, 10)
    }

    /// A payment marked Mine, with the way to undo that long after the swipe's own Undo has gone.
    private func markedMineRow(_ payment: PendingPayment) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(payment.merchant)
                    .font(.body)
                    .foregroundStyle(Ink.text)
                    .lineLimit(2)
                Text("\(payment.date.formatted(.relative(presentation: .named))) · \(MoneyFormatting.magnitudeString(payment.amount))")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            // the label fills a 44 point tall target, so a tap finds the button and not just its words
            Button { Motion.perform(Motion.smooth) { controller.putBack(payment) } } label: {
                Text("Put Back").frame(minHeight: 44).contentShape(Rectangle())
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
            .accessibilityLabel("Put Back \(payment.merchant)")
        }
        .padding(.vertical, 4)
    }

    /// The line that shows or hides the payments under it.
    private func foldToggle(_ title: LocalizedStringKey, isShown: Bool, toggle: @escaping () -> Void) -> some View {
        Button {
            Motion.perform(Motion.smooth, toggle)
        } label: {
            HStack {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                Spacer()
                Image(systemName: isShown ? "chevron.up" : "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Ink.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isShown ? String(localized: "Shown") : String(localized: "Hidden"))
    }

    /// "Split with Lisbon.", "Already added as Dinner.", "Marked Mine." or, when Mine muted the merchant, that Splt
    /// won't ask again. Undo takes the swipe back.
    private func undoRow(_ notice: UndoNotice) -> some View {
        HStack {
            Text(notice.message)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
            Spacer(minLength: 8)
            // the label fills a 44 point tall target, so a tap finds the button and not just its word
            Button { Motion.perform(Motion.smooth) { controller.undo() } } label: {
                Text("Undo").frame(minHeight: 44).contentShape(Rectangle())
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.borderless)
        }
        .frame(minHeight: 44)
    }
}

/// One payment: where, when and where it would go on the left, the amount on the right. At accessibility
/// sizes the amount goes under them, so neither is squeezed.
struct InboxRowView: View {
    let row: InboxReview.Row
    /// The group the payment would go to, named as To Split names it: a friend's own name for their direct group.
    let targetName: String?
    /// Grows with the symbol, so large text never pushes it out of its column.
    @ScaledMetric(relativeTo: .footnote) private var symbolWidth: CGFloat = 18
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .frame(width: symbolWidth)
                .accessibilityHidden(true)
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.payment.merchant)
                        .font(.body)
                        .foregroundStyle(Ink.text)
                        .lineLimit(2)
                    Text(caption)
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                }
                if !stacked { Spacer(minLength: 8) }
                Text(MoneyFormatting.magnitudeString(row.payment.amount))
                    .font(.body)
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .layoutPriority(1)
            }
            if stacked { Spacer(minLength: 0) }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.payment.merchant), \(MoneyFormatting.magnitudeString(row.payment.amount)), \(caption)")
        .accessibilityHint("Opens the expense, filled in. Swipe to split or keep it.")
    }

    private var caption: String {
        let when = row.payment.date.formatted(.relative(presentation: .named))
        guard let targetName else { return when }
        return String(localized: "\(when) · \(targetName)")
    }

    private var symbol: String {
        switch row.payment.source {
        case .wallet: "wallet.pass"
        case .text: "message"
        case .screenshot: "photo"
        }
    }
}

/// The inbox's sheets, questions and refresh, attached to the Activity list.
struct InboxPresentation: ViewModifier {
    @Bindable var controller: InboxController
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task(id: controller.inbox.state) {
                controller.update()
                openPending()
            }
            .onAppear { controller.inbox.refresh() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { controller.inbox.refresh() }
                // a swipe can't be taken back after leaving Splt, as Settle Up's can't
                if phase == .background { controller.dropUndo() }
            }
            .sheet(item: $controller.editing) { editing in
                ExpenseFormView(mode: .add(groupID: editing.groupID, prefill: editing.draft)) { expense in
                    controller.saved(expense, for: editing.payment)
                }
            }
            .sheet(item: $controller.wrapping) { wrapUp in
                TripWrapUpView(wrapUp: wrapUp, controller: controller)
            }
            .sheet(isPresented: $controller.showsSetup) {
                NavigationStack { PaymentCaptureSetupView(showsClose: true) }
            }
            // closing and opening are one step, so a link to a payment never closes the form it opens
            .closingSheetsOnLink { openPending() }
            // an alert, since a dialog here points its bubble at the middle of the list and shows no Cancel
            .alert("Already Added?", isPresented: askingShown, presenting: controller.asking) { question in
                Button("Already Added") { afterAlert { controller.link(question) } }
                Button("Split Anyway") { afterAlert { controller.splitAnyway(question) } }
                Button("Cancel", role: .cancel) {}
            } message: { question in
                Text(question.message)
            }
            .alert(controller.errorTitle ?? String(localized: "Couldn't Split"), isPresented: errorShown) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(controller.errorMessage ?? "")
            }
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } })
    }

    private var askingShown: Binding<Bool> {
        Binding(get: { controller.asking != nil }, set: { if !$0 { controller.asking = nil } })
    }

    /// Acts on the answer once the question has left the screen, since the form or an error it may lead to
    /// can't open while the alert is still closing.
    private func afterAlert(_ act: @escaping () -> Void) {
        Task {
            await PresentedScreens.waitForAlertToClose()
            Motion.perform(Motion.smooth) { act() }
        }
    }

    /// Makes way for a link, then opens the payment it asks for, if any, once what it closed has left the screen,
    /// since a form or question can't open while a sheet is still closing. Two seconds at most.
    private func openPending() {
        controller.closeSheets(for: router)
        guard router.pendingPayment != nil else { return }
        Task {
            for _ in 0..<40 where !PresentedScreens.isClear {
                try? await Task.sleep(for: .milliseconds(50))
            }
            controller.openLinkedPayment(router: router)
        }
    }
}

extension View {
    func inboxPresentation(_ controller: InboxController) -> some View {
        modifier(InboxPresentation(controller: controller))
    }
}
