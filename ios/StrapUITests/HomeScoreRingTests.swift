import XCTest

final class HomeScoreRingTests: XCTestCase {
    func testHomeKeepsScoresVisibleWhenHeroScrollsOffscreen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 15))

        let compactSleep = app.descendants(matching: .any)["home.compact.sleep"].firstMatch
        XCTAssertFalse(compactSleep.exists)
        capture("Home expanded scores", in: app)

        let scrollingContent = app.scrollViews.firstMatch
        XCTAssertTrue(scrollingContent.exists)
        for _ in 0..<3 where !compactSleep.exists { scrollingContent.swipeUp() }
        XCTAssertTrue(compactSleep.waitForExistence(timeout: 5))
        // Owner reference shows a persistent first row above the mini scores.
        // Keep all three controls reachable instead of hiding them on scroll.
        let profile = app.buttons["Profile"]
        let date = app.staticTexts["home.today"]
        let device = app.buttons["home.deviceSettings"]
        for control in [profile, date, device] {
            XCTAssertTrue(control.exists)
            XCTAssertTrue(control.isHittable)
            XCTAssertLessThanOrEqual(control.frame.maxY, compactSleep.frame.minY + 1)
        }
        capture("Home compact scores", in: app)

        for _ in 0..<4 where compactSleep.exists { scrollingContent.swipeDown() }
        XCTAssertTrue(compactSleep.waitForNonExistence(timeout: 5))
    }

    func testTonightSleepOpensPlannerWithWeeklySchedule() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 15))

        let editAlarm = app.buttons["home.sleepPlanner"]
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 where !editAlarm.isHittable { scroll.swipeUp() }
        XCTAssertTrue(editAlarm.isHittable)
        let homeBedtime = app.staticTexts["home.bedtime"]
        XCTAssertTrue(homeBedtime.exists)
        let bedtime = homeBedtime.label
        editAlarm.tap()
        XCTAssertTrue(app.navigationBars["Sleep Planner"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["alarm.wakeTime"].exists)
        XCTAssertEqual(app.staticTexts["planner.bedtime"].label, bedtime)
    }

    func testActivitiesCanScrollClearOfFloatingNavigation() {
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()

        let home = app.buttons["tab.home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        let run = app.staticTexts["RUN"].firstMatch
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<6 where !run.isHittable || run.frame.maxY >= home.frame.minY {
            scroll.swipeUp()
        }
        XCTAssertTrue(run.isHittable)
        XCTAssertLessThan(run.frame.maxY, home.frame.minY)
        capture("Home activities above floating navigation", in: app)
    }

    func testDeviceSettingsShowsStatusAndBroadcastControl() {
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()

        let device = app.buttons["home.deviceSettings"]
        XCTAssertTrue(device.waitForExistence(timeout: 15))
        XCTAssertTrue(device.isHittable)
        device.tap()
        let title = app.staticTexts["deviceSettings.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let close = app.buttons["deviceSettings.close"]
        let info = app.buttons["deviceSettings.info"]
        XCTAssertTrue(close.isHittable)
        XCTAssertTrue(info.isHittable)
        XCTAssertGreaterThanOrEqual(close.frame.width, 44)
        XCTAssertGreaterThanOrEqual(close.frame.height, 44)
        XCTAssertGreaterThanOrEqual(info.frame.width, 44)
        XCTAssertGreaterThanOrEqual(info.frame.height, 44)
        XCTAssertEqual(close.frame.midY, info.frame.midY, accuracy: 1)
        XCTAssertLessThan(close.frame.maxX, title.frame.midX)
        XCTAssertGreaterThan(info.frame.minX, title.frame.midX)
        XCTAssertFalse(app.buttons["Done"].exists)
        XCTAssertTrue(app.buttons["STATUS"].waitForExistence(timeout: 5))
        capture("Device settings status", in: app)
        info.tap()
        XCTAssertTrue(app.navigationBars["DEVICE INFORMATION"].waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        close.tap()
        XCTAssertTrue(device.waitForExistence(timeout: 8))
    }

    func testRefreshIndicatorIsHiddenOnHomeAtRest() {
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()

        XCTAssertTrue(app.staticTexts["home.today"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.descendants(matching: .any)["home.history.refresh"].firstMatch.exists)
    }

    func testRefreshStaysBelowTodayAndCompactScoreHeader() {
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview", "--preview-home-refresh"]
        app.launch()

        let today = app.staticTexts["home.today"]
        let refresh = app.descendants(matching: .any)["home.history.refresh"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 15))
        XCTAssertTrue(refresh.exists)
        XCTAssertGreaterThan(refresh.frame.minY, today.frame.maxY)

        let compact = app.descendants(matching: .any)["home.compact.sleep"].firstMatch
        for _ in 0..<3 where !compact.exists { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(compact.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(refresh.frame.minY, compact.frame.maxY)
        capture("Home compact header with refresh below scores", in: app)
    }

    func testRefreshIndicatorAccessibilityAndBranding() {
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview", "--preview-home-refresh"]
        app.launch()

        let refresh = app.descendants(matching: .any)["home.history.refresh"].firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 15))
        XCTAssertEqual(refresh.label, "Syncing band history")
    }

    func testHomePastJournalDayOpensThatDateInsteadOfToday() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()

        let home = app.buttons["tab.home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        let scroll = app.scrollViews.firstMatch
        let datedButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "journal.day."))
        let first = datedButtons.firstMatch
        for _ in 0..<10 where !first.isHittable || first.frame.maxY >= home.frame.minY {
            if first.exists && !first.frame.isEmpty && first.frame.maxY < scroll.frame.minY {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        let days = datedButtons.allElementsBoundByIndex.sorted { $0.identifier < $1.identifier }
        XCTAssertEqual(days.count, 7)
        guard let today = days.last, let past = days.first else { return XCTFail("Journal day links unavailable.") }
        XCTAssertNotEqual(past.identifier, today.identifier)
        XCTAssertNotEqual(past.label, today.label)
        XCTAssertTrue(past.isHittable)
        XCTAssertLessThan(past.frame.maxY, home.frame.minY, "The past-day control must clear floating navigation.")
        let expectedDayLabel = past.label
        past.tap()
        let journalDate = app.staticTexts["journal.date"]
        XCTAssertTrue(journalDate.waitForExistence(timeout: 5))
        XCTAssertEqual(journalDate.label, expectedDayLabel)
        XCTAssertTrue(app.buttons["Customize"].exists, "A real archive editor must be reachable for the selected day.")
        // Navigation-only: deliberately do not save or mutate the journal.
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
