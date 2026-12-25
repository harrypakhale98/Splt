import XCTest

final class FriendsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Cancel, a swipe and a link used to drop what was typed without a word.
    @MainActor
    func testEditingAFriendKeepsWhatIsTypedUntilYouSayOtherwise() {
        let app = launchApp("-sampledata")
        openHana(in: app)
        chooseFromMore("Edit", in: app)
        let form = app.navigationBars["Edit Friend"]
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        // nothing typed yet, so Cancel only closes it
        form.buttons["Cancel"].tap()
        XCTAssertTrue(form.waitForNonExistence(timeout: 5), "Cancel asked although nothing changed")

        chooseFromMore("Edit", in: app)
        let contact = app.textFields["editFriend.contact"]
        XCTAssertTrue(waitUntilHittable(contact))
        contact.tap()
        contact.typeText("hana@example.com")

        XCUIDevice.shared.system.open(URL(string: "splt://group/00000000-0000-4000-8000-000000000101")!)
        let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        XCTAssertFalse(app.navigationBars["Lisbon Trip"].waitForExistence(timeout: 3), "the link closed the form")
        XCTAssertEqual(contact.value as? String, "hana@example.com", "what was typed is gone")

        form.buttons["Cancel"].tap()
        let discard = app.buttons["Discard Changes"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Cancel threw the typing away without asking")
        discard.tap()
        XCTAssertTrue(form.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Lisbon Trip"].waitForExistence(timeout: 10), "the link that waited never opened")
    }

    @MainActor
    func testDeletingAFriendAsksFirst() {
        let app = launchApp("-sampledata")
        openTab("Friends", in: app)
        app.buttons["Add Friend"].firstMatch.tap()
        let name = app.textFields["Add by Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Zed Quinn")
        app.buttons["friend.add"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Zed Quinn"].waitForExistence(timeout: 10))

        chooseFromMore("Delete Friend", in: app)
        let question = app.alerts["Delete Zed?"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Delete Friend"].tap()
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 10), "the deleted friend's page stayed open")
        XCTAssertFalse(element(labelStartingWith: "Zed Quinn", in: app).exists)
    }

    @MainActor
    private func openHana(in app: XCUIApplication) {
        openTab("Friends", in: app)
        let hana = element(labelStartingWith: "Hana Sato", in: app)
        reveal(hana, in: app)
        hana.tap()
        XCTAssertTrue(app.navigationBars["Hana Sato"].waitForExistence(timeout: 10))
    }
}
