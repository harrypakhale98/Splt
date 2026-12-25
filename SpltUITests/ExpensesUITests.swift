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

    /// On iOS 26.0 Save slid down behind the keyboard's Done row after a paste, where a tap did nothing. Now only
    /// Done shows while the title is typed in.
    @MainActor
    func testSaveStepsAsideForTheKeyboard() {
        let app = launchInGroup(named: "Road Trip", member: "Alex")

        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))
        let save = field("expense-save", in: app)
        XCTAssertTrue(save.waitForExistence(timeout: 5), "the number pad keeps Save under it")
        typeAmount("42", in: app)

        let title = field("expense-title", in: app)
        title.tap()
        title.typeText("Gas")
        XCTAssertTrue(save.waitForNonExistence(timeout: 5), "Save showed over the keyboard")

        app.toolbars.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(waitUntilHittable(save), "Save did not come back")
        save.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForNonExistence(timeout: 10))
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

    /// The question about a duplicate is an alert, and the form can only close once it has gone.
    @MainActor
    func testSaveAnywayAddsTheDuplicateOnceAndClosesTheForm() {
        let app = launchApp("-sampledata")
        openGroup("Flat 4B", in: app)
        app.buttons["Add Expense"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))
        typeAmount("42", in: app)
        let title = field("expense-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Gas\n")
        field("expense-save", in: app).tap()

        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gas'"))
        XCTAssertTrue(app.navigationBars["New Expense"].waitForNonExistence(timeout: 10))
        reveal(rows.firstMatch, in: app)
        XCTAssertEqual(rows.count, 1)

        rows.firstMatch.tap()
        chooseFromMore("Duplicate", in: app)
        XCTAssertTrue(app.navigationBars["New Expense"].waitForExistence(timeout: 5))
        let save = field("expense-save", in: app)
        XCTAssertTrue(waitUntilHittable(save))
        save.tap()
        let question = app.alerts["Possible Duplicate"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["New Expense"].exists, "Cancel closed the form")

        save.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Save Anyway"].tap()
        XCTAssertTrue(app.navigationBars["New Expense"].waitForNonExistence(timeout: 10), "the form stayed open")
        XCTAssertFalse(app.alerts.firstMatch.exists)

        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Flat 4B"].waitForExistence(timeout: 5))
        reveal(rows.firstMatch, in: app)
        XCTAssertEqual(rows.count, 2)
    }

    @MainActor
    func testDeletingAnExpenseAsksFirst() {
        let app = launchApp("-sampledata")
        openGroup("Lisbon Trip", in: app)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fado night'")).firstMatch
        reveal(row, in: app)
        row.tap()
        XCTAssertTrue(app.navigationBars["Fado night"].waitForExistence(timeout: 5))

        chooseFromMore("Delete", in: app)
        let question = app.alerts["Delete Expense?"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Edit"].exists, "Cancel deleted the expense")

        chooseFromMore("Delete", in: app)
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Delete Expense"].tap()
        XCTAssertTrue(app.staticTexts["Expense deleted"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)

        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Lisbon Trip"].waitForExistence(timeout: 5))
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "the expense is still listed")
        chooseFromMore("Activity", in: app)
        let deleted = app.buttons.matching(NSPredicate(format: "label CONTAINS 'deleted Fado night'"))
        XCTAssertTrue(deleted.firstMatch.waitForExistence(timeout: 5), visibleControls(in: app))
        XCTAssertEqual(deleted.count, 1)
    }

    /// Adds a recurring expense called Internet to a sample group and returns its row.
    @MainActor
    private func addRecurringInternet(in app: XCUIApplication) -> XCUIElement {
        openGroup("Flat 4B", in: app)
        chooseFromMore("Recurring Expenses", in: app)
        let add = app.buttons["Add Recurring Expense"].firstMatch
        XCTAssertTrue(waitUntilHittable(add))
        add.tap()
        typeAmount("40", in: app)
        let title = field("expense-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Internet\n")
        field("expense-save", in: app).tap()

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Internet'")).firstMatch
        XCTAssertTrue(waitUntilHittable(row))
        return row
    }

    @MainActor
    func testARecurringRowOpensFromItsBlankMiddle() {
        let app = launchApp("-sampledata")
        let row = addRecurringInternet(in: app)
        // past the end of the short title and before the amount, where nothing is drawn
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Edit Recurring Expense"].waitForExistence(timeout: 5), "the tap did nothing")
    }

    /// The form's promise: with the number pad up, the whole split bar still shows above it.
    @MainActor
    func testTheNumberPadLeavesTheSplitBarInView() {
        let app = launchApp("-sampledata")
        openGroup("Lisbon Trip", in: app)
        app.buttons["Add Expense"].firstMatch.tap()
        let key = app.buttons["key-1"]
        XCTAssertTrue(waitUntilHittable(key))
        let bar = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Split bar'")).firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        // the pad and the sheet finish rising before the frames are compared
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        XCTAssertGreaterThan(bar.frame.height, 40)
        XCTAssertLessThanOrEqual(bar.frame.maxY, key.frame.minY, "the pad covers the split bar")
    }

    @MainActor
    func testDeletingARecurringExpenseAsksFirst() {
        let app = launchApp("-sampledata")
        let row = addRecurringInternet(in: app)
        let question = app.alerts["Delete Recurring Expense?"]
        for answer in ["Cancel", "Delete Recurring Expense"] {
            row.press(forDuration: 1.2)
            let delete = app.buttons["Delete"].firstMatch
            XCTAssertTrue(waitUntilHittable(delete))
            delete.tap()
            XCTAssertTrue(question.waitForExistence(timeout: 5))
            question.buttons[answer].tap()
            XCTAssertTrue(question.waitForNonExistence(timeout: 5))
            if answer == "Cancel" { XCTAssertTrue(waitUntilHittable(row), "Cancel deleted it") }
        }
        XCTAssertTrue(app.staticTexts["No Recurring Expenses"].waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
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

    /// The question opens from a row's menu, and Cancel leaves the comment where it was.
    @MainActor
    func testDeletingACommentAsksFirst() {
        let app = launchApp("-sampledata")
        openGroup("Lisbon Trip", in: app)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'paid'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        reveal(row, in: app)
        row.tap()
        let comment = app.textFields["Add a comment"].firstMatch
        reveal(comment, in: app)
        comment.tap()
        comment.typeText("Wrong expense")
        app.buttons["Send comment"].tap()
        let posted = app.staticTexts["Wrong expense"]
        XCTAssertTrue(posted.waitForExistence(timeout: 5))
        tapKeyboardDone(in: app)

        let question = app.alerts["Delete Comment?"]
        func ask() {
            reveal(posted, in: app)
            posted.press(forDuration: 1.2)
            let delete = app.buttons["Delete"].firstMatch
            XCTAssertTrue(waitUntilHittable(delete), visibleControls(in: app))
            delete.tap()
            XCTAssertTrue(question.waitForExistence(timeout: 5), "nothing asked before deleting the comment")
        }
        ask()
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(posted.exists, "Cancel deleted the comment")
        ask()
        question.buttons["Delete Comment"].tap()
        XCTAssertTrue(posted.waitForNonExistence(timeout: 5), "the comment is still there")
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
