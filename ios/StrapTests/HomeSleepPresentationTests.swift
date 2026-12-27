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

    // Relative timing from the reproduced moving archive frontier, not
    // personal capture data or an algorithm threshold.
    func testActionReceiptSuppressesRepeatedHomePromptWithoutConfirmingExpandedWake() throws {
        let (day, original, tap) = actionFixture()
        let suite = "SleepWakeAction-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = HomeSleepPresentation.ManualWakeActionReceipt.defaultsKey
        defaults.set(original.lifecycleID, forKey: "strap.manuallyEndedSleepSessionID")
        defaults.set(tap, forKey: "strap.manuallyEndedSleepAtUnix")
        HomeSleepPresentation.ManualWakeActionReceipt.record(session: original, confirmedAtUnix: tap,
            sourceToken: "source-A", defaults: defaults)
        let originalReceipt = try XCTUnwrap(defaults.data(forKey: key))
        let relaunched = try XCTUnwrap(UserDefaults(suiteName: suite))
        let receipt = try XCTUnwrap(HomeSleepPresentation.ManualWakeActionReceipt.load(from: relaunched))

        for offset in [58, 323, 429, 1300, 58] {
            let expanded = syntheticSession(day + 37 * 60, tap + offset)
            XCTAssertFalse(expanded.matchesManualWake(sessionID: original.lifecycleID, confirmedAtUnix: tap),
                "A manual action cannot authorize physiological sleep after its tap")
            var summary = CaptureSummary.empty
            summary.sleepSessions = [expanded]
            let restored = try XCTUnwrap(SavedBandMetrics.restoringManualWake(in: summary, defaults: relaunched))
            XCTAssertTrue(restored.latestSleepWakePending)
            XCTAssertNil(restored.confirmedWakeSessionID)
            XCTAssertTrue(HomeSleepPresentation.shouldOfferEndSleep(session: expanded, wakePending: true,
                manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: tap),
                "The explicit Sleep Details action remains available")
            XCTAssertEqual(HomeSleepPresentation.manualWakeActionState(session: expanded,
                wakePending: restored.latestSleepWakePending, manualWakeSessionID: original.lifecycleID,
                manualWakeAtUnix: tap, actionReceipt: receipt, sourceToken: "source-A"),
                .acknowledgedAwaitingEvidence)
            XCTAssertEqual(relaunched.data(forKey: key), originalReceipt,
                "Refresh must not create a new tap or broaden the original receipt")
            XCTAssertEqual(relaunched.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int, tap)
        }
        XCTAssertFalse(PersistenceDiagnostics.permittedKey(key), "Do not export local device-bound action receipts")
    }

    func testExpandedAcknowledgmentIsBoundToCurrentSourceNightAndRecordedResumption() throws {
        let (day, original, tap) = actionFixture()
        let receipt = try XCTUnwrap(HomeSleepPresentation.ManualWakeActionReceipt.make(session: original,
            confirmedAtUnix: tap, sourceToken: "source-A"))
        let expanded = syntheticSession(original.startUnix, tap + 500)
        func state(_ session: SleepSession?, source: String? = "source-A", pending: Bool = true,
                   id: String? = nil, at: Int? = nil) -> HomeSleepPresentation.ManualWakeActionState {
            HomeSleepPresentation.manualWakeActionState(session: session, wakePending: pending,
                manualWakeSessionID: id ?? original.lifecycleID, manualWakeAtUnix: at ?? tap,
                actionReceipt: receipt, sourceToken: source)
        }
        XCTAssertEqual(state(expanded), .acknowledgedAwaitingEvidence)
        XCTAssertEqual(state(expanded, source: "source-B"), .offerConfirmation)
        XCTAssertEqual(state(expanded, source: nil), .offerConfirmation)
        XCTAssertEqual(state(expanded, pending: false), .unavailable)
        XCTAssertEqual(state(expanded, id: "1-2"), .offerConfirmation)
        XCTAssertEqual(state(expanded, at: tap - 1), .offerConfirmation)
        XCTAssertEqual(state(original), .unavailable)
        XCTAssertEqual(state(syntheticSession(original.startUnix, tap)), .unavailable)
        XCTAssertEqual(state(syntheticSession(original.startUnix + 1, tap + 500)), .offerConfirmation)
        XCTAssertEqual(state(syntheticSession(tap + 60, tap + 3601)), .offerConfirmation)
        XCTAssertEqual(state(syntheticSession(original.startUnix, day + 24 * 3600 + 1)), .offerConfirmation)
        XCTAssertEqual(state(nil), .unavailable)
        var timezoneChanged = expanded
        timezoneChanged.timezoneIdentifier = "Asia/Kolkata"
        XCTAssertEqual(state(timezoneChanged), .offerConfirmation)
        timezoneChanged.timezoneIdentifier = nil
        XCTAssertEqual(state(timezoneChanged), .offerConfirmation)
        var resumed = expanded
        resumed.resumptionWakeUnix = tap + 60
        XCTAssertEqual(state(resumed), .offerConfirmation)
        resumed.resumptionWakeUnix = original.endUnix
        XCTAssertEqual(state(resumed), .offerConfirmation,
            "A newly corroborated return to sleep should keep the action available")
        let versionChanged = SleepSession(version: original.version + 1, sourceStartUnix: expanded.startUnix,
            startUnix: expanded.startUnix, endUnix: expanded.endUnix, staging: .unavailable, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: expanded.endUnix, timezoneIdentifier: "UTC")
        XCTAssertEqual(state(versionChanged), .offerConfirmation)
    }

    func testMissingCancelledMalformedAndStaleActionReceiptsFailClosed() throws {
        let (_, original, tap) = actionFixture()
        let expanded = syntheticSession(original.startUnix, tap + 60)
        let suite = "WakeActionMissing-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Receipt = HomeSleepPresentation.ManualWakeActionReceipt
        func state() -> HomeSleepPresentation.ManualWakeActionState {
            HomeSleepPresentation.manualWakeActionState(session: expanded, wakePending: true,
                manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: tap,
                actionReceipt: Receipt.load(from: defaults), sourceToken: "source-A")
        }
        XCTAssertEqual(state(), .offerConfirmation, "No action or cancelled confirmation has no receipt")
        defaults.set(Data("not a receipt".utf8), forKey: Receipt.defaultsKey)
        XCTAssertEqual(state(), .offerConfirmation)
        defaults.set(Data(repeating: 0x41, count: 4097), forKey: Receipt.defaultsKey)
        XCTAssertNil(Receipt.load(from: defaults))
        XCTAssertEqual(state(), .offerConfirmation)
        Receipt.record(session: original, confirmedAtUnix: tap, sourceToken: nil, defaults: defaults)
        XCTAssertNil(Receipt.load(from: defaults))
        XCTAssertEqual(state(), .offerConfirmation)
        Receipt.record(session: original, confirmedAtUnix: tap, sourceToken: "source-A", defaults: defaults)
        XCTAssertEqual(state(), .acknowledgedAwaitingEvidence)
        defaults.removeObject(forKey: Receipt.defaultsKey)
        XCTAssertEqual(state(), .offerConfirmation, "Forget/re-pair must require fresh identity")
        XCTAssertNil(Receipt.make(session: expanded, confirmedAtUnix: tap, sourceToken: "source-A"))
        XCTAssertNil(Receipt.make(session: original, confirmedAtUnix: Int.max, sourceToken: "source-A"))
        XCTAssertNil(Receipt.make(session: original, confirmedAtUnix: 0, sourceToken: "source-A"))
    }

    func testExplicitRepeatAfterNewResumptionRecordsOnlyTheNewIntent() throws {
        let (_, original, tap) = actionFixture()
        var resumed = syntheticSession(original.startUnix, tap + 600)
        resumed.resumptionWakeUnix = tap + 60
        let oldReceipt = try XCTUnwrap(HomeSleepPresentation.ManualWakeActionReceipt.make(session: original,
            confirmedAtUnix: tap, sourceToken: "source-A"))
        XCTAssertEqual(HomeSleepPresentation.manualWakeActionState(session: resumed, wakePending: true,
            manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: tap,
            actionReceipt: oldReceipt, sourceToken: "source-A"), .offerConfirmation)
        let newTap = resumed.endUnix + 30
        let newReceipt = try XCTUnwrap(HomeSleepPresentation.ManualWakeActionReceipt.make(session: resumed,
            confirmedAtUnix: newTap, sourceToken: "source-A"))
        var extendedResumption = syntheticSession(resumed.startUnix, newTap + 61)
        extendedResumption.resumptionWakeUnix = resumed.resumptionWakeUnix
        XCTAssertEqual(HomeSleepPresentation.manualWakeActionState(session: extendedResumption, wakePending: true,
            manualWakeSessionID: resumed.lifecycleID, manualWakeAtUnix: newTap,
            actionReceipt: newReceipt, sourceToken: "source-A"), .acknowledgedAwaitingEvidence)
        XCTAssertFalse(extendedResumption.matchesManualWake(sessionID: resumed.lifecycleID, confirmedAtUnix: newTap))
        extendedResumption.resumptionWakeUnix = nil
        XCTAssertEqual(HomeSleepPresentation.manualWakeActionState(session: extendedResumption, wakePending: true,
            manualWakeSessionID: resumed.lifecycleID, manualWakeAtUnix: newTap,
            actionReceipt: newReceipt, sourceToken: "source-A"), .offerConfirmation)
    }

    func testDecodedImpossibleResumptionAndOriginalBoundsCannotSuppressWakePrompt() throws {
        let (_, original, tap) = actionFixture()
        typealias Receipt = HomeSleepPresentation.ManualWakeActionReceipt
        let receipt = try XCTUnwrap(Receipt.make(session: original, confirmedAtUnix: tap, sourceToken: "source-A"))
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt)) as? [String: Any])
        let suite = "WakeActionInvalidRange-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        func decoded(_ overrides: [String: Int]) throws -> Receipt {
            var mutated = encoded
            for (key, value) in overrides { mutated[key] = value }
            defaults.set(try JSONSerialization.data(withJSONObject: mutated), forKey: Receipt.defaultsKey)
            return try XCTUnwrap(Receipt.load(from: defaults))
        }

        // Each first five marker values is inside the expanded candidate but
        // impossible inside the earlier acknowledged interval. A corrupt
        // receipt cannot make a genuinely new corroborated resumption old.
        let impossibleMarkers = [original.endUnix, original.endUnix + 1, tap, tap + 1, tap + 59,
                                 original.startUnix, original.startUnix - 1, Int.min, Int.max]
        for marker in impossibleMarkers {
            let invalid = try decoded(["resumptionWakeUnix": marker])
            var expanded = syntheticSession(original.startUnix, tap + 60)
            expanded.resumptionWakeUnix = marker
            XCTAssertFalse(invalid.coversExpandedPrompt(expanded, sourceToken: "source-A",
                savedWakeSessionID: original.lifecycleID, savedWakeAtUnix: tap))
            XCTAssertEqual(HomeSleepPresentation.manualWakeActionState(session: expanded, wakePending: true,
                manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: tap,
                actionReceipt: invalid, sourceToken: "source-A"), .offerConfirmation)
        }

        let expanded = syntheticSession(original.startUnix, tap + 60)
        let badBounds: [(Int, Int, Int)] = [
            (0, original.endUnix, tap),
            (original.startUnix, original.startUnix, tap),
            (original.startUnix, original.startUnix - 1, tap),
            (original.startUnix, original.endUnix, original.endUnix - 1),
            (original.startUnix, original.endUnix, 0),
            (original.startUnix, original.endUnix, Int.max),
            (original.startUnix, Int.max, tap),
            (Int.min, original.endUnix, tap)
        ]
        for (start, end, confirmedAt) in badBounds {
            let invalid = try decoded(["sourceStartUnix": start, "acknowledgedEndUnix": end,
                                       "confirmedAtUnix": confirmedAt])
            XCTAssertFalse(invalid.coversExpandedPrompt(expanded, sourceToken: "source-A",
                savedWakeSessionID: "\(start)-\(end)", savedWakeAtUnix: confirmedAt))
        }

        // A genuine old marker that is strictly inside the original interval
        // may be retained by the expanded candidate. Its receipt is not new.
        var previouslyResumed = original
        previouslyResumed.resumptionWakeUnix = original.startUnix + 60
        let valid = try XCTUnwrap(Receipt.make(session: previouslyResumed,
            confirmedAtUnix: tap, sourceToken: "source-A"))
        var refined = expanded
        refined.resumptionWakeUnix = previouslyResumed.resumptionWakeUnix
        XCTAssertEqual(HomeSleepPresentation.manualWakeActionState(session: refined, wakePending: true,
            manualWakeSessionID: original.lifecycleID, manualWakeAtUnix: tap,
            actionReceipt: valid, sourceToken: "source-A"), .acknowledgedAwaitingEvidence)
        XCTAssertFalse(refined.matchesManualWake(sessionID: original.lifecycleID, confirmedAtUnix: tap))
    }

    func testWakeActionDiagnosticReportsExactRejectionWithoutChangingEligibility() throws {
        let (day, original, tap) = actionFixture()
        typealias Receipt = HomeSleepPresentation.ManualWakeActionReceipt
        typealias Reason = HomeSleepPresentation.ManualWakeActionReason
        typealias State = HomeSleepPresentation.ManualWakeActionState
        let receipt = try XCTUnwrap(Receipt.make(session: original, confirmedAtUnix: tap, sourceToken: "source-A"))
        let expanded = syntheticSession(original.startUnix, tap + 60)
        func decide(_ session: SleepSession?, receiptOverride: Receipt? = nil, omitReceipt: Bool = false,
                    id: String? = nil, at: Int? = nil, source: String? = "source-A",
                    pending: Bool = true, reason: Reason, state: State) {
            let chosenReceipt = omitReceipt ? nil : (receiptOverride ?? receipt)
            let d = HomeSleepPresentation.manualWakeActionDecision(session: session, wakePending: pending,
                manualWakeSessionID: id ?? original.lifecycleID, manualWakeAtUnix: at ?? tap,
                actionReceipt: chosenReceipt, sourceToken: source)
            XCTAssertEqual(d.reason, reason)
            XCTAssertEqual(d.state, state)
            XCTAssertEqual(HomeSleepPresentation.manualWakeActionState(session: session, wakePending: pending,
                manualWakeSessionID: id ?? original.lifecycleID, manualWakeAtUnix: at ?? tap,
                actionReceipt: chosenReceipt, sourceToken: source), state)
            XCTAssertEqual(d.explicitActionEligible, state != .unavailable)
            XCTAssertEqual(d.primaryActionEligible, state == .offerConfirmation)
        }
        decide(nil, reason: .noSession, state: .unavailable)
        decide(original, reason: .legacyWakeMatches, state: .unavailable)
        decide(expanded, pending: false, reason: .wakeNotPending, state: .unavailable)
        decide(expanded, omitReceipt: true, reason: .receiptUnavailable, state: .offerConfirmation)
        decide(expanded, source: nil, reason: .sourceUnavailable, state: .offerConfirmation)
        decide(expanded, source: "source-B", reason: .sourceMismatch, state: .offerConfirmation)
        decide(expanded, id: "1-2", reason: .legacyReceiptMismatch, state: .offerConfirmation)
        decide(expanded, at: tap - 1, reason: .legacyReceiptMismatch, state: .offerConfirmation)
        decide(syntheticSession(original.startUnix + 1, tap + 60), reason: .onsetMismatch, state: .offerConfirmation)
        decide(syntheticSession(original.startUnix, day + 86_401), reason: .wakeDayMismatch, state: .offerConfirmation)
        var altered = expanded
        altered.timezoneIdentifier = nil
        decide(altered, reason: .currentTimezoneUnavailable, state: .offerConfirmation)
        altered.timezoneIdentifier = "Asia/Kolkata"
        decide(altered, reason: .timezoneMismatch, state: .offerConfirmation)
        altered.timezoneIdentifier = "UTC"
        altered.resumptionWakeUnix = tap + 1
        decide(altered, reason: .resumptionMismatch, state: .offerConfirmation)
        altered.resumptionWakeUnix = tap + 61
        decide(altered, reason: .currentResumptionInvalid, state: .offerConfirmation)
        let changedVersion = SleepSession(version: original.version + 1, sourceStartUnix: expanded.startUnix,
            startUnix: expanded.startUnix, endUnix: expanded.endUnix, staging: .unavailable, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: expanded.endUnix, timezoneIdentifier: "UTC")
        decide(changedVersion, reason: .versionMismatch, state: .offerConfirmation)
        let edited = SleepSession(version: original.version, sourceStartUnix: expanded.startUnix,
            startUnix: expanded.startUnix, endUnix: expanded.endUnix, staging: .unavailable, heartRate: [],
            movementBouts: 0, isEdited: true, sourceEndUnix: expanded.endUnix, timezoneIdentifier: "UTC")
        decide(edited, reason: .edited, state: .unavailable)
        let invalidBounds = SleepSession(version: original.version, sourceStartUnix: expanded.startUnix,
            startUnix: expanded.startUnix + 1, endUnix: expanded.endUnix, staging: .unavailable, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: expanded.endUnix, timezoneIdentifier: "UTC")
        decide(invalidBounds, reason: .currentBoundsInvalid, state: .offerConfirmation)
        XCTAssertEqual(receipt.expandedPromptRejection(original, sourceToken: "source-A",
            savedWakeSessionID: original.lifecycleID, savedWakeAtUnix: tap), .notExpandedAfterTap)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt)) as? [String: Any])
        func modified(_ key: String, value: Int) throws -> Receipt {
            var mutant = encoded
            mutant[key] = value
            return try JSONDecoder().decode(Receipt.self, from: JSONSerialization.data(withJSONObject: mutant))
        }
        let badBounds = try modified("acknowledgedEndUnix", value: original.startUnix)
        XCTAssertEqual(badBounds.expandedPromptRejection(expanded, sourceToken: "source-A",
            savedWakeSessionID: "\(original.startUnix)-\(original.startUnix)", savedWakeAtUnix: tap), .originalBoundsInvalid)
        let badResume = try modified("resumptionWakeUnix", value: tap + 1)
        altered = expanded
        altered.resumptionWakeUnix = tap + 1
        decide(altered, receiptOverride: badResume, reason: .originalResumptionInvalid, state: .offerConfirmation)
        decide(expanded, reason: .acknowledged, state: .acknowledgedAwaitingEvidence)
        XCTAssertFalse(expanded.matchesManualWake(sessionID: original.lifecycleID, confirmedAtUnix: tap))
    }

    func testWakeActionPublicationGateDeduplicatesAndBoundsDiagnosticTransitions() {
        typealias H = HomeSleepPresentation
        let offered = H.WakeActionPublicationSignature(decision: .init(state: .offerConfirmation, reason: .onsetMismatch),
            wakePending: true, onsetPending: false)
        let acknowledged = H.WakeActionPublicationSignature(decision: .init(state: .acknowledgedAwaitingEvidence, reason: .acknowledged),
            wakePending: true, onsetPending: false)
        var gate = H.WakeActionPublicationLogGate()
        XCTAssertEqual(gate.observe(offered), .transition)
        for _ in 0..<100 { XCTAssertEqual(gate.observe(offered), .suppress) }
        XCTAssertEqual(gate.observe(acknowledged), .transition)
        for i in 2..<H.WakeActionPublicationLogGate.limit {
            XCTAssertEqual(gate.observe(i.isMultiple(of: 2) ? offered : acknowledged), .transition)
        }
        XCTAssertEqual(gate.observe(offered), .capReached)
        XCTAssertEqual(gate.observe(offered), .suppress)
        XCTAssertEqual(gate.observe(acknowledged), .suppress)
        // A new real foreground activation starts a fresh diagnostic budget.
        gate = .init()
        XCTAssertEqual(gate.observe(acknowledged), .transition)
    }

    func testWakeActionReceiptLoadDiagnosticDistinguishesUnavailableWithoutAdmittingNewData() throws {
        let (_, original, tap) = actionFixture()
        typealias Receipt = HomeSleepPresentation.ManualWakeActionReceipt
        let suite = "WakeReceiptDiagnostic-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(Receipt.load(from: defaults))
        XCTAssertEqual(Receipt.loadForDiagnostic(from: defaults).reason, .receiptAbsent)
        defaults.set("wrong type", forKey: Receipt.defaultsKey)
        XCTAssertNil(Receipt.load(from: defaults))
        XCTAssertEqual(Receipt.loadForDiagnostic(from: defaults).reason, .receiptMalformed)
        defaults.set(Data("bad JSON".utf8), forKey: Receipt.defaultsKey)
        XCTAssertNil(Receipt.load(from: defaults))
        XCTAssertEqual(Receipt.loadForDiagnostic(from: defaults).reason, .receiptMalformed)
        defaults.set(Data(repeating: 0, count: 4097), forKey: Receipt.defaultsKey)
        XCTAssertNil(Receipt.load(from: defaults))
        XCTAssertEqual(Receipt.loadForDiagnostic(from: defaults).reason, .receiptOversized)
        Receipt.record(session: original, confirmedAtUnix: tap, sourceToken: "source-A", defaults: defaults)
        let read = Receipt.loadForDiagnostic(from: defaults)
        XCTAssertNil(read.reason)
        XCTAssertEqual(read.receipt, Receipt.load(from: defaults))
    }

    private func actionFixture() -> (Int, SleepSession, Int) {
        // A synthetic Gregorian midnight in UTC.
        let day = 1_800_000_000 - (1_800_000_000 % 86_400)
        let tap = day + 9 * 3600 + 60
        return (day, syntheticSession(day + 37 * 60, tap - 8273), tap)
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
