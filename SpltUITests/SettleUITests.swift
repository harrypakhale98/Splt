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
}
