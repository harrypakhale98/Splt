import XCTest

/// The core journeys a person takes, end to end, on an empty store or the sample trip.
final class JourneyUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Adds an expense paid by you and split between everyone. `prepare` runs once the split picker is set.
    @MainActor
    private func addExpense(
        _ app: XCUIApplication, amount: String, title: String, split: String? = nil,
        prepare: (@MainActor () -> Void)? = nil
    ) {
        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5), "form did not open")

        typeAmount(amount, in: app)

        // Close the pad before the title takes the keyboard. Focus closes it too, but then the pad slides out
        // while the keyboard slides in and the form scrolls, and that overlap sometimes leaves the app never
        // reporting idle, so every later step waits a minute for it.
        element("expense-amount", in: app).tap()
        XCTAssertTrue(app.buttons["key-0"].waitForNonExistence(timeout: 5), "number pad stayed open")

        let titleField = element("expense-title", in: app)
        XCTAssertTrue(titleField.waitForExistence(timeout: 5), "title field missing")
        titleField.tap()
        titleField.typeText(title)
        titleField.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "keyboard stayed open")

        if let split {
            let segment = app.segmentedControls["split-method"].buttons[split]
            XCTAssertTrue(segment.waitForExistence(timeout: 5), "\(split) missing from the split control")
            // the form scrolls back once the keyboard is gone, and a tap before then lands on whatever is passing
            if !waitUntilHittable(segment, timeout: 5) { reveal(segment, in: app) }
            segment.tap()
            XCTAssertTrue(segment.isSelected, "\(split) was not picked")
            prepare?()
        }

        let save = element("expense-save", in: app)
        XCTAssertTrue(save.isEnabled, "\(title) should be ready to save")
        save.tap()
        XCTAssertTrue(app.navigationBars["Split Lab"].waitForExistence(timeout: 10), "form did not close after saving \(title)")
        let row = element(labelStartingWith: title, in: app)
        reveal(row, in: app)
        XCTAssertTrue(row.exists, "\(title) is not listed")
    }

    @MainActor
    func testSplitTypesUpdateBalances() {
        let app = launchApp()
        createGroup(named: "Split Lab", members: ["Alex", "Sam"], in: app)

        addExpense(app, amount: "30", title: "Equal")
        addExpense(app, amount: "60", title: "Percent", split: "Percent")
        addExpense(app, amount: "90", title: "Shared", split: "Shares")
        addExpense(app, amount: "120", title: "Adjusted", split: "Adjust")
        addExpense(app, amount: "30", title: "Exact", split: "Exact")

        // alex and sam each owe 10 + 20 + 30 + 40 + 10, so you are owed 110 by each of them
        selectSegment("Balances", in: app)
        let listView = app.buttons["Show List"]
        reveal(listView, in: app)
        listView.tap()
        let alex = element(labelContaining: "Alex owes", in: app)
        reveal(alex, in: app)
        XCTAssertTrue(alex.label.contains("110.00"), "Alex should owe 110.00, got \(alex.label)")
        // the avatar beside the sentence is not read out too
        XCTAssertTrue(alex.label.hasPrefix("Alex owes"), "the row should say the name once, got \(alex.label)")
        let sam = element(labelContaining: "Sam owes", in: app)
        reveal(sam, in: app)
        XCTAssertTrue(sam.label.contains("110.00"), "Sam should owe 110.00, got \(sam.label)")
    }

    @MainActor
    func testSettleInAGroupAndUndo() {
        let app = launchApp("-uitesting", extra: ["-slowfeedback"])
        createGroup(named: "Split Lab", members: ["Alex"], in: app)
        addExpense(app, amount: "40", title: "Dinner")

        let settle = app.buttons["Settle Up"].firstMatch
        XCTAssertTrue(settle.waitForExistence(timeout: 5))
        settle.tap()

        let record = app.buttons["Record Payment"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()

        XCTAssertTrue(app.staticTexts["All settled up"].waitForExistence(timeout: 10))

        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(waitUntilHittable(undo), "the undo banner never came out from behind the closing sheet")
        undo.tap()
        XCTAssertTrue(app.staticTexts["Payment undone"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["All settled up"].exists)
    }

    /// The friend's page used to open while the contact picker was still closing, and lost its title.
    /// It didn't happen every time, so this adds the simulator's own sample contact more than once.
    @MainActor
    func testAFriendAddedFromContactsOpensWithTheirName() {
        for round in 1...3 {
            let app = launchApp()
            openTab("Friends", in: app)
            app.buttons["Add Friend"].firstMatch.tap()
            XCTAssertTrue(app.navigationBars["New Friend"].waitForExistence(timeout: 5))
            let contacts = app.buttons["Add from Contacts"].firstMatch
            XCTAssertTrue(waitUntilHittable(contacts))
            contacts.tap()
            let contact = app.cells["John Appleseed"].firstMatch
            XCTAssertTrue(contact.waitForExistence(timeout: 30), "the contact picker did not open")
            // the picker has a search field
            XCTAssertTrue(app.searchFields.firstMatch.exists)
            contact.tap()
            XCTAssertTrue(app.staticTexts["John Appleseed"].firstMatch.waitForExistence(timeout: 10))
            XCTAssertTrue(app.navigationBars["John Appleseed"].waitForExistence(timeout: 5), "no title in round \(round)")
            XCTAssertFalse(app.navigationBars["New Friend"].exists)
            snapshot(app, "friend-from-contacts-\(round)")
            app.terminate()
        }
    }

    /// Merging asks first. Two people in the same expense can't be merged, which is said once the question has gone.
    @MainActor
    func testMergingAFriendAsksFirst() {
        let app = launchApp("-sampledata")
        openTab("Friends", in: app)
        app.buttons["Add Friend"].firstMatch.tap()
        let name = app.textFields["Add by Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Hana Ito")
        app.buttons["friend.add"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Hana Ito"].waitForExistence(timeout: 10))
        goBack(in: app)

        let placeholder = element(labelStartingWith: "Hana Sato", in: app)
        reveal(placeholder, in: app)
        placeholder.tap()
        XCTAssertTrue(app.navigationBars["Hana Sato"].waitForExistence(timeout: 5))
        chooseFromMore("Merge With", in: app)

        let question = app.alerts["Merge Hana Sato?"]
        func pick(_ friend: String, answer: String) {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", friend)).firstMatch
            XCTAssertTrue(waitUntilHittable(row))
            row.tap()
            XCTAssertTrue(question.waitForExistence(timeout: 5))
            question.buttons[answer].tap()
            XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        }
        pick("Hana Ito", answer: "Cancel")
        XCTAssertTrue(app.navigationBars["Merge Hana Sato"].exists, "Cancel closed the list")

        pick("Jonas Weber", answer: "Merge into Jonas Weber")
        let refusal = app.alerts["Couldn't Merge"]
        XCTAssertTrue(refusal.waitForExistence(timeout: 5), "nothing said why they can't be merged")
        refusal.buttons["OK"].tap()

        pick("Hana Ito", answer: "Merge into Hana Ito")
        XCTAssertTrue(app.navigationBars["Hana Ito"].waitForExistence(timeout: 10), "the merge did not open who was kept")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 5))
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 5), "Hana Sato is still a friend")
    }

    /// The list of recent searches used to push the field up out of sight, so searching again meant
    /// finding out that the list could be pulled down.
    @MainActor
    func testTheSearchFieldShowsAboveRecentSearches() {
        let app = launchApp("-sampledata", extra: ["-search.recent", "(\"lunch box\")"])
        openTab("Search", in: app)
        XCTAssertTrue(app.buttons["lunch box"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntilHittable(app.searchFields.firstMatch, timeout: 5), "the search field is out of sight")
        snapshot(app, "search-with-recents")
    }

    /// With recent searches the list used to open scrolled past the large title, so Search started with a small one
    /// that came back large once a search closed.
    @MainActor
    func testTheSearchTitleIsAsLargeAsTheOtherTabs() {
        let app = launchApp("-sampledata", extra: ["-search.recent", "(\"lunch box\")"])
        let large = app.navigationBars["Groups"].staticTexts["Groups"].firstMatch
        XCTAssertTrue(large.waitForExistence(timeout: 10))
        let height = large.frame.height
        let title = app.navigationBars["Search"].staticTexts["Search"].firstMatch
        func expectLargeTitle(_ when: String, line: UInt = #line) {
            XCTAssertTrue(title.waitForExistence(timeout: 5), "no title \(when)", line: line)
            // the title grows back while the field slides down from the bar
            let settled = expectation(for: NSPredicate { _, _ in abs(title.frame.height - height) < 1 }, evaluatedWith: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed, "a small title \(when)", line: line)
        }

        openTab("Search", in: app)
        XCTAssertTrue(app.buttons["lunch box"].waitForExistence(timeout: 10))
        expectLargeTitle("at first")
        app.searchFields.firstMatch.tap()
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(waitUntilHittable(close), "the search has no close button")
        close.tap()
        expectLargeTitle("after a search")
        openTab("Groups", in: app)
        openTab("Search", in: app)
        expectLargeTitle("after another tab")
    }

    @MainActor
    func testSearchFindsExpensesAndGroups() {
        // no recent searches, whatever an earlier run left behind
        let app = launchApp("-sampledata", extra: ["-search.recent", "()"])
        openTab("Search", in: app)

        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Airbnb")
        XCTAssertTrue(element(labelStartingWith: "Airbnb in Alfama", in: app).waitForExistence(timeout: 10))

        field.clearAndType("Lisbon")
        XCTAssertTrue(app.staticTexts["Lisbon Trip"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testDeepLinkOpensAGroup() {
        let app = launchApp("-sampledata")
        openLisbonTripFromALink()
        XCTAssertTrue(app.navigationBars["Lisbon Trip"].waitForExistence(timeout: 15))
    }

    /// The link swaps one group's page for another's, which used to leave the first group's on the screen.
    @MainActor
    func testDeepLinkOpensAGroupFromAnotherGroup() {
        let app = launchApp("-sampledata")
        openGroup("Flat 4B", in: app)
        openLisbonTripFromALink()
        XCTAssertTrue(app.navigationBars["Lisbon Trip"].waitForExistence(timeout: 15), "the link left the other group open")
    }

    @MainActor
    private func openLisbonTripFromALink() {
        XCUIDevice.shared.system.open(URL(string: "splt://group/00000000-0000-4000-8000-000000000101")!)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirm = springboard.buttons["Open"]
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
    }

    @MainActor
    func testRotatesToLandscapeAndKeepsLayout() {
        let app = launchApp("-sampledata")
        defer { XCUIDevice.shared.orientation = .portrait }

        openGroup("Lisbon Trip", in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.navigationBars["Lisbon Trip"].waitForExistence(timeout: 5), "title missing in landscape")
        XCTAssertTrue(tabButton("Groups", in: app).exists, "tabs missing in landscape")
        snapshot(app, "landscape-group")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "landscape group"
        attachment.lifetime = .keepAlways
        add(attachment)

        selectSegment("Balances", in: app)
        reveal(element(labelContaining: "owes", in: app), in: app)
        snapshot(app, "landscape-balances")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.navigationBars["Lisbon Trip"].waitForExistence(timeout: 5), "title missing after rotating back")
    }
}

extension XCUIElement {
    /// Replaces the text of a search field.
    func clearAndType(_ text: String) {
        tap()
        if let current = value as? String, !current.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        typeText(text)
    }
}
