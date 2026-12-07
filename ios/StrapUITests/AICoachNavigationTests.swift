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

        let question = app.textFields["coach.question"]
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
        // Scope the query to the transcript and match the answer content in
        // one assertion rather than performing another full snapshot for label.
        let transcript = app.scrollViews["coach.transcript"]
        let answer = transcript.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "coach.answer", "mL/kg/min"
        )).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "Offline educational answer did not appear")
        let settings = app.buttons["coach.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Coach AI"].waitForExistence(timeout: 5))
        // Section headers are not consistently exposed as StaticText on iOS 26.
        // The actual settings control is a SwiftUI Picker, not a Button.
        let model = app.descendants(matching: .any)["coach.model"].firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 10), "AI model picker not visible in settings")
    }
}
