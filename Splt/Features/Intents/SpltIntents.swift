import AppIntents
import Foundation

struct AddExpenseIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Expense"
    static let description = IntentDescription("Adds an expense you paid and splits it the group's usual way.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @Parameter(title: "What For", requestValueDialog: "What was it for?")
    var title: String

    @Parameter(title: "Amount", requestValueDialog: "How much was it?")
    var amount: Double

    @Parameter(title: "Group")
    var group: GroupEntity?

    @Parameter(title: "Friend")
    var friend: FriendEntity?

    // a group or a friend, never both: once one is set the other is hidden, and a group wins in a shortcut
    // saved with both, as in View Balance
    static var parameterSummary: some ParameterSummary {
        When(\.$group, .hasAnyValue) {
            Summary("Add \(\.$title) for \(\.$amount)") {
                \.$group
            }
        } otherwise: {
            When(\.$friend, .hasAnyValue) {
                Summary("Add \(\.$title) for \(\.$amount)") {
                    \.$friend
                }
            } otherwise: {
                Summary("Add \(\.$title) for \(\.$amount)") {
                    \.$group
                    \.$friend
                }
            }
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentLock.requireUnlocked()
        guard let services = IntentServices.shared.live() else { throw IntentError.noStorage }
        do {
            let chosen = try IntentActions.chosen(group: group, friend: friend)
            let added = try await IntentActions(services: services).addExpense(
                title: title, amount: amount, group: chosen.group, friend: chosen.friend
            )
            await IntentServices.shared.sendChanges()
            return .result(dialog: IntentDialog(stringLiteral: added.sentence()))
        } catch let failure as IntentActions.Failure {
            throw IntentError(failure)
        }
    }
}

struct SettleUpIntent: AppIntent {
    static let title: LocalizedStringResource = "Settle Up"
    static let description = IntentDescription("Opens Splt ready to settle up with a friend.")

    @Parameter(title: "Friend", requestValueDialog: "Who do you want to settle up with?")
    var friend: FriendEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Settle up with \(\.$friend)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        // one who is gone since the shortcut was saved is asked for again, as when nobody was chosen
        guard !friend.isMissing else { throw $friend.needsValueError("Who do you want to settle up with?") }
        return .result(opensIntent: OpenURLIntent(DeepLink.settle(friend.id).url))
    }
}

struct ViewBalanceIntent: AppIntent {
    static let title: LocalizedStringResource = "View Balance"
    static let description = IntentDescription("Says what you owe or are owed, overall or with one friend or group.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @Parameter(title: "Friend")
    var friend: FriendEntity?

    @Parameter(title: "Group")
    var group: GroupEntity?

    // a friend or a group, never both, as in Add Expense
    static var parameterSummary: some ParameterSummary {
        When(\.$group, .hasAnyValue) {
            Summary("View balance in \(\.$group)")
        } otherwise: {
            When(\.$friend, .hasAnyValue) {
                Summary("View balance with \(\.$friend)")
            } otherwise: {
                Summary("View balance with \(\.$friend)") {
                    \.$group
                }
            }
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentLock.requireUnlocked()
        guard let services = IntentServices.shared.live() else { throw IntentError.noStorage }
        do {
            let chosen = try IntentActions.chosen(group: group, friend: friend)
            let text = try IntentActions(services: services).balanceSentence(friend: chosen.friend, group: chosen.group)
            return .result(dialog: IntentDialog(stringLiteral: text))
        } catch let failure as IntentActions.Failure {
            throw IntentError(failure)
        }
    }
}

/// What Siri says when an intent cannot finish.
struct IntentError: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource

    static let noStorage = IntentError(localizedStringResource: "Splt couldn't open its data.")
    static let locked = IntentError(localizedStringResource: "Splt is locked. Unlock it to continue.")
    /// For a friend or group asked for by name. Unlocking doesn't help, since no name is given out while the lock is on,
    /// so it names the switch in Account that does.
    static func namesHidden(_ kind: BiometricKind = BiometricAuth().kind()) -> IntentError {
        IntentError(localizedStringResource: "Turn off Require \(kind.name) in Splt to choose by name.")
    }
    static let paymentNotSaved = IntentError(localizedStringResource: "The payment couldn't be saved. Try again.")

    init(localizedStringResource: LocalizedStringResource) {
        self.localizedStringResource = localizedStringResource
    }

    init(_ failure: IntentActions.Failure) {
        switch failure {
        case .noGroup: self.init(localizedStringResource: "Create a group in Splt first.")
        case .badAmount: self.init(localizedStringResource: "That isn't an amount Splt can add.")
        case .unknownFriend: self.init(localizedStringResource: "Splt can't find that friend.")
        case .unknownGroup: self.init(localizedStringResource: "Splt can't find that group.")
        case .saveFailed: self.init(localizedStringResource: "The expense couldn't be saved. Try again.")
        }
    }
}

struct SpltShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddExpenseIntent(),
            phrases: [
                "Add an expense in \(.applicationName)",
                "Add a bill to \(.applicationName)",
                "Split a bill with \(.applicationName)"
            ],
            shortTitle: "Add Expense",
            systemImageName: "plus"
        )
        AppShortcut(
            intent: SettleUpIntent(),
            phrases: [
                "Settle up with \(\.$friend) in \(.applicationName)",
                "Pay back \(\.$friend) in \(.applicationName)"
            ],
            shortTitle: "Settle Up",
            systemImageName: "checkmark.circle"
        )
        AppShortcut(
            intent: ViewBalanceIntent(),
            phrases: [
                "What do I owe in \(.applicationName)",
                "Check my balance in \(.applicationName)"
            ],
            shortTitle: "View Balance",
            systemImageName: "scalemass"
        )
        AppShortcut(
            intent: SplitLastPaymentIntent(),
            phrases: [
                "Split my last payment in \(.applicationName)",
                "Split my last purchase with \(.applicationName)"
            ],
            shortTitle: "Split Last Payment",
            // To Split's one mark, as on the control for the same action
            systemImageName: "tray.full"
        )
    }
}
