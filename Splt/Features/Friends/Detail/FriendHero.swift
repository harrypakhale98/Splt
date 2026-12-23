import SpltCore
import SwiftUI

/// The top of a friend's screen, on paper: who they are, the net balance in one big ink number with
/// a sentence that says which way it goes, and the one thing to do next. Settle up is left out when you are square.
struct FriendHero: View {
    let friend: Person
    /// One amount per group and currency, positive when they owe you. The hero nets them, and says
    /// you're even when they cancel but a group still holds a debt.
    let balance: [Money]
    let canSettle: Bool
    /// The line for someone who isn't on Splt yet.
    var invite: FriendDetailModel.InviteOffer = .none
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
            HStack(spacing: 10) {
                AvatarView(person: friend, size: 36)
                Text(friend.name)
                    .font(.headline)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            figure
            inviteLine
            VStack(spacing: 4) {
                if canSettle {
                    Button("Settle Up", action: onSettle)
                        .buttonStyle(PrimaryButtonStyle())
                }
                Button("Add Expense", action: onAdd)
                    .font(.body)
                    .foregroundStyle(Ink.text)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// "Not on Splt yet · Invite", quiet like a group's "2 of 5 joined". Several groups open a menu of them.
    @ViewBuilder
    private var inviteLine: some View {
        switch invite {
        case .none:
            EmptyView()
        case .unavailable:
            Text("Not on Splt yet")
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
        case .direct, .groups:
            Group {
                if invite.choices.isEmpty {
                    Button { onInvite(invite.onlyGroup) } label: { inviteLabel }
                } else {
                    Menu {
                        ForEach(invite.choices) { group in
                            Button(SettleLeg.displayName(of: group)) { onInvite(group.id) }
                        }
                    } label: { inviteLabel }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Invite \(ReminderMessage.firstName(friend.name))")
            .accessibilityValue("Not on Splt yet")
            .accessibilityIdentifier("friend.invite")
        }
    }

    private var inviteLabel: some View {
        HStack(spacing: 4) {
            Text("Not on Splt yet · Invite", comment: "On a friend's page, for someone added by name. The whole line is a button that sends them an invite.")
            Image(systemName: invite.choices.isEmpty ? "chevron.right" : "chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Ink.tertiary)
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
                HeroAmount(amount, showsSign: false)
                Text(sentence(for: amount))
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                if !position.others.isEmpty {
                    Text("Also \(position.otherAmounts(locale: locale))")
                        .font(Typeface.figure)
                        .foregroundStyle(Ink.secondary)
                        .accessibilityLabel(Text("Also \(position.spokenOthers(locale: locale))"))
                }
            } else {
                Text(position.settledTitle)
                    .font(Typeface.hero(size: 44))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .letterpress()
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

    private func sentence(for amount: Money) -> String {
        let first = ReminderMessage.firstName(friend.name)
        return amount.isPositive
            ? String(localized: "\(first) owes you")
            : String(localized: "You owe \(first)")
    }
}
