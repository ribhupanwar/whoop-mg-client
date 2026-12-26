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

    func testQuickWakeRejectsOneSecondOverlapAndExpiredMarkerButKeepsSameNight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let startDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25)))
        let start = Int(startDate.timeIntervalSince1970)
        let morning = start + 7 * 3600
        let original = syntheticSession(start + 3 * 3600, morning)
        func target(_ from: Int, _ to: Int, _ session: SleepSession) -> String? {
            let resolution = LiveSleepPolicy.resolve(startUnix: from, wakeUnix: to, calendar: calendar)
            return HomeSleepPresentation.quickWakeTarget(resolution, session: session,
                eligible: true, isPreview: false, calendar: calendar)
        }

        XCTAssertEqual(target(start, morning + 300, original), original.lifecycleID)
        let old = syntheticSession(start, morning)
        // These used to select the cached old session from just one second
        // of overlap, including when the user's marker exceeded 16 hours.
        XCTAssertNil(target(morning - 1, morning + 3600, old))
        XCTAssertNil(target(morning - 1, morning + 24 * 3600, old))
        XCTAssertNil(target(start, start + 24 * 3600, old))
        // One hour alone is insufficient between two multi-hour intervals.
        XCTAssertNil(target(morning - 3600, morning + 7 * 3600, old))
        XCTAssertNil(target(start, morning - 60, old))

        let midnight = start + 24 * 3600
        let previousDay = syntheticSession(midnight - 6 * 3600, midnight - 1800)
        XCTAssertNil(target(midnight - 6 * 3600, midnight + 3600, previousDay))
        let exactMidnight = syntheticSession(midnight - 7 * 3600, midnight)
        XCTAssertEqual(target(midnight - 7 * 3600, midnight, exactMidnight), exactMidnight.lifecycleID)
        let nextNight = syntheticSession(midnight, midnight + 7 * 3600)
        XCTAssertEqual(target(midnight, midnight + 7 * 3600 + 300, nextNight), nextNight.lifecycleID)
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
