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

    private func presentation(_ phase: SleepLifecyclePhase, wakePending: Bool,
                              onsetPending: Bool = false) -> HomeSleepPresentation {
        .resolve(isCurrentDay: true, isPreview: false, phase: phase,
                 wakePending: wakePending, onsetPending: onsetPending)
    }
}
