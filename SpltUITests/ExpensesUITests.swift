import XCTest

final class ExpensesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launchInGroup(named name: String, member: String) -> XCUIApplication {
        let app = launchApp()
        createGroup(named: name, members: [member], in: app)
        return app
    }

    @MainActor
    private func field(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func testReceiptChipOffersScanAndPhoto() {
        let app = launchInGroup(named: "Road Trip", member: "Alex")

        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))

        let receipt = field("chip-receipt", in: app)
        XCTAssertTrue(receipt.waitForExistence(timeout: 5))
        // under the split, below the number pad on a short screen
        reveal(receipt, in: app)
        receipt.tap()
        XCTAssertTrue(app.buttons["Scan Receipt"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Choose Receipt Photo"].exists)
    }

    @MainActor
    func testEditPeopleTakesSomeoneOutAndTheChipAddsThemBack() {
        let app = launchInGroup(named: "Road Trip", member: "Alex")

        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))
        typeAmount("40", in: app)

        let edit = field("split-edit-people", in: app)
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        reveal(edit, in: app)
        edit.tap()
        XCTAssertTrue(app.navigationBars["People"].waitForExistence(timeout: 5))
        let alex = app.switches["Alex"]
        XCTAssertTrue(alex.waitForExistence(timeout: 5), visibleControls(in: app))
        // the row's middle is its name; the switch itself sits at the trailing edge
        let knob = alex.switches.firstMatch
        if knob.exists { knob.tap() } else { alex.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertEqual(alex.value as? String, "0", "Alex should be out of the split")
        app.navigationBars["People"].buttons["Done"].tap()

        let addBack = app.buttons["Add Alex"]
        XCTAssertTrue(addBack.waitForExistence(timeout: 5), "Alex should be offered back under the bar: " + visibleControls(in: app))
        reveal(addBack, in: app)
        addBack.tap()
        XCTAssertTrue(addBack.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testAddsAnExpenseAndOpensItsDetail() {
        let app = launchInGroup(named: "Road Trip", member: "Alex")

        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))

        let save = field("expense-save", in: app)
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "Save stays off until there is an amount and a title")

        typeAmount("42", in: app)

        let title = field("expense-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Gas")
        title.typeText("\n")
        XCTAssertTrue(save.isEnabled)

        save.tap()
        XCTAssertTrue(app.navigationBars["Road Trip"].waitForExistence(timeout: 10))

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gas'")).firstMatch
        reveal(row, in: app)
        row.tap()

        XCTAssertTrue(app.navigationBars["Gas"].waitForExistence(timeout: 5))
        let share = app.otherElements.matching(NSPredicate(format: "label CONTAINS 'owes'")).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5) || app.staticTexts["Alex"].exists)
        XCTAssertTrue(app.buttons["Edit"].exists)
    }

    @MainActor
    func testADoubleTapOnSaveAddsOneExpense() {
        let app = launchInGroup(named: "Road Trip", member: "Alex")

        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))
        typeAmount("42", in: app)
        let title = field("expense-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Gas")
        title.typeText("\n")

        field("expense-save", in: app).doubleTap()
        XCTAssertTrue(app.navigationBars["Road Trip"].waitForExistence(timeout: 10))
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gas'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
    }

    @MainActor
    func testTheAddFormCanMoveToAnotherGroup() {
        let app = launchApp("-sampledata")
        openTab("Groups", in: app)
        let group = element(labelStartingWith: "Lisbon Trip", in: app)
        reveal(group, in: app)
        group.tap()
        XCTAssertTrue(app.buttons["Add Expense"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))

        let picker = field("expense-group", in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let other = app.buttons["Flat 4B"].firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 5), visibleControls(in: app))
        other.tap()
        XCTAssertTrue(element(labelContaining: "Flat 4B", in: app).waitForExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, "Flat 4B")
    }

    @MainActor
    func testDescribeItFillsTheForm() {
        let app = launchInGroup(named: "Lunch Crew", member: "Alex")

        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))

        // the title doubles as "Describe it": leaving the field fills in the rest
        let title = field("expense-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Pizza 30 with Alex, I paid")
        title.typeText("\n")

        let amount = field("expense-amount", in: app)
        // the value is read with its currency, such as $30.00
        let filled = NSPredicate(format: "value CONTAINS '30.00'")
        expectation(for: filled, evaluatedWith: amount)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(field("expense-save", in: app).isEnabled)
    }
}

extension XCTestCase {
    /// Types an amount on the form's built-in number pad.
    @MainActor
    func typeAmount(_ amount: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        for character in amount {
            let identifier = character == "." ? "key-decimal" : "key-\(character)"
            let key = app.buttons[identifier]
            XCTAssertTrue(key.waitForExistence(timeout: 5), "number pad key \(character) missing", file: file, line: line)
            key.tap()
        }
    }
}
