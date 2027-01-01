import XCTest

final class HealthspanNavigationTests: XCTestCase {
    func testHealthspanOpensAndCanReturnFromPreviousWeek() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()

        let health = app.buttons["tab.health"]
        XCTAssertTrue(health.waitForExistence(timeout: 15))
        health.tap()
        let open = app.buttons["healthspan.open"]
        if !open.isHittable { app.swipeUp() }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let previous = app.buttons["Previous week"]
        let next = app.buttons["Next week"]
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        let orb = app.descendants(matching: .any)["healthspan.orb"].firstMatch
        XCTAssertTrue(orb.waitForExistence(timeout: 5))
        XCTAssertTrue(orb.label.contains("Fitness age"))
        XCTAssertFalse(next.isEnabled)
        previous.tap()
        XCTAssertTrue(next.isEnabled)
        next.tap()
        XCTAssertFalse(next.isEnabled)
        app.buttons["About Healthspan"].tap()
        XCTAssertTrue(app.alerts["About Healthspan"].waitForExistence(timeout: 5))
    }

    func testConfirmedProfileWithNoWorkoutShowsExactBlocker() {
        let app = openHealthspan(fixture: "--healthspan-test-no-workout")
        let blocker = app.staticTexts["healthspan.fitnessAgeStatus"]
        XCTAssertTrue(blocker.waitForExistence(timeout: 8))
        let expected = NSPredicate(format: "label BEGINSWITH %@", "No detected or live workout of at least 10 minutes")
        let matched = XCTNSPredicateExpectation(predicate: expected, object: blocker)
        XCTAssertEqual(XCTWaiter.wait(for: [matched], timeout: 8), .completed)
        XCTAssertEqual(app.descendants(matching: .any)["healthspan.orb"].firstMatch.label,
                       "Fitness age needs more data")
    }

    func testSameProfileAndMeasuredWorkoutShowsCalculatedAge() {
        let app = openHealthspan(fixture: "--healthspan-test-ready")
        let orb = app.descendants(matching: .any)["healthspan.orb"].firstMatch
        XCTAssertTrue(orb.waitForExistence(timeout: 8))
        let expected = NSPredicate(format: "label BEGINSWITH %@", "Fitness age 33.0 years.")
        let matched = XCTNSPredicateExpectation(predicate: expected, object: orb)
        XCTAssertEqual(XCTWaiter.wait(for: [matched], timeout: 8), .completed)
    }

    private func openHealthspan(fixture: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview", fixture, "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US"]
        app.launch()
        let health = app.buttons["tab.health"]
        XCTAssertTrue(health.waitForExistence(timeout: 15))
        health.tap()
        let open = app.buttons["healthspan.open"]
        if !open.isHittable { app.swipeUp() }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        return app
    }
}
