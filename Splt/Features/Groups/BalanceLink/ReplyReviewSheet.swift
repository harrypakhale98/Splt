import SpltCore
import SwiftUI

/// Shows an expense, a payment or item picks sent back from a balance link or an invite's page, laid out
/// like the expense screen, so you can check it before it goes into the group. Nothing is added until you
/// tap the button at the bottom. A reply says who sent it, but anyone who has the link can write one in
/// anyone's name, so the words never state the sender as a fact.
struct ReplyReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @Environment(\.locale) private var locale
    @Environment(\.groupSharing) private var sharing
    @State private var model: ReplyReviewModel

    init(fragment: String, services: DataServices) {
        _model = State(initialValue: ReplyReviewModel(fragment: fragment, services: services))
    }

    var body: some View {
        NavigationStack {
            content
                .paperBackground()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", role: .close) { dismiss() }
                    }
                }
                .alert("Couldn't Add", isPresented: errorBinding) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(model.errorMessage ?? "")
                }
        }
        // picks for someone who had not joined when this phone last looked: look again before they are added
        .task { await model.readShareAgain(using: sharing) }
        // the split is what needs checking, so the sheet opens tall enough to show it
        .presentationDetents([.large])
        .accessibilityIdentifier("reply.sheet")
    }

    private var title: LocalizedStringKey {
        switch model.state {
        case .ready(let proposal):
            switch proposal.item {
            case .payment: "Check Payment"
            case .picks: "Check Picks"
            case .expense: "Check Expense"
            }
        default:
            "From a Link"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .ready(let proposal):
            ready(proposal)
        case .alreadyAdded(let groupName, let group):
            EmptyStateView(
                title: "Already Added",
                systemImage: "checkmark.circle",
                description: "This is already in \(groupName).",
                actionTitle: "Open \(groupName)",
                action: { router.open(.group(group.rawValue)) }
            )
        case .problem(let problem):
            problemView(problem)
        }
    }

    // MARK: Ready

    private func ready(_ proposal: ReplyReviewModel.Proposal) -> some View {
        List {
            header(proposal)
            if case .expense(let expense, _, let shares) = proposal.item {
                splitSection(expense, shares: shares, in: proposal)
            }
            if case .picks(_, let picker, let items, let creator) = proposal.item {
                picksSection(picker: picker, items: items, creator: creator)
            }
            Text(sentLine(proposal))
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .listRowSeparatorTint(Ink.hairline)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            Button(addLabel(proposal)) {
                if let group = model.add() {
                    router.open(.group(group.rawValue))
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.horizontal, Depth.pageMargin + 4)
            .padding(.bottom, 8)
            .accessibilityIdentifier("reply.add")
        }
    }

    /// The expense screen's header: what it was, the one big number, who paid and when.
    private func header(_ proposal: ReplyReviewModel.Proposal) -> some View {
        Section {
            VStack(spacing: 8) {
                Text(headline(proposal))
                    .font(Typeface.heading)
                    .multilineTextAlignment(.center)
                if case .picks = proposal.item {} else {
                    HeroAmount(amount(proposal), showsSign: false)
                }
                Text(quietLine(proposal))
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
                if case .expense(_, _, let shares) = proposal.item {
                    ShareStrip(
                        people: shares.map(\.person.id),
                        members: proposal.group.memberIDs,
                        weights: shares.map { Double(max($0.amount.minorUnits, 0)) },
                        isGrooved: true
                    )
                    .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// Each person's share, as the expense screen lists them.
    private func splitSection(
        _ expense: Expense, shares: [ReplyReviewModel.ShareLine], in proposal: ReplyReviewModel.Proposal
    ) -> some View {
        Section {
            RaisedRows {
                ForEach(shares) { line in
                    HStack {
                        AvatarView(person: line.person, members: proposal.group.memberIDs, size: 28)
                            .accessibilityHidden(true)
                        Text(proposal.name(of: line.person))
                        Spacer(minLength: 8)
                        MoneyLabel(money: line.amount).font(Typeface.figure)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            SectionHeader("Split").plainListHeader()
        } footer: {
            Text(SplitMethod(expense.split).title)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                // a plain list gives a footer its own backing and line, which show on paper. Set here and
                // not on the section, where it would take the card from the rows
                .listRowBackground(Ink.paper)
                .listRowSeparator(.hidden)
        }
    }

    /// The items they picked, as the expense screen's Items section lists them.
    private func picksSection(picker: Person, items: [SplitItem], creator: String?) -> some View {
        Section {
            RaisedRows {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.name.isEmpty ? String(localized: "Item") : item.name)
                        Spacer(minLength: 8)
                        SignedAmount(money: item.amount).font(Typeface.figure)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            SectionHeader("Items").plainListHeader()
        } footer: {
            Group {
                if let creator {
                    Text("Tax, tip and discount follow their items. \(creator) updates the split from everyone's picks.")
                } else {
                    Text("Tax, tip and discount follow their items. Saving updates the split.")
                }
            }
            .font(.footnote)
            .foregroundStyle(Ink.secondary)
            .listRowBackground(Ink.paper)
            .listRowSeparator(.hidden)
        }
    }

    // MARK: Words

    private func amount(_ proposal: ReplyReviewModel.Proposal) -> Money {
        switch proposal.item {
        case .expense(let expense, _, _): expense.total
        case .payment(let payment, _, _): payment.amount
        case .picks(let expense, _, _, _): expense.total
        }
    }

    private func headline(_ proposal: ReplyReviewModel.Proposal) -> String {
        switch proposal.item {
        case .expense(let expense, _, _): expense.title
        case .payment: String(localized: "Payment")
        case .picks(let expense, _, _, _): expense.title
        }
    }

    /// "Maya Chen paid · 11 Nov 2026", or who paid whom for a payment.
    private func quietLine(_ proposal: ReplyReviewModel.Proposal) -> String {
        switch proposal.item {
        case .expense(let expense, let payer, _):
            let who = ExpenseSummary.payerText(expense.payers, currentPerson: proposal.me, names: [payer.id: payer.name])
            return [who, ListDates.day(expense.date, locale: locale)].joined(separator: " \u{00B7} ")
        case .payment(let payment, let from, let to):
            let who: String = if from.id == proposal.me {
                String(localized: "You paid \(to.name)")
            } else if to.id == proposal.me {
                String(localized: "\(from.name) paid you")
            } else {
                String(localized: "\(from.name) paid \(to.name)")
            }
            return [who, ListDates.day(payment.date, locale: locale)].joined(separator: " \u{00B7} ")
        case .picks(_, let picker, let items, _):
            let name = proposal.name(of: picker)
            return items.count == 1
                ? String(localized: "\(name) picked 1 item")
                : String(localized: "\(name) picked \(items.count) items")
        }
    }

    private func sentLine(_ proposal: ReplyReviewModel.Proposal) -> String {
        let name = proposal.author.name
        let when = proposal.sentAt.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "This link says \(name) sent it on \(when). Splt can't check that. Nothing is added until you tap below, and you can edit or delete it afterwards.")
    }

    private func addLabel(_ proposal: ReplyReviewModel.Proposal) -> String {
        switch proposal.item {
        case .expense: String(localized: "Add to \(proposal.groupName)")
        case .payment: String(localized: "Record Payment")
        case .picks(_, let picker, _, _): String(localized: "Save \(picker.name)'s Picks")
        }
    }

    // MARK: Problems

    @ViewBuilder
    private func problemView(_ problem: ReplyReviewModel.Problem) -> some View {
        switch problem {
        case .unreadable:
            EmptyStateView(
                title: "This Link Doesn't Open", systemImage: "link",
                description: "It may have been cut short when it was copied. Ask for it to be sent again."
            )
        case .newerVersion:
            EmptyStateView(
                title: "Update Splt", systemImage: "arrow.down.circle",
                description: "This was sent from a newer balance page than this version of Splt reads. Update Splt and open the link again."
            )
        case .otherPhone(let groupName, let sender?):
            EmptyStateView(
                title: "Open This on the Other iPhone", systemImage: "iphone",
                description: "This says \(sender) sent it for \(groupName), which Splt can't check. It answers a link shared from another iPhone, or more than six months ago. Only the iPhone that shared the link can add it."
            )
        case .otherPhone(let groupName, nil):
            EmptyStateView(
                title: "Open This on the Other iPhone", systemImage: "iphone",
                description: "This answers a link for \(groupName) that was shared from another iPhone, or more than six months ago. Only the iPhone that shared the link can add it."
            )
        case .linkEnded(let groupName):
            EmptyStateView(
                title: "This Link Has Ended", systemImage: "link",
                description: "The invite link for \(groupName) was closed, or someone was removed from the group, after this link was shared. Share a new link so they can send it again."
            )
        case .groupMissing(let groupName):
            EmptyStateView(
                title: "Group Not Found", systemImage: "person.3",
                description: "\(groupName) isn't on this iPhone anymore."
            )
        case .unknownPerson:
            EmptyStateView(
                title: "This Link Doesn't Open", systemImage: "link",
                description: "It names someone the link didn't. Ask for it to be sent again."
            )
        case .personMissing(let name, let groupName):
            EmptyStateView(
                title: "Someone Is Missing", systemImage: "person.crop.circle.badge.questionmark",
                description: "\(name) isn't in \(groupName) anymore, so this can't be added."
            )
        case .personLeft(let name, let groupName):
            EmptyStateView(
                title: "Someone Left", systemImage: "person.crop.circle.badge.minus",
                description: "\(name) has left \(groupName), so this can't be added."
            )
        case .cannotSplit:
            EmptyStateView(
                title: "This Can't Be Split", systemImage: "divide",
                description: "The amount doesn't divide between these people. Ask for it to be sent again."
            )
        case .receiptChanged(let groupName):
            EmptyStateView(
                title: "The Receipt Changed", systemImage: "doc.text.magnifyingglass",
                description: "This expense in \(groupName) was edited or deleted after the link was made. Share a new link so they can pick again."
            )
        case .notInExpense(let name):
            EmptyStateView(
                title: "Not in This Expense", systemImage: "person.crop.circle.badge.questionmark",
                description: "\(name) isn't part of this expense, so there's nothing for them to pick."
            )
        case .picksInApp(_, isYou: true):
            EmptyStateView(
                title: "Pick in Splt", systemImage: "checklist",
                description: "These picks name you. Pick your own items on the expense in Splt instead."
            )
        case .picksInApp(let name, isYou: false):
            EmptyStateView(
                title: "Pick in Splt", systemImage: "checklist",
                description: "\(name) uses Splt, so they pick their own items in the app. Picks from a link are for friends who can't open the group in Splt."
            )
        case .picksNeedAdder(let name, .some):
            EmptyStateView(
                title: "These Picks Can't Be Added", systemImage: "person.crop.circle.badge.questionmark",
                description: "\(name) can join the group and pick in Splt, or you can edit the expense to change their items."
            )
        case .picksNeedAdder(let name, nil):
            EmptyStateView(
                title: "These Picks Can't Be Added", systemImage: "person.crop.circle.badge.questionmark",
                description: "This expense doesn't say who added it, so picks for \(name) can't be added from a link. Edit the expense to change their items."
            )
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}
