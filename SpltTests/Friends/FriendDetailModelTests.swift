import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Friend detail model")
struct FriendDetailModelTests {
    @Test func showsBalanceExpensesAndGroups() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        try fixture.addExpense("Taxi", cents: 600, paidBy: fixture.priya, splitBetween: [fixture.priya.id, fixture.sam.id])
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.friend?.name == "Sam")
        // The group simplifies, so Sam also pays you what Sam owes Priya, and Priya owes you that much less.
        #expect(model.balance == [usdAmount(1300)])
        #expect(model.expenses.map(\.title).sorted() == ["Dinner"])
        #expect(model.groupRows.map(\.name) == ["Flat"])
        #expect(model.owedToYou == [usdAmount(1300)])
        #expect(model.settleRequest?.legs.count == 1)
        #expect(!model.isSettled)
    }

    @Test func countsExpensesFromANewerVersionInGroupsYouShare() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        try addUnreadableExpense(in: fixture.group.id, fixture)
        try addUnreadableExpense(in: trip.id, fixture)
        #expect(FriendDetailModel(friendID: fixture.sam.id, services: fixture.services).unreadableCount == 2)
        // Priya isn't in the trip
        #expect(FriendDetailModel(friendID: fixture.priya.id, services: fixture.services).unreadableCount == 1)
    }

    // MARK: Inviting

    @Test func aFriendWithNoGroupIsInvitedToYourDirectGroupMadeOnTheTap() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        let model = FriendDetailModel(friendID: hana.id, services: fixture.services)
        #expect(model.inviteOffer(canSend: true) == .direct)
        // looking at the page makes nothing
        #expect(try fixture.services.groups.groups(includeArchived: true).map(\.id) == [fixture.group.id])

        let request = try #require(model.inviteRequest())
        #expect(request.invitee == .person(hana))
        let direct = try #require(try fixture.services.groups.group(id: request.groupID))
        #expect(direct.kind == .friend)
        #expect(Set(direct.memberIDs) == [fixture.me.id, hana.id])
        // a second invite goes to the same group
        #expect(model.inviteOffer(canSend: true).onlyGroup == direct.id)
        #expect(model.inviteRequest()?.groupID == direct.id)
    }

    @Test func aFriendInAGroupIsInvitedToThatGroup() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        let model = FriendDetailModel(friendID: hana.id, services: fixture.services)
        let offer = model.inviteOffer(canSend: true)
        #expect(offer.onlyGroup == fixture.group.id)
        #expect(model.inviteRequest(for: offer.onlyGroup)?.groupID == fixture.group.id)
        #expect(try fixture.services.groups.groups(includeArchived: true).count == 1)
    }

    @Test func severalGroupsAreAChoice() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, hana.id])
        try fixture.services.groups.create(trip)
        let model = FriendDetailModel(friendID: hana.id, services: fixture.services)
        #expect(Set(model.inviteOffer(canSend: true).choices.map(\.id)) == [fixture.group.id, trip.id])
        #expect(model.inviteRequest(for: trip.id)?.groupID == trip.id)
    }

    @Test func nobodyIsInvitedWithoutICloudOrOnceOnSplt() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        #expect(FriendDetailModel(friendID: hana.id, services: fixture.services).inviteOffer(canSend: false) == .unavailable)
        #expect(FriendDetailModel(friendID: fixture.sam.id, services: fixture.services).inviteOffer(canSend: true) == .none)
    }

    @Test func aSettledFriendOffersNothingToSettle() throws {
        let fixture = try Fixture()
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.isSettled)
        #expect(model.settleRequest == nil)
        #expect(model.owedToYou.isEmpty)
    }

    @Test func listsPaymentsBetweenTheTwoOfYou() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let toMe = Payment(groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(400), date: fixture.clock.start)
        let other = Payment(groupID: fixture.group.id, payer: fixture.priya.id, receiver: fixture.me.id, amount: usdAmount(500), date: fixture.clock.start)
        try fixture.services.payments.record(toMe)
        try fixture.services.payments.record(other)
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.payments.map(\.id) == [toMe.id])
        #expect(model.balance == [usdAmount(600)])
    }

    /// As expenses are, also across groups and with one undone. Several, since ids are random and could fall in this
    /// order by chance.
    @Test func paymentsWithTheSameDateListTheLastAddedFirst() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Lisbon", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        func pay(_ cents: Int64, on date: Date, toMe: Bool, in group: GroupID) throws -> PaymentID {
            let payment = Payment(
                groupID: group, payer: toMe ? fixture.sam.id : fixture.me.id, receiver: toMe ? fixture.me.id : fixture.sam.id,
                amount: usdAmount(cents), date: date
            )
            try fixture.services.payments.record(payment)
            return payment.id
        }
        let day = utcDate(2026, 5, 10)
        let sameDay = try (1...8).map { try pay(Int64($0) * 100, on: day, toMe: $0 < 4, in: $0.isMultiple(of: 2) ? trip.id : fixture.group.id) }
        // the date still comes first, whenever a payment was added
        let earlier = try pay(900, on: utcDate(2026, 5, 9), toMe: true, in: trip.id)
        try fixture.services.payments.undo(id: sameDay[2])
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.payments.map(\.id) == sameDay.reversed() + [earlier])
    }

    @Test func keepsPaymentsInAGroupTheFriendLeft() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let payment = Payment(groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(1000), date: fixture.clock.start)
        try fixture.services.payments.record(payment)
        // Sam is square, so Sam can leave the group
        try fixture.services.groups.removeMember(fixture.sam.id, from: fixture.group.id)
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        model.refresh()
        #expect(model.payments.map(\.id) == [payment.id])
    }

    @Test func undoAndRestoreChangeTheBalance() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let payment = Payment(groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(1000), date: fixture.clock.start)
        try fixture.services.payments.record(payment)
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.isSettled)

        model.undo(payment)
        #expect(model.balance == [usdAmount(1000)])
        let undone = try #require(model.payments.first)
        #expect(undone.isDeleted)

        model.restore(undone)
        #expect(model.isSettled)
    }

    @Test func newExpensesGoToOneHiddenDirectGroup() throws {
        let fixture = try Fixture()
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        let first = try #require(model.expenseGroup())
        let second = try #require(model.expenseGroup())
        #expect(first == second)
        let group = try #require(try fixture.services.groups.group(id: first))
        #expect(group.kind == .friend)
        #expect(Set(group.memberIDs) == [fixture.me.id, fixture.sam.id])
        #expect(group.name == "Sam")
    }

    @Test func directExpensesCountInTheFriendBalance() throws {
        let fixture = try Fixture()
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        let direct = try #require(model.expenseGroup())
        try fixture.services.expenses.add(Expense(
            groupID: direct, title: "Coffee", total: usdAmount(800), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .equal(participants: [fixture.me.id, fixture.sam.id])
        ))
        model.refresh()
        #expect(model.balance == [usdAmount(400)])
        #expect(model.groupRows.first?.name == "Direct expenses")
        #expect(model.expenses.map(\.title) == ["Coffee"])
    }

    @Test func anUnknownFriendLoadsAsMissing() throws {
        let fixture = try Fixture()
        let model = FriendDetailModel(friendID: PersonID(), services: fixture.services)
        #expect(model.friend == nil)
        #expect(model.didLoad)
    }

    @Test func worksOutWhatYouLentOrOweOnAnExpense() throws {
        let fixture = try Fixture()
        let dinner = try fixture.addExpense("Dinner", cents: 3000)
        let taxi = try fixture.addExpense("Taxi", cents: 600, paidBy: fixture.priya, splitBetween: [fixture.priya.id, fixture.sam.id])
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        // you paid 30 for three people: your net is 20, but Sam owes you 10 of it
        #expect(model.netWithFriend(in: dinner) == usdAmount(1000))
        #expect(model.netWithFriend(in: taxi) == nil)
        let lunch = try fixture.addExpense("Lunch", cents: 900, paidBy: fixture.sam)
        #expect(model.netWithFriend(in: lunch) == usdAmount(-300))
        let cab = try fixture.addExpense("Cab", cents: 900, paidBy: fixture.priya)
        #expect(model.netWithFriend(in: cab) == usdAmount(0))
        #expect(model.rowSummary(for: dinner).payerText == "You paid")
        #expect(model.rowSummary(for: taxi).payerText == "Priya paid")
        #expect(model.rowSummary(for: dinner).detail(locale: Locale(identifier: "en_US")) == "you lent $10.00")
        // the group's members, so the payer's color is the one they have there
        #expect(model.memberIDs(of: dinner) == fixture.group.memberIDs)
    }

    @Test func saysWhoPaidAsTheGroupsListDoes() throws {
        let fixture = try Fixture()
        let dinner = Expense(
            groupID: fixture.group.id, title: "Dinner", total: usdAmount(9000), date: fixture.clock.start,
            payers: [fixture.me.id: usdAmount(3000), fixture.sam.id: usdAmount(3000), fixture.priya.id: usdAmount(3000)],
            split: .equal(participants: fixture.everyone)
        )
        try fixture.services.expenses.add(dinner)
        let lunch = Expense(
            groupID: fixture.group.id, title: "Lunch", total: usdAmount(6000), date: fixture.clock.start,
            payers: [fixture.me.id: usdAmount(3000), fixture.sam.id: usdAmount(3000)],
            split: .equal(participants: fixture.everyone)
        )
        try fixture.services.expenses.add(lunch)
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.rowSummary(for: dinner).payerText == "3 people paid")
        #expect(model.rowSummary(for: lunch).payerText == "You and Sam paid")
    }

    @Test func aRefundOnTheTimelineKeepsItsMinusSign() throws {
        let fixture = try Fixture()
        let refund = Expense(
            groupID: fixture.group.id, title: "Return", total: usdAmount(-2000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .equal(participants: [fixture.me.id, fixture.sam.id])
        )
        try fixture.services.expenses.add(refund)
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        let shown = try #require(model.expenses.first)
        #expect(shown.isRefund)
        let text = MoneyFormatting.string(shown.total, locale: Locale(identifier: "en_US"), showsSign: shown.isRefund)
        #expect(text.hasPrefix("\u{2212}"))
    }

    @Test func groupsTheTimelineByMonthNewestFirst() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func expense(_ title: String, _ month: Int, _ day: Int) -> Expense {
            Expense(
                title: title, total: usdAmount(100),
                date: calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!,
                paidBy: PersonID(), split: .equal(participants: [PersonID()])
            )
        }
        let expenses = [expense("a", 3, 4), expense("b", 5, 1), expense("c", 3, 20), expense("d", 5, 28)]
        #expect(ExpenseSectioning.grouping(for: expenses, isTrip: false, calendar: calendar) == .month)
        let months = ExpenseSectioning.sections(expenses, grouping: .month, calendar: calendar)
        #expect(months.count == 2)
        #expect(months[0].expenses.map(\.title) == ["d", "b"])
        #expect(months[1].expenses.map(\.title) == ["c", "a"])
        #expect(months[0].start > months[1].start)
        #expect(ExpenseSectioning.sections([], grouping: .month, calendar: calendar).isEmpty)
    }

    // MARK: Hiding and blocking

    private func page(_ state: FriendVisibilityStore.State?) throws -> (FriendDetailModel, FriendVisibilityStore, PersonID) {
        let fixture = try Fixture()
        let store = FriendVisibilityStore(defaults: isolatedDefaults())
        store.set(state, for: fixture.sam.id)
        let model = FriendDetailModel(
            friendID: fixture.sam.id, services: fixture.services, visibility: store, reminders: idleReminders()
        )
        return (model, store, fixture.sam.id)
    }

    /// Hide on a blocked friend's page made them hidden, which took the block back without saying so.
    @Test func onlyUnblockAndShowTakeABlockBack() throws {
        let (model, store, sam) = try page(.blocked)
        #expect(model.visibilityActions == [.show, .unblock])
        model.perform(.unblock)
        #expect(store.state(of: sam) == .hidden)
        #expect(model.visibilityActions == [.show, .block])
        model.perform(.show)
        #expect(store.state(of: sam) == nil)
        #expect(model.visibilityActions == [.hide, .block])
    }

    @Test func hidingAndBlockingFromThePage() async throws {
        let (model, store, sam) = try page(nil)
        model.perform(.hide)
        #expect(store.state(of: sam) == .hidden)
        #expect(model.reminderCancellation == nil)
        model.perform(.block)
        #expect(store.state(of: sam) == .blocked)
        // a blocked friend gets no reminder that was already scheduled
        #expect(model.reminderCancellation != nil)
        await model.reminderCancellation?.value
    }

    // MARK: Which group an invite is for

    @Test func aGroupMadeWhileThePageIsOpenIsOfferedToo() async throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        let model = FriendDetailModel(friendID: hana.id, services: fixture.services)
        #expect(model.inviteOffer(canSend: true).onlyGroup == fixture.group.id)
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, hana.id])
        try fixture.services.groups.create(trip)
        #expect(await eventually { Set(model.friendGroups.map(\.id)) == [fixture.group.id, trip.id] })
        #expect(Set(model.inviteOffer(canSend: true).choices.map(\.id)) == [fixture.group.id, trip.id])
    }

    @Test func someoneWhoseOnlyGroupIsArchivedIsInvitedToIt() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, hana.id])
        try fixture.services.groups.create(trip)
        try fixture.services.groups.setArchived(true, id: trip.id)
        #expect(FriendDetailModel(friendID: hana.id, services: fixture.services).inviteOffer(canSend: true).onlyGroup == trip.id)
        // an open group comes first
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        #expect(FriendDetailModel(friendID: hana.id, services: fixture.services).inviteOffer(canSend: true).onlyGroup == fixture.group.id)
    }
}
