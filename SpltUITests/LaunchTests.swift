import XCTest

final class LaunchTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSwitchesThroughTabsAndOpensSettings() {
        let app = launchApp()

        for name in ["Friends", "Groups", "Activity"] {
            tabButton(name, in: app).tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5), "\(name) title missing")
        }

        // Account is the button in the navigation bar, never a tab
        let accountTab = app.buttons.matching(NSPredicate(format: "label == 'Account' AND identifier != 'account.button'"))
        XCTAssertEqual(accountTab.count, 0)
        openAccount(in: app)

        XCTAssertTrue(app.buttons["Edit Profile"].waitForExistence(timeout: 5))
        let currencyRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Default Currency'")).firstMatch
        XCTAssertTrue(currencyRow.waitForExistence(timeout: 5))

        XCTAssertTrue(app.switches["Haptics"].waitForExistence(timeout: 5))
        app.swipeUp()
        app.swipeDown()

        XCTAssertTrue(currencyRow.waitForExistence(timeout: 5))
        currencyRow.tap()
        XCTAssertTrue(app.navigationBars["Default Currency"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testFaceIDLockIsOffByDefaultAndLeavesTheAppOpen() {
        let app = launchApp()
        openAccount(in: app)
        let toggle = app.switches["account.biometricLock"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "the Face ID toggle is missing from Account")
        XCTAssertEqual(toggle.value as? String, "0", "the lock must be off until the user turns it on")
        XCTAssertFalse(app.otherElements["lock.screen"].exists, "nothing should be locked by default")
    }

    @MainActor
    func testWelcomeTourOpensFromAccount() {
        let app = launchApp()
        openAccount(in: app)
        let tour = app.buttons["account.welcomeTour"]
        var attempts = 0
        while !tour.isHittable && attempts < 4 {
            app.swipeUp()
            attempts += 1
        }
        tour.tap()
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testRemindOpensAccountWhenNotificationsAreOff() {
        // The setting persists on the simulator, so pin it for this launch rather than assume it.
        let app = launchApp("-sampledata", extra: ["-preferences.notificationsEnabled", "NO"])
        openTab("Friends", in: app)
        // Remind is offered only for a friend who owes you
        let friend = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Maya Chen, owes you'")).firstMatch
        reveal(friend, in: app)
        friend.swipeLeft()
        app.buttons["Remind"].firstMatch.tap()
        let tomorrow = app.buttons["Tomorrow"]
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5))
        tomorrow.tap()
        let openSettings = app.buttons["Open Settings"]
        XCTAssertTrue(openSettings.waitForExistence(timeout: 5))
        openSettings.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testPlaceholderActionOpensSheet() {
        let app = launchApp()
        tabButton("Activity", in: app).tap()
        // With no group yet, Activity's empty state asks for one rather than offering an Add Expense that
        // could only ask for a group; Add Expense itself sits in the toolbar's overflow menu.
        let createGroup = app.buttons["Create Group"].firstMatch
        XCTAssertTrue(createGroup.waitForExistence(timeout: 5), "the empty Activity tab offers no action")
        createGroup.tap()
        XCTAssertTrue(app.navigationBars["New Group"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 5))
    }
}
