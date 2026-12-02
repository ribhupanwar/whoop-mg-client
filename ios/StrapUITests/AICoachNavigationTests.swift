import XCTest

final class AICoachNavigationTests: XCTestCase {
    func testCoachOpensAnswersAndShowsProviderSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()

        let open = app.buttons["nav.aiCoach"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.tap()

        let question = app.descendants(matching: .any)["coach.question"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.tap()
        question.typeText("What is VO2 max?")
        let send = app.buttons["coach.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()

        // Avoid app-wide .any queries and app.swipeDown(): on Xcode 26
        // simulators these can stall accessibility snapshots and may scroll
        // the answer offscreen. CoachKnowledge publishes the VO2 explanation
        // synchronously when Send is tapped.
        let answer = app.staticTexts.matching(identifier: "coach.answer").firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "Offline educational answer did not appear")
        XCTAssertTrue(answer.label.contains("mL/kg/min"))
        let settings = app.buttons["coach.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Coach AI"].waitForExistence(timeout: 5))
        let model = app.descendants(matching: .any)["coach.model"].firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 5))
    }
}
