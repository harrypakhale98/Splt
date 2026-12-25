import XCTest

final class GroupsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCreatesAGroupWithAMember() {
        let app = launchApp()
        openTab("Groups", in: app)
        XCTAssertTrue(app.navigationBars["Groups"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No Groups Yet"].exists)

        app.buttons["Create Group"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Group"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Create"].isEnabled)

        let name = app.textFields["Group Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Weekend Away")
        XCTAssertTrue(app.buttons["Create"].isEnabled)
        tapKeyboardDone(in: app)

        let member = app.textFields["Add by Name"]
        reveal(member, in: app)
        member.tap()
        member.typeText("Alex\n")
        XCTAssertTrue(app.staticTexts["Alex"].waitForExistence(timeout: 5))

        toolbarButton("Create", in: app).tap()

        XCTAssertTrue(app.navigationBars["Weekend Away"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["All settled up"].exists)
        XCTAssertFalse(app.buttons["Settle Up"].exists)

        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Groups"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Weekend Away"].exists)
        XCTAssertTrue(app.staticTexts["Settled up"].exists)
    }

    /// Typed work in New Group is only thrown away after being asked about, and Create still opens the group.
    @MainActor
    func testANewGroupAsksBeforeThrowingAwayWhatWasTyped() {
        let app = launchApp()
        openTab("Groups", in: app)
        app.buttons["Create Group"].firstMatch.tap()
        let name = app.textFields["Group Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))

        // nothing typed: Cancel just closes it
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Group"].waitForNonExistence(timeout: 5))

        app.buttons["Create Group"].firstMatch.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Weekend Away")
        tapKeyboardDone(in: app)
        app.navigationBars["New Group"].swipeDown(velocity: .fast)
        XCTAssertTrue(app.navigationBars["New Group"].waitForExistence(timeout: 3))
        XCTAssertEqual(name.value as? String, "Weekend Away")

        app.buttons["Cancel"].firstMatch.tap()
        let discard = app.buttons["Discard Changes"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(app.navigationBars["New Group"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No Groups Yet"].waitForExistence(timeout: 5))
    }

    /// The group is joined before this shows, so it never offers to cancel.
    @MainActor
    func testWhichOneAreYouOffersNotNowInsteadOfCancel() {
        let app = launchApp("-sampledata", extra: ["-samplejoin", "-samplejoineveryone"])
        XCTAssertTrue(app.navigationBars["Which One Are You?"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["You've already joined. To choose later, open the invite again."].exists)
        XCTAssertFalse(app.buttons["Cancel"].exists)
        app.buttons["Not Now"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Which One Are You?"].waitForNonExistence(timeout: 5))
    }

    /// A screen opened from a group's own Activity leads on to others, and Back retraces every step.
    @MainActor
    func testLinksOpenedFromGroupActivityStackOnTop() {
        let app = launchApp("-sampledata")
        openGroup("Lisbon Trip", in: app)
        // a payment of yours, whose row opens the friend
        app.buttons["Settle Up"].firstMatch.tap()
        let record = app.buttons["Record Payment"].firstMatch
        XCTAssertTrue(waitUntilHittable(record))
        record.tap()
        XCTAssertTrue(app.navigationBars["Settle Up"].waitForNonExistence(timeout: 15))

        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(waitUntilHittable(more))
        more.tap()
        let activity = app.buttons["Activity"].firstMatch
        XCTAssertTrue(waitUntilHittable(activity))
        activity.tap()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 5))

        let payment = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'You paid Maya Chen'")).firstMatch
        XCTAssertTrue(waitUntilHittable(payment))
        payment.tap()
        XCTAssertTrue(app.navigationBars["Maya Chen"].waitForExistence(timeout: 5))
        let otherGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Flat 4B'")).firstMatch
        reveal(otherGroup, in: app)
        otherGroup.tap()
        XCTAssertTrue(app.navigationBars["Flat 4B"].waitForExistence(timeout: 5), "the group opened out of sight")

        for screen in ["Maya Chen", "Activity", "Lisbon Trip"] {
            goBack(in: app)
            XCTAssertTrue(app.navigationBars[screen].waitForExistence(timeout: 5), "Back did not lead to \(screen)")
        }
    }

    /// The row that says what is left used to be twice the height of its neighbors, with a gap under the words.
    @MainActor
    func testWhatIsLeftToAssignIsAsTallAsTheRowUnderIt() {
        let app = launchApp("-sampledata")
        openGroup("Lisbon Trip", in: app)
        chooseFromMore("Group Settings", in: app)
        let defaultSplit = element(labelStartingWith: "Default Split", in: app)
        reveal(defaultSplit, in: app)
        defaultSplit.tap()
        let percent = app.segmentedControls["split-method"].buttons["Percent"]
        XCTAssertTrue(percent.waitForExistence(timeout: 5), visibleControls(in: app))
        percent.tap()

        func cell(_ label: String) -> XCUIElement {
            app.cells.containing(NSPredicate(format: "label == %@", label)).firstMatch
        }
        let left = cell("100% left to assign")
        XCTAssertTrue(left.waitForExistence(timeout: 5), "VoiceOver isn't told what is left")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        XCTAssertLessThan(left.frame.height, cell("Hana Sato").frame.height * 1.3)
    }
}
