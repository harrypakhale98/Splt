import SpltCore
import SwiftUI

/// The top of a friend's screen, on paper: their disc beside words that say which way the money goes and one big
/// number, and the one thing to do next. Their name is the screen's title, so it isn't said again here. Settle up
/// is left out when you are square.
struct FriendHero: View {
    let friend: Person
    /// One amount per group and currency, positive when they owe you. The hero nets them, and says
    /// you're even when they cancel but a group still holds a debt.
    let balance: [Money]
    let canSettle: Bool
    /// The line for someone added by name, whom nobody has joined as yet.
    var invite: FriendDetailModel.InviteOffer = .none
    /// Why nobody can be invited now, for the line when the invite is unavailable.
    var inviteProblem: String?
    /// What each group is called here, for the menu of them.
    var groupNames: [GroupID: String] = [:]
    /// Sends an invite to one of the groups, or with nil to your direct group.
    var onInvite: (GroupID?) -> Void = { _ in }
    let onSettle: () -> Void
    let onAdd: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dataServices) private var services

    private var totals: BalanceTotals {
        BalanceTotals(amounts: balance)
    }

    private var position: NetPosition {
        NetPosition(owedToYou: totals.owedToYou, youOwe: totals.youOwe, unitValues: services?.rates.snapshot.unitValues() ?? [:])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                // the bar and the words beside it say the name, so the disc would only repeat it
                AvatarView(person: friend, size: 44)
                    .accessibilityHidden(true)
                figure
            }
            inviteLine
            VStack(spacing: 12) {
                if canSettle {
                    Button("Settle Up", action: onSettle)
                        .buttonStyle(PrimaryButtonStyle())
                }
                Button("Add Expense", action: onAdd)
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// "Added by name · Invite", quiet like a group's "2 of 5 joined". Several groups open a menu of them.
    @ViewBuilder
    private var inviteLine: some View {
        switch invite {
        case .none:
            EmptyView()
        case .unavailable:
            VStack(alignment: .leading, spacing: 2) {
                Text("Added by name")
                    .font(.subheadline)
                if let inviteProblem {
                    Text(inviteProblem)
                        .font(.footnote)
                }
            }
            .foregroundStyle(Ink.secondary)
            .accessibilityElement(children: .combine)
        case .direct, .groups:
            Group {
                if invite.choices.isEmpty {
                    Button { onInvite(invite.onlyGroup) } label: { inviteLabel }
                } else {
                    Menu {
                        ForEach(invite.choices) { group in
                            Button(groupNames[group.id] ?? SettleLeg.displayName(of: group)) { onInvite(group.id) }
                        }
                    } label: { inviteLabel }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Invite \(ReminderMessage.firstName(friend.name))")
            .accessibilityValue("Added by name")
            .accessibilityIdentifier("friend.invite")
        }
    }

    private var inviteLabel: some View {
        HStack(spacing: 4) {
            Text("Added by name · Invite", comment: "On a friend's page, for someone nobody has joined as yet. The whole line is a button that sends them an invite.")
            RowChevron(kind: invite.choices.isEmpty ? .opens : .actions)
        }
        .font(.subheadline)
        .foregroundStyle(Ink.secondary)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var figure: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let amount = position.primary {
                BalanceStatement(
                    main: .init(words: words(for: amount), money: amount),
                    others: position.others.map { .init(words: words(for: $0), money: $0) }
                )
            } else {
                SettledStatement(words: position.settledTitle)
                Group {
                    if position.isEven {
                        Text(NetPosition.sentence(owedToYou: totals.owedToYou, youOwe: totals.youOwe, locale: locale))
                    } else {
                        Text("Nothing owed between you and \(ReminderMessage.firstName(friend.name)).")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func words(for amount: Money) -> String {
        let first = ReminderMessage.firstName(friend.name)
        return amount.isPositive
            ? String(localized: "\(first) owes you")
            : String(localized: "You owe \(first)")
    }
}
