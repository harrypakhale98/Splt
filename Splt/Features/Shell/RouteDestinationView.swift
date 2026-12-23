import SpltCore
import SwiftUI

extension View {
    /// Registers every pushable `Route` on a navigation stack.
    func routeDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            RouteDestinationView(route: route)
                // a link or a merge can swap one group or friend for another in place, and the page must
                // start again with the new one instead of keeping what it loaded for the last
                .id(route)
                .modifier(ZoomDestination(route: route))
        }
    }
}

struct RouteDestinationView: View {
    let route: Route

    var body: some View {
        switch route {
        case .group(let id):
            GroupDetailView(groupID: GroupID(rawValue: id))
        case .friend(let id):
            FriendDetailView(friendID: PersonID(rawValue: id))
        case .expense(let id):
            ExpenseDetailView(expenseID: ExpenseID(rawValue: id))
        case .recurringExpenses(let id):
            RecurringExpensesView(groupID: GroupID(rawValue: id))
        case .groupActivity(let id):
            GroupActivityView(groupID: GroupID(rawValue: id))
        case .spending:
            SpendingView()
        }
    }
}

#Preview("Group") {
    NavigationStack { RouteDestinationView(route: .group(UUID())) }
}

#Preview("Friend") {
    NavigationStack { RouteDestinationView(route: .friend(UUID())) }
}
