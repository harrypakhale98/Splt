import SpltCore
import SwiftUI

/// Shares a group's balances as a web link, for a friend without an iPhone. The numbers travel
/// inside the link, so nothing is uploaded. Opened from the group's share menu.
struct ShareBalanceLinkView: View {
    let me: PersonID?
    /// The group as the sheet opened. A sync while it is open must not reorder the people or renumber
    /// the expenses the reply code remembers, or an item-picks reply would land on the wrong receipt.
    @State private var group: SplitGroup
    @State private var people: [PersonID: Person]
    @State private var expenses: [Expense]
    @State private var balances: GroupBalances?

    @Environment(\.dismiss) private var dismiss
    /// For who has joined the group: they pick their items in the app, everyone else on the page.
    @Environment(\.dataServices) private var services
    @State private var includesExpenses = true
    @State private var allowsReplies = true
    /// The moment the sheet opened: the link is a snapshot of it.
    @State private var now = Date()
    /// The code a reply sends back, which this phone remembers. Made when the sheet opens.
    @State private var replyToken: String?

    init(group: SplitGroup, me: PersonID?, people: [PersonID: Person], expenses: [Expense], balances: GroupBalances?) {
        self.me = me
        _group = State(initialValue: group)
        _people = State(initialValue: people)
        _expenses = State(initialValue: expenses)
        _balances = State(initialValue: balances)
    }

    /// The link, or nil when the group doesn't fit in one.
    private var link: URL? {
        try? BalanceLink.url(for: Self.snapshot(
            group: group, me: me, people: people, expenses: expenses, balances: balances,
            includesExpenses: includesExpenses, now: now,
            replyToken: allowsReplies ? replyToken : nil,
            share: services?.memberStatus.share(for: group.id) ?? .unknown
        ))
    }

    /// What the link holds. The page names a one-to-one group after you, as an invite does: it is read by
    /// the friend the group is stored under.
    static func snapshot(
        group: SplitGroup, me: PersonID?, people: [PersonID: Person], expenses: [Expense], balances: GroupBalances?,
        includesExpenses: Bool, now: Date, replyToken: String?, share: GroupShareState
    ) -> BalanceSnapshot {
        var snapshot = BalanceSnapshot(
            group: group, me: me, people: people, expenses: expenses, balances: balances,
            includesExpenses: includesExpenses, now: now, replyToken: replyToken, share: share
        )
        if group.kind == .friend { snapshot.nameAfterSender(me.flatMap { people[$0] }) }
        return snapshot
    }

    /// The words sent with the link, for whoever reads it.
    static func words(for group: SplitGroup) -> (subject: String, message: String) {
        // a one-to-one group has no name both people know it by
        if group.kind == .friend {
            return (String(localized: "Our balances"), String(localized: "What we owe each other, from Splt."))
        }
        return (
            String(localized: "\(group.name) balances"),
            String(localized: "What everyone owes in \(group.name), from Splt.")
        )
    }

    var body: some View {
        let link = link
        let words = Self.words(for: group)
        NavigationStack {
            List {
                Section {
                    RaisedRows {
                        preview
                    }
                }
                .raisedSection()
                Section {
                    RaisedRows {
                        HStack {
                            Text("Who owes whom")
                            Spacer()
                            Image(systemName: "checkmark")
                                .foregroundStyle(Ink.secondary)
                                .accessibilityLabel("Always included")
                        }
                        .accessibilityElement(children: .combine)
                        Toggle("Recent Expenses", isOn: $includesExpenses)
                            .tint(Ink.switchOn)
                        Toggle("Let Them Send Expenses Back", isOn: $allowsReplies)
                            .tint(Ink.switchOn)
                            .accessibilityIdentifier("balanceLink.replies")
                    }
                } footer: {
                    Text(footer(fits: link != nil))
                        .sectionFooterStyle()
                        .padding(.horizontal, Depth.pageMargin + 4)
                }
                .raisedSection()
            }
            .paperBackground()
            // the footer fades under Share Link rather than meeting a hard edge
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .navigationTitle("Share as a Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                }
            }
            .safeAreaBar(edge: .bottom) {
                Group {
                    if let link {
                        ShareLink(
                            item: link,
                            subject: Text(words.subject),
                            message: Text(words.message)
                        ) {
                            Text("Share Link")
                        }
                    } else {
                        Button("Share Link") {}
                            .disabled(true)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, Depth.pageMargin + 4)
                .padding(.bottom, 8)
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            guard replyToken == nil else { return }
            replyToken = BalanceReplyStore().token(
                for: group.id,
                people: BalanceSnapshot.memberOrder(group: group, expenses: expenses, balances: balances),
                listed: BalanceSnapshot.listedExpenses(expenses),
                afterRemoval: services?.lastRemoval(in: group.id)
            )
        }
    }

    private var preview: some View {
        HStack(spacing: 12) {
            // the group as it shows in your list of groups
            GroupGlyph(symbol: group.symbol, cover: group.shownCoverFileName, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(DirectGroupName.title(of: group, me: me, people: people)) · balances")
                    .font(.headline)
                    .lineLimit(1)
                Text("Opens in any browser, as of \(now.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func footer(fits: Bool) -> LocalizedStringKey {
        if fits, allowsReplies {
            "The numbers travel inside the link, so nothing is uploaded. It's a snapshot and won't change after you send it. Anyone with the link can see these names and amounts, and can send you an expense, a payment or their item picks as a link, which you check on this iPhone before it's added."
        } else if fits {
            "The numbers travel inside the link, so nothing is uploaded. It's a snapshot and won't change after you send it. Anyone with the link can see these names and amounts."
        } else {
            "This group has too many people to fit in a link."
        }
    }
}

#Preview {
    let me = Person(name: "Maya", kind: .me)
    let leo = Person(name: "Leo")
    let group = SplitGroup(name: "Lisbon trip", currencyCode: "EUR", memberIDs: [me.id, leo.id])
    return Color.clear.sheet(isPresented: .constant(true)) {
        ShareBalanceLinkView(group: group, me: me.id, people: [me.id: me, leo.id: leo], expenses: [], balances: nil)
    }
}
