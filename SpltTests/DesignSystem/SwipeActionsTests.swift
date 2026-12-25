import SpltCore
import SwiftUI
import Testing
import UIKit
@testable import Splt

/// The actions VoiceOver offers on every row that swipes. The list offers a row's swipes by itself. iOS 27 also adds the
/// swipes' own buttons, and then each action is read twice.
@MainActor
@Suite("Swipe actions in VoiceOver", .serialized)
struct SwipeActionsTests {
    private let scene = ExpensePreviewSupport.scene()
    private var services: DataServices { scene.services }
    private var trip: SampleData.Trip { scene.trip }

    @Test func activityRowsOfferEachActionOnce() async throws {
        // from someone else's phone, so it starts out unread
        try services.makeChangeTracker().applyRemote(ActivityRecord(ActivityEntry(
            groupID: trip.trip.id, actorID: trip.maya.id, event: .groupRenamed(from: "Lisbon", to: "Lisbon Trip"), createdAt: Date()
        )).syncPayload)
        let model = ActivityModel(services: services)
        let screen = try await SpokenScreen(List { ActivityFeed(model: model) { _ in } })
        defer { screen.close() }
        try await screen.expect(["Read"], onRow: "Maya Chen renamed")
        try await screen.expect(["Undo Payment"], onRow: "Jonas Weber paid Maya Chen")
        try await screen.expect(["Restore Expense"], onRow: "You deleted Airbnb")
        try await screen.expect([], onRow: "You added Rent")
    }

    @Test func toSplitRowsOfferEachActionOnce() async throws {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: file.url) }
        file.update {
            _ = $0.capture(merchant: "Blue Bottle", amount: Money(minorUnits: 640, currencyCode: "USD"), date: Date(), source: .wallet, now: Date())
        }
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        let controller = InboxController(services: services, inbox: inbox)
        controller.update()
        let target = try #require(controller.review?.toSplit.first?.target?.name)
        let screen = try await SpokenScreen(List { InboxSection(controller: controller) })
        defer { screen.close() }
        try await screen.expect(["Mine", "Split with \(target)"], onRow: "Blue Bottle")
    }

    @Test func friendRowsOfferEachActionOnce() async throws {
        let screen = try await SpokenScreen(FriendsView().environment(\.dataServices, services))
        defer { screen.close() }
        try await screen.expect(["Hide", "Remind", "Settle Up"], onRow: "Maya Chen")
        try await screen.expect(["Hide", "Settle Up"], onRow: "Priya Nair")
    }

    @Test func aFriendsPaymentsOfferEachActionOnce() async throws {
        let usd = { Money(minorUnits: $0, currencyCode: "USD") }
        try services.payments.record(Payment(groupID: trip.trip.id, payer: trip.me.id, receiver: trip.maya.id, amount: usd(500), date: Date()))
        let undone = Payment(groupID: trip.trip.id, payer: trip.maya.id, receiver: trip.me.id, amount: usd(700), date: Date())
        try services.payments.record(undone)
        try services.payments.undo(id: undone.id)
        let screen = try await SpokenScreen(
            NavigationStack { FriendDetailView(friendID: trip.maya.id) }.environment(\.dataServices, services)
        )
        defer { screen.close() }
        try await screen.expect(["Undo Payment"], onRow: "You paid Maya Chen")
        try await screen.expect(["Restore Payment"], onRow: "Maya Chen paid you")
    }

    @Test func groupRowsOfferEachActionOnce() async throws {
        let screen = try await SpokenScreen(GroupsListView().environment(\.dataServices, services))
        defer { screen.close() }
        try await screen.expect(["Archive"], onRow: "Lisbon Trip")
    }

    @Test func membersInGroupSettingsOfferEachActionOnce() async throws {
        let screen = try await SpokenScreen(GroupSettingsView(groupID: trip.trip.id).environment(\.dataServices, services))
        defer { screen.close() }
        try await screen.expect(["Remove"], onRow: "Hana Sato")
        try await screen.expect([], onRow: "You")
    }

    @Test func membersOfANewGroupOfferEachActionOnce() async throws {
        let screen = try await SpokenScreen(CreateGroupView().environment(\.dataServices, services))
        defer { screen.close() }
        try await screen.type("Zoe", into: "Add by Name")
        try await screen.press("Add Person")
        try await screen.expect(["Remove"], onRow: "Zoe")
    }

    @Test func recurringExpensesOfferEachActionOnce() async throws {
        for (title, isActive) in [("Rent", true), ("Internet", false)] {
            try services.recurring.add(RecurringExpense(
                groupID: trip.flat.id, title: title, total: Money(minorUnits: 3_990, currencyCode: "USD"), category: .rent,
                payers: [trip.me.id: Money(minorUnits: 3_990, currencyCode: "USD")],
                split: .equal(participants: [trip.me.id, trip.maya.id]),
                rule: RecurrenceRule(frequency: .monthly, startDate: Date()), isActive: isActive
            ))
        }
        let screen = try await SpokenScreen(
            NavigationStack { RecurringExpensesView(groupID: trip.flat.id) }.environment(\.dataServices, services)
        )
        defer { screen.close() }
        try await screen.expect(["Delete", "Pause"], onRow: "Rent")
        try await screen.expect(["Delete", "Resume"], onRow: "Internet")
    }

    @Test func itemsOfAnExpenseOfferEachActionOnce() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.filledDinner()
        model.split.items = [ItemDraft(name: "Pasta", amountText: "60", assignees: [harness.me])]
        let screen = try await SpokenScreen(Form { ItemizedSplitEditor(model: model) })
        defer { screen.close() }
        try await screen.expect(["Delete"], onRow: "Price of Pasta")
    }
}

/// A screen in a tall window of its own, read the way VoiceOver reads it. `accessibilityCustomActions` leaves out what
/// the system adds to a row, so each element is asked for its actions with the call the system uses.
@MainActor
private final class SpokenScreen {
    private let window: UIWindow
    private let wasOn: Bool

    init(_ view: some View) async throws {
        wasOn = try Self.setAccessibility(true)
        do {
            try await Self.waitForSwipes()
            window = try Self.window(showing: view)
        } catch {
            _ = try? Self.setAccessibility(wasOn)
            throw error
        }
    }

    /// Takes the screen away and leaves the simulator's accessibility as it was for the tests that follow.
    func close() {
        window.isHidden = true
        _ = try? Self.setAccessibility(wasOn)
    }

    /// Checks that the row whose label starts this way offers these actions, in alphabetical order, and each one once.
    func expect(_ expected: [String], onRow label: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let row = try #require(
            await Self.first(in: window) { $0.accessibilityLabel?.hasPrefix(label) == true }, "no \(label) row",
            sourceLocation: sourceLocation
        )
        let offered = try await Self.actions(of: row, expecting: expected)
        #expect(offered == expected, "\(label)", sourceLocation: sourceLocation)
    }

    func type(_ text: String, into placeholder: String) async throws {
        let field = try #require(
            await Self.first(in: window) { ($0 as? UITextField)?.placeholder == placeholder } as? UITextField, "no \(placeholder) field"
        )
        field.becomeFirstResponder()
        field.insertText(text)
    }

    func press(_ label: String) async throws {
        let button = try #require(
            await Self.first(in: window) { $0.accessibilityLabel == label && !$0.accessibilityTraits.contains(.notEnabled) }, "no \(label)"
        )
        #expect(button.accessibilityActivate())
    }

    // MARK: The system's side

    /// The number the system asks an element's custom actions by.
    private static let customActions = 2036
    private static let ask = NSSelectorFromString("_iosAccessibilityAttributeValue:")

    /// Turns what VoiceOver turns on on or off, and returns how it was.
    private static func setAccessibility(_ isOn: Bool) throws -> Bool {
        let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let isEnabled = try #require(dlsym(library, "_AXSApplicationAccessibilityEnabled"))
        let setEnabled = try #require(dlsym(library, "_AXSApplicationAccessibilitySetEnabled"))
        let wasOn = unsafeBitCast(isEnabled, to: (@convention(c) () -> Int32).self)() != 0
        unsafeBitCast(setEnabled, to: (@convention(c) (Int32) -> Void).self)(isOn ? 1 : 0)
        return wasOn
    }

    /// Waits until a list offers a swipe by itself. Before that nothing would be offered, or only what the row adds,
    /// and a row read twice would look right.
    private static func waitForSwipes() async throws {
        let sample = try window(showing: List {
            Text("Sample").swipeActions { Button("Swipe") {}.accessibilityHidden(true) }
        })
        defer { sample.isHidden = true }
        let row = try #require(await first(in: sample) { $0.accessibilityLabel == "Sample" })
        try #require(await actions(of: row, expecting: ["Swipe"]) == ["Swipe"], "the list offers no swipes, so nothing can be told")
    }

    private static func window(showing view: some View) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        // tall enough for a list to build all of its rows
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 2_400)
        window.rootViewController = UIHostingController(rootView: view.environment(Router(showsOnboarding: false)))
        window.isHidden = false
        return window
    }

    private static func first(in window: UIWindow, where matches: (NSObject) -> Bool) async throws -> NSObject? {
        for _ in 0..<100 {
            window.layoutIfNeeded()
            var waiting: [NSObject] = [window]
            var seen = Set<ObjectIdentifier>()
            while let next = waiting.popLast() {
                guard seen.insert(ObjectIdentifier(next)).inserted else { continue }
                if next.isAccessibilityElement || next is UITextField, matches(next) { return next }
                waiting += (next.accessibilityElements ?? []).compactMap { $0 as? NSObject }
                waiting += (next as? UIView)?.subviews ?? []
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// What the element offers, sorted. Waits until every expected action is there, and leaves in one that is there twice.
    private static func actions(of element: NSObject, expecting expected: [String]) async throws -> [String] {
        try #require(element.responds(to: ask), "the system asks for actions in another way now")
        let value = unsafeBitCast(element.method(for: ask), to: (@convention(c) (NSObject, Selector, Int) -> Unmanaged<AnyObject>?).self)
        var names: [String] = []
        for _ in 0..<40 {
            let offered = value(element, ask, customActions)?.takeUnretainedValue() as? [[String: Any]] ?? []
            names = offered.compactMap { $0["CustomActionName"] as? String }.sorted()
            if !expected.isEmpty, Set(names) == Set(expected) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return names
    }
}
