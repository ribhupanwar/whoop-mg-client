import XCTest

final class AICoachNavigationTests: XCTestCase {
    func testCoachOpensAnswersAndShowsProviderSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        // Unit tests and UI tests share a simulator. A queued Core Location or
        // notification permission prompt can consume the first navigation tap
        // even when XCTest's default interruption handler dismisses it.
        var handledPermissions = 0
        let monitor = addUIInterruptionMonitor(withDescription: "STRAP startup permissions") { alert in
            guard Self.dismissStartupPermission(alert) else { return false }
            handledPermissions += 1
            return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        app.launch()

        // Resolve already-present prompts before sending the navigation event.
        // Handle only the two known STRAP system permissions, not app alerts.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<2 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 1),
                  Self.dismissStartupPermission(alert) else { break }
        }

        let open = app.buttons["nav.aiCoach"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        let permissionCountBeforeTap = handledPermissions
        open.tap()

        let question = app.textFields["coach.question"]
        var coachOpened = question.waitForExistence(timeout: 5)
        if !coachOpened && handledPermissions > permissionCountBeforeTap {
            // Retry once only if a recognized OS interruption was actually
            // handled during this tap. An ordinary navigation failure still fails.
            XCTAssertTrue(open.exists && open.isHittable, "Coach button unavailable after system permission dismissal")
            open.tap()
            coachOpened = question.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(coachOpened, "Coach composer did not open after tapping the Coach button")
        let brief = app.scrollViews["coach.transcript"].staticTexts["coach.dailyBrief.headline"]
        XCTAssertTrue(brief.waitForExistence(timeout: 5), "Local daily brief not visible")
        XCTAssertTrue(brief.label.contains("Design preview"), "Preview must not imply real personal measurements")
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

    private static func dismissStartupPermission(_ alert: XCUIElement) -> Bool {
        // SpringBoard may expose the permission title on the alert or a child.
        let text = ([alert.label] + alert.staticTexts.allElementsBoundByIndex.map(\.label))
            .joined(separator: " ").lowercased()
        guard text.contains("strap") else { return false }
        let action: XCUIElement
        if text.contains("use your location") {
            action = alert.buttons.matching(NSPredicate(
                format: "label == %@ OR label == %@", "Don’t Allow", "Don't Allow"
            )).firstMatch
        } else if text.contains("send you notifications") {
            action = alert.buttons["Allow"]
        } else {
            return false
        }
        guard action.exists else { return false }
        action.tap()
        return true
    }
}
