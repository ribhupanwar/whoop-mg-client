import XCTest

final class HealthMonitorPresentationStatusUITests: XCTestCase {
    func testDesignPreviewDoesNotPresentSamplesAsQualifiedComparisons() {
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview", "--preview-health-monitor"]
        app.launch()

        let respirationStatus = app.staticTexts["health.metric.respiration.status"]
        XCTAssertTrue(respirationStatus.waitForExistence(timeout: 15))
        XCTAssertEqual(respirationStatus.label, "SAMPLE")
        let oxygenStatus = app.staticTexts["health.metric.oxygen.status"]
        XCTAssertTrue(oxygenStatus.exists)
        XCTAssertEqual(oxygenStatus.label, "SAMPLE")
        // Design-preview values never masquerade as live comparisons.
        XCTAssertFalse(app.descendants(matching: .any)["health.metrics.comparisonSummary"].exists)
        XCTAssertFalse(app.staticTexts["health.metric.respiration.range"].exists)
        XCTAssertFalse(app.staticTexts["health.metric.respiration.baseline"].exists)
        XCTAssertFalse(app.staticTexts["health.oxygen.estimatedValue"].exists)

        let card = app.buttons["health.metric.respiration.open"]
        XCTAssertTrue(card.exists)
        XCTAssertTrue(card.isHittable)
        card.tap()
        let detail = app.staticTexts["health.metric.respiration.detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(detail.label.contains("Sample cards are not your measurements."))
        let done = app.buttons["Done"]
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
    }
}
