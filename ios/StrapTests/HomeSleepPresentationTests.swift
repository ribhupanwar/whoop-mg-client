import XCTest
@testable import Strap

final class HomeSleepPresentationTests: XCTestCase {
    func testOngoingSleepWinsOverGenericPendingWakeNotice() {
        XCTAssertEqual(presentation(.detected, wakePending: true), .detected)
    }

    func testProvisionalWakeKeepsPendingPresentationWithoutFinalizingSleep() {
        XCTAssertEqual(presentation(.provisionalWake, wakePending: true), .wakePending)
        XCTAssertEqual(presentation(.processing, wakePending: true), .wakePending)
    }

    func testOnsetAndCompletedStatesUseTheirExistingEvidence() {
        XCTAssertEqual(presentation(.idle, wakePending: false, onsetPending: true), .onsetPending)
        XCTAssertEqual(presentation(.completed, wakePending: false), .none)
        XCTAssertEqual(presentation(.detected, wakePending: false), .none)
    }

    func testPastDaysAndDesignPreviewCannotOfferALiveEndSleepAction() {
        for phase in [SleepLifecyclePhase.detected, .provisionalWake, .processing] {
            XCTAssertEqual(HomeSleepPresentation.resolve(isCurrentDay: false, isPreview: false,
                phase: phase, wakePending: true, onsetPending: true), .none)
            XCTAssertEqual(HomeSleepPresentation.resolve(isCurrentDay: true, isPreview: true,
                phase: phase, wakePending: true, onsetPending: true), .none)
        }
    }

    func testSleepRowsOwnTheirSelectedCalendarDayIncludingExclusiveMidnightAndDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let march8 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let march9 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9)))
        let midnightEnd = Int(march9.timeIntervalSince1970)
        XCTAssertTrue(HomeSleepPresentation.belongsToDay(endUnix: midnightEnd, selectedDay: march8, calendar: calendar))
        XCTAssertFalse(HomeSleepPresentation.belongsToDay(endUnix: midnightEnd, selectedDay: march9, calendar: calendar))
        XCTAssertTrue(HomeSleepPresentation.belongsToDay(endUnix: midnightEnd + 1, selectedDay: march9, calendar: calendar))
        XCTAssertFalse(HomeSleepPresentation.belongsToDay(endUnix: 0, selectedDay: march9, calendar: calendar))
    }

    func testPersistedWakeReceiptHidesActionEvenBeforeStaleSummaryRepublishes() {
        let base = 1_800_000_000
        let wake = base + 7 * 3600
        let original = syntheticSession(base + 3 * 3600, wake)
        let refined = syntheticSession(base, wake)
        // Old presented summary can still report pending, while an exact
        // receipt or a strong contained pre-tap refinement is acknowledged.
        XCTAssertFalse(HomeSleepPresentation.shouldOfferEndSleep(session: original, wakePending: true,
            manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: wake + 60))
        XCTAssertFalse(HomeSleepPresentation.shouldOfferEndSleep(session: refined, wakePending: true,
            manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: wake + 60))
        XCTAssertTrue(HomeSleepPresentation.shouldOfferEndSleep(session: syntheticSession(base, wake + 600),
            wakePending: true, manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: wake + 60))
        XCTAssertTrue(HomeSleepPresentation.shouldOfferEndSleep(session: refined, wakePending: true,
            manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: nil))
        XCTAssertFalse(HomeSleepPresentation.shouldOfferEndSleep(session: refined, wakePending: false))
    }

    func testQuickWakeDoesNotAcknowledgeUnrelatedOrUnavailableCachedSleep() {
        let start = 1_800_000_000
        let wake = start + 7 * 3600
        let resolution = LiveSleepPolicy.resolve(startUnix: start, wakeUnix: wake)
        let overlapping = syntheticSession(start + 1800, wake)
        func target(_ session: SleepSession?, eligible: Bool = true, preview: Bool = false) -> String? {
            HomeSleepPresentation.quickWakeTarget(resolution, session: session, eligible: eligible, isPreview: preview)
        }
        XCTAssertEqual(target(overlapping), overlapping.lifecycleID)
        XCTAssertNil(target(syntheticSession(start - 7 * 3600, start)))
        XCTAssertNil(target(syntheticSession(start, wake + 600)))
        XCTAssertNil(target(overlapping, eligible: false))
        XCTAssertNil(target(overlapping, preview: true))
        XCTAssertNil(target(nil))
        let tooShort = LiveSleepPolicy.resolve(startUnix: start, wakeUnix: start + 60)
        XCTAssertNil(HomeSleepPresentation.quickWakeTarget(tooShort, session: overlapping,
            eligible: true, isPreview: false))
        let declined = HomeSleepPresentation.quickWakeFeedback(verdict: .ok, accepted: false, isPreview: false)
        XCTAssertTrue(declined.contains("no new sleep confirmation"))
        XCTAssertFalse(declined.contains("metrics updated"))
        let accepted = HomeSleepPresentation.quickWakeFeedback(verdict: .ok, accepted: true, isPreview: false)
        XCTAssertTrue(accepted.contains("Wake acknowledged"))
        XCTAssertTrue(accepted.contains("when qualified history is available"))
        XCTAssertFalse(accepted.contains("metrics updated"))
        XCTAssertTrue(HomeSleepPresentation.quickWakeFeedback(verdict: .tooLong, accepted: false,
            isPreview: false).contains("no new sleep confirmation"))
        XCTAssertTrue(HomeSleepPresentation.quickWakeFeedback(verdict: .ok, accepted: false,
            isPreview: true).contains("no measured sleep confirmation in preview"))
    }

    private func syntheticSession(_ start: Int, _ end: Int) -> SleepSession {
        SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: .unavailable, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: end, timezoneIdentifier: "UTC")
    }

    private func presentation(_ phase: SleepLifecyclePhase, wakePending: Bool,
                              onsetPending: Bool = false) -> HomeSleepPresentation {
        .resolve(isCurrentDay: true, isPreview: false, phase: phase,
                 wakePending: wakePending, onsetPending: onsetPending)
    }
}
