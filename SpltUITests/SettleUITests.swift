import XCTest

final class SettleUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSettlesUpWithAFriendAndUndoesIt() {
        let app = launchApp("-sampledata", extra: ["-slowfeedback"])
        openTab("Friends", in: app)
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 5))

        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Maya Chen'")).firstMatch
        reveal(row, in: app)
        row.tap()

        let settle = app.buttons["Settle Up"].firstMatch
        XCTAssertTrue(settle.waitForExistence(timeout: 5))
        settle.tap()

        // a friend with balances in several groups is asked which one to settle first
        let record = app.buttons["Record Payment"]
        if !record.waitForExistence(timeout: 3) {
            let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS ':'")).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 3))
            choice.tap()
        }
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Settle Up"].exists)
        record.tap()


        // the banner keeps the undo after the sheet closes
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(waitUntilHittable(undo), "the undo banner never came out from behind the closing sheet")
        undo.tap()
        XCTAssertTrue(app.staticTexts["Payment undone"].waitForExistence(timeout: 10))
    }

    /// Tapping a payment on a friend's page asks before undoing it, and again before restoring it.
    @MainActor
    func testTappingAPaymentOffersToUndoAndRestoreIt() {
        let app = launchApp("-sampledata")
        openTab("Friends", in: app)
        let friend = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Maya Chen'")).firstMatch
        reveal(friend, in: app)
        friend.tap()

        let settle = app.buttons["Settle Up"].firstMatch
        XCTAssertTrue(settle.waitForExistence(timeout: 5))
        settle.tap()
        let record = app.buttons["Record Payment"]
        if !record.waitForExistence(timeout: 3) {
            let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS ':'")).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 3))
            choice.tap()
        }
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        XCTAssertTrue(app.navigationBars["Settle Up"].waitForNonExistence(timeout: 15))

        let payment = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'You paid Maya' OR label BEGINSWITH 'Maya Chen paid you'")
        ).firstMatch
        reveal(payment, in: app)
        payment.tap()
        let undo = app.buttons["Undo Payment"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()

        let undone = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Undone'")).firstMatch
        XCTAssertTrue(undone.waitForExistence(timeout: 5))
        reveal(undone, in: app)
        undone.tap()
        let restore = app.buttons["Restore Payment"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        XCTAssertTrue(undone.waitForNonExistence(timeout: 5))
    }

    /// A second tap on Record Payment or on Undo must not store or reverse anything twice. Undoing
    /// one payment puts the friend's balance back exactly, so any stray payment would show here.
    @MainActor
    func testDoubleTapsRecordAndUndoOnlyOnce() {
        let app = launchApp("-sampledata", extra: ["-slowfeedback"])
        openTab("Friends", in: app)
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 5))

        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Maya Chen'")).firstMatch
        reveal(row, in: app)
        let before = row.label
        row.tap()

        let settle = app.buttons["Settle Up"].firstMatch
        XCTAssertTrue(settle.waitForExistence(timeout: 5))
        settle.tap()
        let record = app.buttons["Record Payment"]
        if !record.waitForExistence(timeout: 3) {
            let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS ':'")).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 3))
            choice.tap()
        }
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.doubleTap()

        // the sheet closes by itself and the banner keeps the undo
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(waitUntilHittable(undo), "the undo banner never came out from behind the closing sheet")
        undo.doubleTap()
        XCTAssertTrue(app.staticTexts["Payment undone"].waitForExistence(timeout: 10))

        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 5))
        reveal(row, in: app)
        XCTAssertEqual(row.label, before)
    }

    /// A friend with balances in several groups is asked which one to settle, and Cancel settles nothing.
    @MainActor
    func testChoosingAGroupOpensThatGroupsPayment() {
        let app = launchApp("-sampledata")
        openTab("Friends", in: app)
        let friend = element(labelStartingWith: "Maya Chen", in: app)
        reveal(friend, in: app)
        friend.tap()
        let settle = app.buttons["Settle Up"].firstMatch
        XCTAssertTrue(waitUntilHittable(settle))
        settle.tap()

        let question = app.alerts["Settle Up"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Settle Up"].waitForExistence(timeout: 1))

        settle.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        // Maya owes half of the rent there, and is owed in Lisbon Trip
        question.buttons["Flat 4B: owes you $600.00"].tap()
        XCTAssertTrue(app.navigationBars["Settle Up"].waitForExistence(timeout: 5), "the sheet never opened")
        XCTAssertTrue(app.staticTexts["Maya Chen pays you"].waitForExistence(timeout: 5))
        XCTAssertTrue(element(labelStartingWith: "Amount $600.00", in: app).exists)
    }

    /// Money both ways is two amounts, never one sum, and one Undo takes every payment back.
    @MainActor
    func testSettlingBothWaysShowsEachSideAndUndoesEveryPayment() {
        let app = launchApp("-sampledata", extra: ["-slowfeedback"])
        openGroup("Lisbon Trip", in: app)
        // debts between each pair, so you owe some people and others owe you
        selectSegment("Balances", in: app)
        let simplify = app.switches["Simplify Debts"].firstMatch
        reveal(simplify, in: app)
        simplify.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(simplify.value as? String, "0")
        selectSegment("Expenses", in: app)
        let settle = app.buttons["Settle Up"].firstMatch
        for _ in 0..<4 where !settle.exists { app.swipeDown() }
        XCTAssertTrue(waitUntilHittable(settle))
        settle.tap()

        // Priya and Hana owe you 51.07 and 12.70; you owe Maya, Jonas and Diego 99.93, 25.16 and 26.83
        XCTAssertTrue(app.navigationBars["Settle Up"].waitForExistence(timeout: 5))
        XCTAssertTrue(element(labelStartingWith: "You pay, $151.92", in: app).waitForExistence(timeout: 5), visibleControls(in: app))
        XCTAssertTrue(element(labelStartingWith: "You get, $63.77", in: app).exists)
        let record = app.buttons["Record 5 Payments"]
        XCTAssertTrue(waitUntilHittable(record), visibleControls(in: app))
        record.tap()

        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(waitUntilHittable(undo, timeout: 20), "the undo banner never came out from behind the closing sheet")
        XCTAssertTrue(app.staticTexts["Recorded 5 payments"].exists)
        XCTAssertFalse(settle.exists, "you still have something to settle")
        undo.tap()
        XCTAssertTrue(app.staticTexts["5 payments undone"].waitForExistence(timeout: 10))

        // every payment came back, so the sheet offers the same amounts again
        XCTAssertTrue(waitUntilHittable(settle))
        settle.tap()
        XCTAssertTrue(element(labelStartingWith: "You pay, $151.92", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(element(labelStartingWith: "You get, $63.77", in: app).exists)
        XCTAssertTrue(record.exists)
    }
}
