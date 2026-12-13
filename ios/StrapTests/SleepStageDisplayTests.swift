import XCTest
@testable import Strap

final class SleepStageDisplayTests: XCTestCase {
    func testIndependentHalfMinuteRoundingDoesNotCreateExtraDisplayedMinute() {
        let stages: [SleepStage: Double] = [
            .wake: 37.5, .light: 167.0, .deep: 55.0, .rem: 140.0
        ]
        let display = SleepStageDisplay.rounded(stageMinutes: stages, windowMinutes: 399.5)
        XCTAssertEqual(display.stages.values.reduce(0, +) + display.unclassified, display.window)
        XCTAssertEqual(display.restorative, (display.stages[.deep] ?? 0) + (display.stages[.rem] ?? 0))
    }

    func testWholeMinuteStagesAndMissingCoverageRemainVisible() {
        let stages: [SleepStage: Double] = [
            .wake: 15, .light: 120, .deep: 60, .rem: 75
        ]
        let display = SleepStageDisplay.rounded(stageMinutes: stages, windowMinutes: 300)
        XCTAssertEqual(display.window, 300)
        XCTAssertEqual(display.unclassified, 30)
        XCTAssertEqual(display.stages[.wake], 15)
        XCTAssertEqual(display.restorative, 135)
        XCTAssertEqual(display.duration(display.window), "5:00")
        XCTAssertEqual(display.duration(display.restorative), "2:15")
    }

    func testNoDataDoesNotInventSleepStages() {
        let display = SleepStageDisplay.rounded(stageMinutes: [:], windowMinutes: 0)
        XCTAssertEqual(display.window, 0)
        XCTAssertEqual(display.restorative, 0)
        XCTAssertTrue(display.stages.values.allSatisfy { $0 == 0 })
    }

    func testWhoopScreenshotFixtureFidelity() {
        // Exact numbers from verified WHOOP 5.0/MG sleep screenshot
        let stages: [SleepStage: Double] = [
            .wake: 47.0,   // 0:47 (9%)
            .light: 206.0, // 3:26 (40%)
            .deep: 132.0,  // 2:12 (25%)
            .rem: 136.0    // 2:16 (26%)
        ]
        let display = SleepStageDisplay.rounded(stageMinutes: stages, windowMinutes: 521.0)
        XCTAssertEqual(display.window, 521)
        XCTAssertEqual(display.unclassified, 0)
        XCTAssertEqual(display.duration(display.window), "8:41")
        XCTAssertEqual(display.duration(display.stages[.wake] ?? 0), "0:47")
        XCTAssertEqual(display.duration(display.stages[.light] ?? 0), "3:26")
        XCTAssertEqual(display.duration(display.stages[.deep] ?? 0), "2:12")
        XCTAssertEqual(display.duration(display.stages[.rem] ?? 0), "2:16")
        XCTAssertEqual(display.restorative, 268) // 132 + 136
        XCTAssertEqual(display.duration(display.restorative), "4:28")
    }

    func testSubHalfMinuteBoundaryRemainderDoesNotInflateIntoOneMinuteUnclassified() {
        // 400.75 min window with 15 s (0.25 min) missing at a boundary and
        // 400.50 min classified stages must not round 15 s up to 0:01 UNCLASSIFIED.
        let stages: [SleepStage: Double] = [
            .wake: 45.10, .light: 200.10, .deep: 90.15, .rem: 65.15
        ]
        let display = SleepStageDisplay.rounded(stageMinutes: stages, windowMinutes: 400.75)
        XCTAssertEqual(display.window, 401)
        XCTAssertEqual(display.stages.values.reduce(0, +) + display.unclassified, display.window)
        XCTAssertEqual(display.unclassified, 0)
    }

    func testGenuineThirtySecondOrLargerGapStillAppearsAsUnclassified() {
        let stages: [SleepStage: Double] = [
            .wake: 45.0, .light: 200.0, .deep: 90.0, .rem: 65.0
        ]
        let halfMin = SleepStageDisplay.rounded(stageMinutes: stages, windowMinutes: 400.5)
        XCTAssertEqual(halfMin.window, 401)
        XCTAssertEqual(halfMin.unclassified, 1)

        let oneMin = SleepStageDisplay.rounded(stageMinutes: stages, windowMinutes: 401.0)
        XCTAssertEqual(oneMin.window, 401)
        XCTAssertEqual(oneMin.unclassified, 1)
    }

    func testCompleteNonAlignedSessionSuppressesFloatingPointUnclassifiedDrift() {
        let start = 1_795_288_513
        let staging = SleepStaging(
            segments: [
                SleepStageSegment(startUnix: start, endUnix: start + 12_017, stage: .light),
                SleepStageSegment(startUnix: start + 12_017, endUnix: start + 17_291, stage: .deep),
                SleepStageSegment(startUnix: start + 17_291, endUnix: start + 22_853, stage: .rem),
                SleepStageSegment(startUnix: start + 22_853, endUnix: start + 25_655, stage: .wake)
            ],
            deepMinutes: 5274.0 / 60,
            lightMinutes: 12017.0 / 60,
            remMinutes: 5562.0 / 60,
            wakeMinutes: 2802.0 / 60,
            epochs: 856,
            hrCoverage: 1.0,
            reason: nil
        )
        let session = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: start,
            startUnix: start,
            endUnix: start + 25_655,
            staging: staging,
            heartRate: [],
            movementBouts: 0,
            isEdited: false
        )
        XCTAssertTrue(session.isComplete)
        XCTAssertEqual(session.unclassifiedHours, 0)
        let display = SleepStageDisplay.rounded(
            stageMinutes: [
                .wake: staging.wakeMinutes,
                .light: staging.lightMinutes,
                .deep: staging.deepMinutes,
                .rem: staging.remMinutes
            ],
            windowMinutes: session.timeInBedHours * 60
        )
        XCTAssertEqual(display.unclassified, 0)
    }
}
