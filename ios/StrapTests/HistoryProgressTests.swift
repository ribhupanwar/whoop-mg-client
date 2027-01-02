import XCTest
@testable import Strap

final class HistoryProgressTests: XCTestCase {
    func testPostDayPhaseKeepsFinalizationStageAndHonestDetail() {
        let start = Date(timeIntervalSince1970: 1000)
        let progress = HistoryProgress(stage: .finishing, completed: 0, total: 0, reused: 0,
                                       startedAt: start, lastStepAt: start, preparation: .stressV2)
        XCTAssertEqual(progress.title, "Finalizing your metrics")
        XCTAssertNil(progress.fraction)
        XCTAssertEqual(progress.detail(now: start), "Analyzing stress history")
        XCTAssertEqual(progress.detail(now: start.addingTimeInterval(121)),
                       "Analyzing stress history. Last progress 121s ago.")
        let generic = HistoryProgress(stage: .finishing, completed: 0, total: 0, reused: 0,
                                      startedAt: start, lastStepAt: start)
        XCTAssertEqual(generic.detail(now: start), "Your results update here automatically.")
    }

    func testForegroundIntentSurvivesStartupUntilTheDrainActuallyBegins() {
        var intent = ForegroundHistoryIntent()
        let launch = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(intent.activate(at: launch))
        // Connection and notification readiness can arrive as separate events.
        XCTAssertFalse(intent.activate(at: launch.addingTimeInterval(0.1)))
        XCTAssertEqual(intent.pendingAt, launch)
        XCTAssertEqual(intent.beginDrain(), launch)
        XCTAssertNil(intent.beginDrain())
        XCTAssertFalse(intent.activate(at: launch.addingTimeInterval(1)))
        XCTAssertNil(intent.pendingAt)
    }

    func testWarmActivationQueuesOneSyncDuringAnExistingDrainOrSave() {
        var intent = ForegroundHistoryIntent()
        let now = Date(timeIntervalSince1970: 1000)
        intent.activate(at: now)
        XCTAssertEqual(intent.beginDrain(), now)
        intent.deactivate()
        let resumedAt = now.addingTimeInterval(2)
        XCTAssertTrue(intent.activate(at: resumedAt))
        XCTAssertFalse(intent.activate(at: resumedAt.addingTimeInterval(0.1)))
        XCTAssertEqual(intent.pendingAt, resumedAt)
        XCTAssertEqual(intent.beginDrain(), resumedAt)
        intent.deactivate()
        XCTAssertNil(intent.pendingAt)
    }

    func testInactiveSceneCanResumeWithoutDroppingAnOutstandingIntent() {
        var intent = ForegroundHistoryIntent()
        let launch = Date(timeIntervalSince1970: 1000)
        intent.activate(at: launch)
        intent.sceneBecameInactive()
        XCTAssertTrue(intent.isActive, "A transient inactive scene still has foreground execution budget")
        XCTAssertTrue(intent.activate(at: launch.addingTimeInterval(1)))
        XCTAssertEqual(intent.beginDrain(), launch)
        intent.sceneBecameInactive()
        let resumedAt = launch.addingTimeInterval(2)
        XCTAssertTrue(intent.activate(at: resumedAt))
        XCTAssertEqual(intent.beginDrain(), resumedAt)
    }

    func testDurableCompletionCannotAppearAlongsideNewerWorkOrFailure() {
        func stage(preparing: Bool = false, receiving: Bool = false, validating: Bool = false,
                   saving: Bool = false, analyzing: Bool = false, failed: Bool = false,
                   incomplete: Bool = false) -> HistorySyncPresentation {
            HistorySyncPresentation(preparing: preparing, receiving: receiving, validating: validating,
                saving: saving, analyzing: analyzing, failed: failed, incomplete: incomplete,
                hasDurableCompletion: true)
        }
        XCTAssertEqual(stage(), .complete)
        XCTAssertEqual(stage(preparing: true), .preparing)
        XCTAssertEqual(stage(receiving: true, failed: true), .receiving)
        XCTAssertEqual(stage(receiving: true, validating: true), .validating)
        XCTAssertEqual(stage(saving: true, analyzing: true), .saving)
        XCTAssertEqual(stage(analyzing: true), .analyzing)
        XCTAssertEqual(stage(failed: true), .failed)
        XCTAssertEqual(stage(incomplete: true), .idle)
    }

    func testSavedHistoryAwaitingSleepEvidenceIsNeitherWorkingNorComplete() {
        let waiting = HistorySyncPresentation(preparing: false, receiving: false,
            validating: false, saving: false, analyzing: false, failed: false,
            incomplete: false, hasDurableCompletion: true, metricsPending: true,
            awaitingSleepEvidence: true)
        XCTAssertEqual(waiting, .awaitingSleepEvidence)
        XCTAssertFalse(waiting.isWorking)
        XCTAssertNotEqual(waiting, .complete)
        func stage(preparing: Bool = false, receiving: Bool = false,
                   validating: Bool = false, saving: Bool = false, analyzing: Bool = false,
                   failed: Bool = false, incomplete: Bool = false,
                   durable: Bool = true, pending: Bool = true) -> HistorySyncPresentation {
            .init(preparing: preparing, receiving: receiving, validating: validating,
                saving: saving, analyzing: analyzing, failed: failed, incomplete: incomplete,
                hasDurableCompletion: durable, metricsPending: pending, awaitingSleepEvidence: true)
        }
        XCTAssertEqual(stage(preparing: true), .preparing)
        XCTAssertEqual(stage(receiving: true, validating: true), .validating)
        XCTAssertEqual(stage(receiving: true), .receiving)
        XCTAssertEqual(stage(saving: true), .saving)
        XCTAssertEqual(stage(analyzing: true), .analyzing)
        XCTAssertEqual(stage(failed: true), .failed)
        XCTAssertEqual(stage(incomplete: true), .idle)
        XCTAssertEqual(stage(durable: false), .analyzing)
        XCTAssertEqual(stage(pending: false), .complete)
    }

    func testSleepEvidenceWaitingRequiresExactVolatileSavedReceiptAndNoActualWork() {
        typealias Receipt = HistorySyncPresentation.SleepEvidenceWaitReceipt
        let peer = UUID(), otherPeer = UUID(), at = Date(timeIntervalSince1970: 1_800_000_000)
        func receipt(request: Int = 7, revision: Int = 5, token: Int = 3,
                     peerID: UUID = UUID(), connection: UInt64 = 2, history: Int = 4,
                     clock: Int = 6, completedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> Receipt {
            .init(request: request, canonicalGeneration: revision, settlementToken: token,
                transfer: .init(peer: peerID, connectionGeneration: connection,
                                historyGeneration: history, clockRevision: clock),
                completedAt: completedAt)
        }
        let saved = receipt(peerID: peer)
        func display(current: Receipt?, published: Date? = Date(timeIntervalSince1970: 1_800_000_000), accepted: Int = 5,
                     canonical: Bool = true, upgrade: Bool = true, pending: Bool = true,
                     work: Bool = false, clean: Bool = true) -> Bool {
            saved.canDisplay(current: current, publishedAt: published, acceptedRevision: accepted,
                canonicalCurrent: canonical, upgradePending: upgrade, boundaryPending: pending,
                operationalWorkPending: work, cleanArchive: clean)
        }
        XCTAssertTrue(display(current: saved))
        XCTAssertFalse(display(current: nil), "No volatile receipt on relaunch or missing source")
        XCTAssertFalse(display(current: receipt(request: 8, peerID: peer)))
        XCTAssertFalse(display(current: receipt(revision: 6, peerID: peer)))
        XCTAssertFalse(display(current: receipt(token: 4, peerID: peer)))
        XCTAssertFalse(display(current: receipt(peerID: otherPeer)))
        XCTAssertFalse(display(current: receipt(peerID: peer, connection: 3)))
        XCTAssertFalse(display(current: receipt(peerID: peer, history: 5)))
        XCTAssertFalse(display(current: receipt(peerID: peer, clock: 7)))
        XCTAssertFalse(display(current: receipt(peerID: peer, completedAt: at.addingTimeInterval(1))))
        XCTAssertFalse(display(current: saved, published: nil))
        XCTAssertFalse(display(current: saved, published: at.addingTimeInterval(1)))
        XCTAssertFalse(display(current: saved, accepted: 4))
        XCTAssertFalse(display(current: saved, canonical: false))
        XCTAssertFalse(display(current: saved, upgrade: false))
        XCTAssertFalse(display(current: saved, pending: false))
        XCTAssertFalse(display(current: saved, work: true))
        XCTAssertFalse(display(current: saved, clean: false))
    }

    func testInitialHistoryTimeoutDistinguishesSubscriptionQueueAndFirstFrame() {
        let start = Date(timeIntervalSince1970: 1000)
        func timeout(_ elapsed: TimeInterval, queued: TimeInterval? = nil,
                     written: TimeInterval? = nil, accepted: TimeInterval? = nil) -> HistorySyncPolicy.InitialDrainTimeout? {
            HistorySyncPolicy.initialDrainTimeout(
                now: start.addingTimeInterval(elapsed), startedAt: start,
                queuedAt: queued.map { start.addingTimeInterval($0) },
                writtenAt: written.map { start.addingTimeInterval($0) },
                firstFrameSeconds: 25, acceptedAt: accepted.map { start.addingTimeInterval($0) })
        }
        XCTAssertNil(timeout(24.9))
        XCTAssertEqual(timeout(25), .notificationReadiness)

        // A subscription confirmed at 24s is allowed to queue the request.
        // The old drain-start deadline would falsely report no history here.
        XCTAssertNil(timeout(25, queued: 24))
        XCTAssertNil(timeout(83.9, queued: 24))
        XCTAssertEqual(timeout(84, queued: 24), .commandWrite)

        // The actual ATT completion is the start of the full 25-second
        // first-frame window, even after a delayed queue/write.
        XCTAssertNil(timeout(79, queued: 24, written: 70))
        XCTAssertNil(timeout(94.9, queued: 24, written: 70))
        XCTAssertEqual(timeout(95, queued: 24, written: 70), .firmwareResponse)
        XCTAssertNil(timeout(104.9, queued: 24, written: 70, accepted: 80))
        XCTAssertEqual(timeout(105, queued: 24, written: 70, accepted: 80), .firstFrame)
    }

    func testEmptyDrainRecentFrontierConfirmationRequiresRecentFrontierClockAndZeroBacklog() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recent = Int(now.timeIntervalSince1970) - 1800
        let thirtySixHoursOld = Int(now.timeIntervalSince1970) - 36 * 3600
        let futureFrontier = Int(now.timeIntervalSince1970) + 1800

        XCTAssertTrue(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: recent, durableFrontierUnix: recent
        ))
        // OpenStrap kDrainedEmptyGapSec (300s) allows small clock/buffer lead <= 300s.
        XCTAssertTrue(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: recent + 240, durableFrontierUnix: recent
        ))
        // A 36-hour-old archive or absent/future frontier must never confirm up-to-date.
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: thirtySixHoursOld, durableFrontierUnix: thirtySixHoursOld
        ))
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: recent, durableFrontierUnix: futureFrontier
        ))
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: recent, durableFrontierUnix: nil
        ))
        // Missing range preflight correlation, missing pages, missing strap newest,
        // or unauthenticated hardware must reject.
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: false, reportedPages: 0,
            strapReportedNewestUnix: recent, durableFrontierUnix: recent
        ))
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: nil,
            strapReportedNewestUnix: recent, durableFrontierUnix: recent
        ))
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: nil, durableFrontierUnix: recent
        ))
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: false, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: recent, durableFrontierUnix: recent
        ))
        // Contradictory backlog or clock/generation mismatch or >300s strap lead must reject.
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 5,
            strapReportedNewestUnix: recent, durableFrontierUnix: recent
        ))
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: false,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: recent, durableFrontierUnix: recent
        ))
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: false, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: recent, durableFrontierUnix: recent
        ))
        XCTAssertFalse(HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
            now: now, completed: true, persistClean: true, integrityClean: true,
            generationMatches: true, connectionMatches: true, clockRevisionMatches: true,
            authenticated: true, rangePreflightConfirmed: true, reportedPages: 0,
            strapReportedNewestUnix: recent + 301, durableFrontierUnix: recent
        ))
    }

    func testMatchingPendingRangeDoesNotSettleOrReleaseFallback() {
        let start = Date(timeIntervalSince1970: 1_000)
        var range = HistoryRangePreflight(queuedAt: start)
        range.noteDispatch(sequence: 7)
        range.noteWrite(at: start)
        XCTAssertFalse(range.notePending(sequence: 8))
        XCTAssertTrue(range.maySendHistory(now: start.addingTimeInterval(6)))
        XCTAssertTrue(range.notePending(sequence: 7))
        XCTAssertFalse(range.receivedResponse)
        XCTAssertFalse(range.maySendHistory(now: start.addingTimeInterval(6)))
        XCTAssertTrue(range.receive(sequence: 7))
        XCTAssertTrue(range.maySendHistory(now: start.addingTimeInterval(6)))
        XCTAssertFalse(range.notePending(sequence: 7))
        range.noteDispatch(sequence: 8)
        range.noteWrite(at: start)
        XCTAssertFalse(range.receivedPending)
        XCTAssertTrue(range.maySendHistory(now: start.addingTimeInterval(6)))
    }

    func testHistoryRangePreflightWaitsForMatchingResponseAndATTInEitherOrder() {
        let start = Date(timeIntervalSince1970: 1_000)
        var range = HistoryRangePreflight(queuedAt: start)
        XCTAssertFalse(range.maySendHistory(now: start.addingTimeInterval(120)))
        XCTAssertFalse(range.receive(sequence: 7))
        range.noteDispatch(sequence: 7)
        XCTAssertFalse(range.receive(sequence: 6))
        XCTAssertTrue(range.receive(sequence: 7))
        XCTAssertFalse(range.receive(sequence: 7))
        XCTAssertFalse(range.maySendHistory(now: start.addingTimeInterval(1)))
        range.noteWrite(at: start.addingTimeInterval(2))
        XCTAssertTrue(range.maySendHistory(now: start.addingTimeInterval(2)))

        // Retry invalidates observations belonging to the old query.
        range.noteDispatch(sequence: 8)
        XCTAssertFalse(range.receive(sequence: 7))
        range.noteWrite(at: start.addingTimeInterval(3))
        XCTAssertFalse(range.maySendHistory(now: start.addingTimeInterval(3.1)))
        XCTAssertTrue(range.receive(sequence: 8))
        XCTAssertTrue(range.maySendHistory(now: start.addingTimeInterval(4)))
    }

    func testConfirmedRangeWakeupRequiresBothCallbacksAndRejectsPendingOrRetiredReplies() {
        let now = Date(timeIntervalSince1970: 1_000)
        var range = HistoryRangePreflight(queuedAt: now)
        range.noteDispatch(sequence: 7)
        XCTAssertFalse(range.isConfirmed)
        XCTAssertTrue(range.receive(sequence: 7))
        XCTAssertFalse(range.isConfirmed)
        range.noteWrite(at: now)
        XCTAssertTrue(range.isConfirmed)
        XCTAssertTrue(range.maySendHistory(now: now))
        range.noteDispatch(sequence: 8)
        XCTAssertFalse(range.isConfirmed)
        range.noteWrite(at: now)
        XCTAssertFalse(range.receive(sequence: 7))
        XCTAssertTrue(range.notePending(sequence: 8))
        XCTAssertFalse(range.isConfirmed)
        XCTAssertFalse(range.maySendHistory(now: now.addingTimeInterval(6)))
        XCTAssertTrue(range.receive(sequence: 8))
        XCTAssertTrue(range.isConfirmed)
        XCTAssertTrue(range.maySendHistory(now: now))
        range.noteDispatch(sequence: 9)
        range.noteWrite(at: now)
        XCTAssertTrue(range.maySendHistory(now: now.addingTimeInterval(5)))
        XCTAssertFalse(range.isConfirmed, "A timer fallback is not a confirmed callback wakeup")
    }

    func testRangeFallbackStartsAtActualWriteAndDoesNotShortenHistoryBudget() {
        let start = Date(timeIntervalSince1970: 1_000)
        var range = HistoryRangePreflight(queuedAt: start.addingTimeInterval(24))
        range.noteDispatch(sequence: 9)
        XCTAssertFalse(range.maySendHistory(now: start.addingTimeInterval(83)))
        func timeout(_ seconds: TimeInterval, sent: TimeInterval? = nil,
                     written: TimeInterval? = nil, accepted: TimeInterval? = nil)
            -> HistorySyncPolicy.InitialDrainTimeout? {
            HistorySyncPolicy.initialDrainTimeout(
                now: start.addingTimeInterval(seconds), startedAt: start,
                queuedAt: sent.map { start.addingTimeInterval($0) },
                writtenAt: written.map { start.addingTimeInterval($0) },
                firstFrameSeconds: 25, acceptedAt: accepted.map { start.addingTimeInterval($0) },
                rangePreflight: range)
        }
        XCTAssertNil(timeout(83.9))
        XCTAssertEqual(timeout(84), .rangeWrite)
        range.noteWrite(at: start.addingTimeInterval(83))
        XCTAssertFalse(range.maySendHistory(now: start.addingTimeInterval(87.9)))
        XCTAssertTrue(range.maySendHistory(now: start.addingTimeInterval(88)))
        XCTAssertFalse(range.receivedResponse)
        XCTAssertNil(timeout(88))
        XCTAssertEqual(timeout(108), .notificationReadiness)
        XCTAssertNil(timeout(147.9, sent: 88))
        XCTAssertEqual(timeout(148, sent: 88), .commandWrite)
        XCTAssertNil(timeout(154.9, sent: 88, written: 110, accepted: 130))
        XCTAssertEqual(timeout(155, sent: 88, written: 110, accepted: 130), .firstFrame)
    }

    private func incident(stage: HistoryOffloadIncident.Stage = .firstFrame,
                          bytes: Int = 0, afterAcceptance: Int = 0, rejected: Int = 0,
                          pages: Int? = nil, written: Bool = true, accepted: Bool = true) -> HistoryOffloadIncident {
        HistoryOffloadIncident(peerID: "fixture-peer", observedAt: Date(timeIntervalSince1970: 1000),
                               firmware: "fixture-version", stage: stage, requestWritten: written,
                               requestAccepted: accepted, reportedPages: pages, dataBytesDuringPass: bytes,
                               dataBytesAfterAcceptance: afterAcceptance, rejectedDataCallbacks: rejected,
                               historicalFrames: 0)
    }

    func testHistoryIncidentDistinguishesSilenceFromUnusablePayload() {
        let silent = incident()
        XCTAssertTrue(silent.diagnosis.contains("no nonempty data callbacks"))
        XCTAssertTrue(incident(bytes: 512, afterAcceptance: 512).diagnosis.contains("no history records were decoded"))
        XCTAssertTrue(incident(rejected: 1).diagnosis.contains("callbacks were rejected"))
        XCTAssertTrue(incident(stage: .backlogWithoutRecords, pages: 3).diagnosis.contains("reported stored pages"))
        XCTAssertTrue(incident(stage: .emptyRecoveryWithoutRange).diagnosis.contains("confirmed history range"))
        XCTAssertTrue(incident(stage: .persistence, bytes: 512).diagnosis.contains("durable archive write failed"))
        XCTAssertTrue(incident(stage: .firmwareResponse, accepted: false).diagnosis.contains("No final firmware response"))
        XCTAssertTrue(incident(stage: .commandWrite, written: false, accepted: false).diagnosis.contains("write was not confirmed"))
        XCTAssertTrue(incident(stage: .rangeWrite, written: false, accepted: false).diagnosis.contains("range query write"))
        XCTAssertTrue(incident(stage: .notificationReadiness, written: false, accepted: false).diagnosis.contains("subscription was not ready"))
        XCTAssertTrue(silent.evidence.contains("Reported pages: unknown"))
        XCTAssertFalse(silent.evidence.contains("fixture-peer"))
        XCTAssertTrue(incident(pages: 0).evidence.contains("Reported pages: 0"))
    }

    func testSequenceValidationIncidentsDoNotMisreportFirstFrameFailure() throws {
        let decoded = HistoryOffloadIncident(
            peerID: "fixture-peer", observedAt: Date(timeIntervalSince1970: 1000),
            firmware: nil, stage: .sequenceContinuity, requestWritten: true,
            requestAccepted: true, reportedPages: 10, dataBytesDuringPass: 8056,
            dataBytesAfterAcceptance: 8056, rejectedDataCallbacks: 0,
            historicalFrames: 30, unverifiedSequenceGaps: 25
        )
        XCTAssertTrue(decoded.diagnosis.contains("25 sequence gaps"))
        XCTAssertTrue(decoded.diagnosis.contains("Saved data is retained"))
        XCTAssertTrue(decoded.evidence.contains("Unverified sequence gaps: 25"))
        XCTAssertFalse(decoded.diagnosis.contains("no history records were decoded"))
        XCTAssertEqual(try JSONDecoder().decode(HistoryOffloadIncident.self,
            from: JSONEncoder().encode(decoded)), decoded)
        let marker = incident(stage: .markerVerification, bytes: 100, afterAcceptance: 100, pages: 11)
        XCTAssertTrue(marker.diagnosis.contains("end marker"))
        XCTAssertTrue(marker.diagnosis.contains("without replaying records"))
        XCTAssertFalse(HistorySyncPolicy.shouldRetryResponsiveEmptyCompletion(
            incident: marker, repairAttempts: 0, silentFailures: 0))
        XCTAssertTrue(incident(stage: .burstVerification, bytes: 512).diagnosis.contains("durable burst"))
    }

    func testBacklogReceiptDoesNotTurnTrafficIntoDurableHistory() throws {
        var failure = incident(stage: .backlogWithoutRecords, bytes: 960, afterAcceptance: 960, pages: 4)
        var traffic = HistoryOffloadDataEvidence()
        for _ in 0..<3 { traffic.observe(type: BandPacket.hardwareEvent) }
        for _ in 0..<3 { traffic.observe(type: BandPacket.metadata) }
        for _ in 0..<7 { traffic.observe(type: BandPacket.consoleLog) }
        failure.dataRouteEvidence = traffic
        // Old receipts have no confirmation field. Never infer an archived burst from counts.
        XCTAssertFalse(failure.diagnosis.contains("saved and acknowledged"))
        failure.confirmedScopedFrameCount = 0
        XCTAssertFalse(failure.diagnosis.contains("saved and acknowledged"))
        XCTAssertTrue(failure.shouldOfferBacklogCapture)
        failure.confirmedScopedFrameCount = 10
        XCTAssertTrue(failure.diagnosis.contains("saved and acknowledged"))
        XCTAssertTrue(failure.diagnosis.contains("still unverified"))
        XCTAssertEqual(try JSONDecoder().decode(HistoryOffloadIncident.self,
            from: JSONEncoder().encode(failure)), failure)
        XCTAssertFalse(incident(stage: .sequenceContinuity, bytes: 12).shouldOfferBacklogCapture)
        XCTAssertFalse(incident(stage: .backlogWithoutRecords, pages: 4).shouldOfferBacklogCapture)
        XCTAssertEqual(HistorySyncPolicy.emptyCompletionIncident(historicalFrames: 0,
            reportedPages: 4, recoveringSilentOffload: true), .backlogWithoutRecords)
    }

    func testFailedHistoryCaptureShareKeepsEligibleClosedCaptureAcrossLateCallbacks() {
        let file = URL(fileURLWithPath: "/tmp/failed.strapcap")
        let old = URL(fileURLWithPath: "/tmp/earlier.strapcap")
        let first = FailedHistoryCapture.selectAfterClose(
            nil, url: file, size: 4096, peerID: "a", generation: 3, preferredPeerID: "a", pairing: false)
        XCTAssertEqual(first?.url, file)
        XCTAssertTrue(first?.belongs(to: "a", pairing: false) == true)
        XCTAssertFalse(first?.belongs(to: "b", pairing: false) == true)
        XCTAssertFalse(first?.belongs(to: "a", pairing: true) == true)
        XCTAssertEqual(FailedHistoryCapture.selectAfterClose(
            first, url: old, size: 4096, peerID: "a", generation: 2, preferredPeerID: "a", pairing: false), first)
    }

    func testFailedHistoryCaptureShareRejectsOversizedEmptyAndOtherPeerFiles() {
        let file = URL(fileURLWithPath: "/tmp/failed.strapcap")
        for (size, peer, pairing) in [
            (Int64(0), "a", false), (FailedHistoryCapture.maxShareBytes + 1, "a", false),
            (4096, "b", false), (4096, "a", true)
        ] {
            XCTAssertNil(FailedHistoryCapture.selectAfterClose(
                nil, url: file, size: size, peerID: peer, generation: 4, preferredPeerID: "a", pairing: pairing))
        }
        XCTAssertNil(FailedHistoryCapture.selectAfterClose(
            nil, url: file.deletingPathExtension().appendingPathExtension("json"), size: 512,
            peerID: "a", generation: 4, preferredPeerID: "a", pairing: false))
    }

    func testEmptyRecoveryRequiresConfirmedRangeOrHistoricalFrames() {
        for recovering in [false, true] {
            XCTAssertEqual(HistorySyncPolicy.emptyCompletionIncident(
                historicalFrames: 0, reportedPages: 4, recoveringSilentOffload: recovering), .backlogWithoutRecords)
            XCTAssertNil(HistorySyncPolicy.emptyCompletionIncident(
                historicalFrames: 0, reportedPages: 0, recoveringSilentOffload: recovering))
        }
        XCTAssertEqual(HistorySyncPolicy.emptyCompletionIncident(
            historicalFrames: 0, reportedPages: nil, recoveringSilentOffload: true), .emptyRecoveryWithoutRange)
        XCTAssertNil(HistorySyncPolicy.emptyCompletionIncident(
            historicalFrames: 0, reportedPages: nil, recoveringSilentOffload: false))
        XCTAssertNil(HistorySyncPolicy.emptyCompletionIncident(
            historicalFrames: 1, reportedPages: nil, recoveringSilentOffload: true))
    }

    func testHistoryIncidentRoundTripAndPeerScope() throws {
        let original = incident(bytes: 2048, afterAcceptance: 1024, rejected: 2, pages: 8)
        let restored = try JSONDecoder().decode(HistoryOffloadIncident.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(restored, original)
        XCTAssertTrue(restored.belongs(to: "fixture-peer"))
        XCTAssertFalse(restored.belongs(to: "other-peer"))
        XCTAssertFalse(restored.belongs(to: nil))
        XCTAssertTrue(restored.evidence.contains("Bytes after acceptance: 1024"))
    }

    func testResponsiveEmptyCompletionGetsOnlyOneNonTrimmingRetry() {
        var failure = incident(stage: .backlogWithoutRecords, bytes: 1024,
                               afterAcceptance: 1024, pages: 3)
        var evidence = HistoryOffloadDataEvidence()
        evidence.observe(type: BandPacket.metadata)
        failure.dataRouteEvidence = evidence
        func shouldRetry(_ value: HistoryOffloadIncident, attempts: Int = 0, silent: Int = 0) -> Bool {
            HistorySyncPolicy.shouldRetryResponsiveEmptyCompletion(
                incident: value, repairAttempts: attempts, silentFailures: silent)
        }
        XCTAssertFalse(shouldRetry(failure), "A completion marker alone cannot establish a responsive payload route")
        evidence.observe(type: BandPacket.realtimeData)
        evidence.observe(type: BandPacket.consoleLog)
        failure.dataRouteEvidence = evidence
        XCTAssertEqual(evidence.historicalFrames, 0)
        XCTAssertEqual(evidence.nonMetadataFrames, 2)
        XCTAssertTrue(shouldRetry(failure))
        XCTAssertFalse(shouldRetry(failure, attempts: 1))
        XCTAssertFalse(shouldRetry(failure, silent: 1))
        XCTAssertFalse(shouldRetry(incident(stage: .backlogWithoutRecords, bytes: 1024, afterAcceptance: 1024, pages: 3)))
        var rejected = incident(stage: .backlogWithoutRecords, bytes: 1024,
                                afterAcceptance: 1024, rejected: 1, pages: 3)
        rejected.dataRouteEvidence = evidence
        XCTAssertFalse(shouldRetry(rejected))
        var corrupt = evidence
        corrupt.recordReassembly(dropped: 1, bad: 1, unsupported: 0)
        failure.dataRouteEvidence = corrupt
        XCTAssertFalse(shouldRetry(failure))
        evidence.observe(type: BandPacket.historicalData)
        failure.dataRouteEvidence = evidence
        XCTAssertFalse(shouldRetry(failure), "Actual history must follow the ordinary integrity path")
        XCTAssertTrue(failure.evidence.contains("0x2F:1"))
    }

    func testHistoryRouteCensusReceiptRoundTripAndLegacyReceipt() throws {
        var original = incident(stage: .backlogWithoutRecords, bytes: 1024, afterAcceptance: 1024, pages: 3)
        var evidence = HistoryOffloadDataEvidence()
        evidence.observe(type: BandPacket.realtimeData)
        evidence.observe(type: BandPacket.metadata)
        original.dataRouteEvidence = evidence
        let encoded = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode(HistoryOffloadIncident.self, from: encoded), original)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "dataRouteEvidence")
        let restored = try JSONDecoder().decode(HistoryOffloadIncident.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(restored.dataRouteEvidence)
        XCTAssertEqual(restored.historicalFrames, 0)
        XCTAssertEqual(restored.reportedPages, 3)
    }

    func testSilentOffloadCooldownEscalatesAndRemainsBounded() {
        XCTAssertEqual(HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: -1), 90)
        XCTAssertEqual(HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: 0), 90)
        XCTAssertEqual(HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: 3), 90)
        XCTAssertEqual(HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: 6), 180)
        XCTAssertEqual(HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: 9), 360)
        XCTAssertEqual(HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: 12), 720)
        XCTAssertEqual(HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: 15), 900)
        XCTAssertEqual(HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: Int.max), 900)
    }

    func testSilentHistoryRequiresFreshLinkAfterConfirmedAbort() {
        XCTAssertTrue(HistorySyncPolicy.InitialDrainTimeout.firstFrame.reconnectAfterConfirmedAbort)
        XCTAssertTrue(HistorySyncPolicy.InitialDrainTimeout.firmwareResponse.reconnectAfterConfirmedAbort)
        XCTAssertFalse(HistorySyncPolicy.InitialDrainTimeout.rangeWrite.reconnectAfterConfirmedAbort)
        XCTAssertFalse(HistorySyncPolicy.InitialDrainTimeout.commandWrite.reconnectAfterConfirmedAbort)
        XCTAssertFalse(HistorySyncPolicy.InitialDrainTimeout.notificationReadiness.reconnectAfterConfirmedAbort)
    }

    func testRecoveryWaitsForMatchingAbortResponseAndATTWrite() {
        var abort = HistoryCommandExchange(sequence: 42)
        XCTAssertFalse(abort.receive(sequence: 41, success: true))
        XCTAssertTrue(abort.receive(sequence: 42, success: true))
        XCTAssertFalse(abort.isConfirmed)
        XCTAssertFalse(abort.receive(sequence: 42, success: false))
        abort.noteWrite()
        XCTAssertTrue(abort.isConfirmed)

        var rejected = HistoryCommandExchange(sequence: 43)
        rejected.noteWrite()
        XCTAssertTrue(rejected.receive(sequence: 43, success: false))
        XCTAssertFalse(rejected.isConfirmed)
    }

    func testHistoricalTrimAcknowledgementNeedsFirmwareSuccessAfterATTWrite() {
        var exchange = HistoryCommandExchange(sequence: 27)
        exchange.noteWrite()
        XCTAssertFalse(exchange.isConfirmed)
        XCTAssertFalse(exchange.receive(sequence: 26, success: true))
        XCTAssertFalse(exchange.isConfirmed)
        XCTAssertTrue(exchange.receive(sequence: 27, success: true))
        XCTAssertTrue(exchange.isConfirmed)
        XCTAssertFalse(exchange.receive(sequence: 27, success: true))
    }

    func testProgressHasNoInventedFractionBeforeWorkAndReportsStalls() {
        let began = Date(timeIntervalSince1970: 1000)
        let preparing = HistoryProgress(stage: .preparing, completed: 0, total: 0, reused: 0,
                                        startedAt: began, lastStepAt: began)
        XCTAssertNil(preparing.fraction)
        var hashing = preparing
        hashing.preparation = .sleepPeriods
        XCTAssertEqual(hashing.detail(now: began.addingTimeInterval(119)), "Checking sleep periods")
        XCTAssertEqual(hashing.detail(now: began.addingTimeInterval(120)), "Checking sleep periods. Last progress 120s ago.")
        XCTAssertNil(hashing.fraction)
        XCTAssertTrue(preparing.detail(now: began.addingTimeInterval(120)).contains("Last progress 120s ago"))
        let days = HistoryProgress(stage: .days, completed: 3, total: 6, reused: 0,
                                  startedAt: began, lastStepAt: began.addingTimeInterval(30))
        XCTAssertEqual(days.fraction, 0.5)
        XCTAssertTrue(days.detail(now: began.addingTimeInterval(30)).contains("about 1 min left"))
        let cached = HistoryProgress(stage: .days, completed: 3, total: 6, reused: 3,
                                    startedAt: began, lastStepAt: began.addingTimeInterval(30))
        XCTAssertFalse(cached.detail(now: began.addingTimeInterval(30)).contains("left"))
    }
    func testWarmEmptyDrainScopeRequiresExactImmediatePositiveCompletion() throws {
        let peer = UUID()
        let identity = ForegroundHistoryIntent.ReceiptIdentity(peer: peer, connectionGeneration: 3,
            historyGeneration: 9, clockRevision: 2)
        let receipt = ForegroundHistoryIntent.CleanReceipt(identity: identity, completedUptime: 100)
        let positive = WarmEmptyDrainScope.PositiveCompletion(receipt: receipt, checkpointSequence: 11)
        func scope(prior: WarmEmptyDrainScope.PositiveCompletion? = positive,
                   clean: ForegroundHistoryIntent.CleanReceipt? = receipt,
                   before: ForegroundHistoryIntent.ReceiptIdentity? = identity,
                   rawClean: Bool = true, now: TimeInterval = 101) -> WarmEmptyDrainScope? {
            WarmEmptyDrainScope.next(prior: prior, cleanReceipt: clean, beforeDrain: before,
                rawClean: rawClean, nowUptime: now)
        }
        let next = try XCTUnwrap(scope())
        XCTAssertTrue(next.matches(.init(peer: peer, connectionGeneration: 3, historyGeneration: 10, clockRevision: 2)))
        XCTAssertFalse(next.matches(identity))
        XCTAssertFalse(next.matches(.init(peer: UUID(), connectionGeneration: 3, historyGeneration: 10, clockRevision: 2)))
        XCTAssertFalse(next.matches(.init(peer: peer, connectionGeneration: 4, historyGeneration: 10, clockRevision: 2)))
        XCTAssertFalse(next.matches(.init(peer: peer, connectionGeneration: 3, historyGeneration: 10, clockRevision: 3)))
        XCTAssertFalse(next.matches(.init(peer: peer, connectionGeneration: 3, historyGeneration: 11, clockRevision: 2)))
        XCTAssertNil(scope(prior: nil)); XCTAssertNil(scope(clean: nil)); XCTAssertNil(scope(before: nil))
        XCTAssertNil(scope(rawClean: false)); XCTAssertNil(scope(now: .infinity))
        XCTAssertNil(scope(now: 99)); XCTAssertNil(scope(now: 100 + HistorySyncPolicy.recentEmptyFrontierMaxAgeSeconds + 1))
        XCTAssertNil(scope(prior: .init(receipt: receipt, checkpointSequence: 0)))
        XCTAssertNil(scope(prior: .init(receipt: receipt, checkpointSequence: UInt64.max)))
        let overflowIdentity = ForegroundHistoryIntent.ReceiptIdentity(peer: peer, connectionGeneration: 3,
            historyGeneration: Int.max, clockRevision: 2)
        let overflow = ForegroundHistoryIntent.CleanReceipt(identity: overflowIdentity, completedUptime: 100)
        XCTAssertNil(scope(prior: .init(receipt: overflow, checkpointSequence: 11),
            clean: overflow, before: overflowIdentity))
        let negativeIdentity = ForegroundHistoryIntent.ReceiptIdentity(peer: peer, connectionGeneration: 3,
            historyGeneration: -1, clockRevision: 2)
        let negative = ForegroundHistoryIntent.CleanReceipt(identity: negativeIdentity, completedUptime: 100)
        XCTAssertNil(scope(prior: .init(receipt: negative, checkpointSequence: 11),
            clean: negative, before: negativeIdentity))
        for acknowledged in [false, true] {
            for recheck in [false, true] {
                XCTAssertEqual(WarmEmptyDrainScope.mayQueryFinalFrontier(
                    acknowledgedNewZeroCheckpoint: acknowledged, hasWarmRecheck: recheck),
                    !acknowledged || recheck)
            }
        }
        for pages: Int? in [nil, -1, 0, 1] {
            for used: Int? in [nil, -1, 0, 1] {
                for confirmed in [false, true] {
                    XCTAssertEqual(WarmEmptyDrainScope.explicitZeroRange(confirmed: confirmed, pages: pages,
                        usedRecords: used), confirmed && pages == 0 && used == 0)
                }
            }
        }
    }

    func testCorrelatedZeroRangeObservationIgnoresOlderPositiveButRejectsAnyLaterPositive() {
        let peer = UUID()
        let identity = ForegroundHistoryIntent.ReceiptIdentity(peer: peer, connectionGeneration: 4,
            historyGeneration: 6, clockRevision: 2)
        var fence = EmptyRangeObservationFence()
        fence.noteStatusPages(3)
        let zero = fence.observeZeroRange(identity: identity, pages: 0, usedRecords: 0)
        XCTAssertNotNil(zero)
        XCTAssertTrue(fence.accepts(zero, identity: identity), "Old positive does not contradict newly correlated zero")
        fence.noteStatusPages(0)
        XCTAssertTrue(fence.accepts(zero, identity: identity))
        for pages: Int? in [nil, 0, 1] {
            for used: Int? in [nil, 0, 1] {
                XCTAssertEqual(fence.observeZeroRange(identity: identity, pages: pages, usedRecords: used) != nil,
                    pages == 0 && used == 0)
            }
        }
        XCTAssertFalse(fence.accepts(zero, identity: nil))
        for other in [
            ForegroundHistoryIntent.ReceiptIdentity(peer: UUID(), connectionGeneration: 4, historyGeneration: 6, clockRevision: 2),
            .init(peer: peer, connectionGeneration: 5, historyGeneration: 6, clockRevision: 2),
            .init(peer: peer, connectionGeneration: 4, historyGeneration: 7, clockRevision: 2),
            .init(peer: peer, connectionGeneration: 4, historyGeneration: 6, clockRevision: 3)
        ] { XCTAssertFalse(fence.accepts(zero, identity: other)) }
        // A positive can occur before SEND, while draining, or while the
        // serial completion read is in flight; all use the same live fence.
        fence.noteStatusPages(1)
        XCTAssertFalse(fence.accepts(zero, identity: identity))
        fence.noteStatusPages(0)
        XCTAssertFalse(fence.accepts(zero, identity: identity), "Later zero status alone cannot resurrect the older range")
        let newer = fence.observeZeroRange(identity: identity, pages: 0, usedRecords: 0)
        XCTAssertTrue(fence.accepts(newer, identity: identity))
        var exhausted = EmptyRangeObservationFence(positiveOrdinal: UInt64.max)
        let beforeOverflow = exhausted.observeZeroRange(identity: identity, pages: 0, usedRecords: 0)
        XCTAssertTrue(exhausted.accepts(beforeOverflow, identity: identity))
        exhausted.noteStatusPages(5)
        XCTAssertNil(exhausted.positiveOrdinal)
        XCTAssertNil(exhausted.observeZeroRange(identity: identity, pages: 0, usedRecords: 0))
        XCTAssertFalse(exhausted.accepts(beforeOverflow, identity: identity))
        exhausted.noteStatusPages(1)
        XCTAssertNil(exhausted.positiveOrdinal)
    }

    func testOffBodyPauseRequiresActualCorrelatedAuxiliaryEvidenceAndCurrentScope() {
        let peer = UUID()
        let identity = ForegroundHistoryIntent.ReceiptIdentity(peer: peer,
            connectionGeneration: 4, historyGeneration: 12, clockRevision: 3)
        var auxiliary = HistoryOffloadDataEvidence()
        auxiliary.observe(type: BandPacket.metadata)
        auxiliary.observe(type: BandPacket.consoleLog)
        auxiliary.observe(type: BandPacket.hardwareEvent)
        var metadataOnly = HistoryOffloadDataEvidence()
        metadataOnly.observe(type: BandPacket.metadata)
        var badWire = auxiliary
        badWire.recordReassembly(dropped: 1, bad: 0, unsupported: 0)
        var corruptWire = auxiliary
        corruptWire.recordReassembly(dropped: 0, bad: 1, unsupported: 0)
        var unsupportedWire = auxiliary
        unsupportedWire.recordReassembly(dropped: 0, bad: 0, unsupported: 1)
        var sensorWire = auxiliary
        sensorWire.observe(type: BandPacket.historicalData)
        func receipt(peerID: String = peer.uuidString, stage: HistoryOffloadIncident.Stage = .backlogWithoutRecords,
                     written: Bool = true, accepted: Bool = true, pages: Int? = 5,
                     afterAcceptance: Int = 4000, rejected: Int = 0, historical: Int = 0,
                     traffic: HistoryOffloadDataEvidence? = auxiliary,
                     acknowledged: Int? = 52, gaps: Int? = nil) -> HistoryOffloadIncident {
            .init(peerID: peerID, observedAt: Date(timeIntervalSince1970: 100),
                  firmware: nil, stage: stage, requestWritten: written, requestAccepted: accepted,
                  reportedPages: pages, dataBytesDuringPass: 4000, dataBytesAfterAcceptance: afterAcceptance,
                  rejectedDataCallbacks: rejected, historicalFrames: historical, dataRouteEvidence: traffic,
                  unverifiedSequenceGaps: gaps, confirmedScopedFrameCount: acknowledged)
        }
        func qualifies(_ incident: HistoryOffloadIncident, current: ForegroundHistoryIntent.ReceiptIdentity? = identity,
                       range: Bool = true, off: Bool = true, clean: Bool = true) -> Bool {
            OffBodyBacklogRetryLease.qualifies(incident: incident, identity: current,
                rangeConfirmed: range, explicitlyOffBody: off, otherwiseClean: clean)
        }
        XCTAssertTrue(qualifies(receipt()))
        for invalid in [receipt(peerID: UUID().uuidString), receipt(stage: .persistence),
                        receipt(written: false), receipt(accepted: false), receipt(pages: nil),
                        receipt(pages: 0), receipt(pages: -1), receipt(afterAcceptance: 0),
                        receipt(rejected: 1), receipt(historical: 1), receipt(traffic: nil),
                        receipt(traffic: metadataOnly), receipt(traffic: badWire),
                        receipt(traffic: corruptWire), receipt(traffic: unsupportedWire),
                        receipt(traffic: sensorWire), receipt(acknowledged: nil),
                        receipt(acknowledged: 0), receipt(gaps: 1)] {
            XCTAssertFalse(qualifies(invalid), "An ambiguous or unsafe offload must use the original recovery path")
        }
        XCTAssertFalse(qualifies(receipt(), current: nil))
        XCTAssertFalse(qualifies(receipt(), range: false))
        XCTAssertFalse(qualifies(receipt(), off: false))
        XCTAssertFalse(qualifies(receipt(), clean: false))
    }

    func testOffBodyRetryLeaseHasFixedDeadlineAndOnlyExactVerifiedWearCanReleaseEarly() throws {
        let peer = UUID()
        let identity = ForegroundHistoryIntent.ReceiptIdentity(peer: peer,
            connectionGeneration: 4, historyGeneration: 12, clockRevision: 3)
        let anchorID = UUID()
        func tick(_ value: UInt64) -> OffBodyBacklogRetryLease.WakeTick {
            .init(anchorID: anchorID, tick: value)
        }
        var lease = try XCTUnwrap(OffBodyBacklogRetryLease(identity: identity,
            nowUptime: 1000, silentFailures: 3, wakeAuthority: .init(floor: tick(100))))
        XCTAssertEqual(lease.deadlineUptime, 1000 + HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: 3))
        func decision(_ now: TimeInterval, _ current: ForegroundHistoryIntent.ReceiptIdentity? = identity,
                      incomplete: Bool = true) -> OffBodyBacklogRetryLease.Decision {
            lease.decision(identity: current, nowUptime: now, currentClock: tick(200),
                           stillIncompleteForSameReason: incomplete)
        }
        for _ in 0..<100 {
            XCTAssertEqual(decision(1005), .waiting)
            XCTAssertEqual(decision(lease.deadlineUptime - 0.001), .waiting)
        }
        XCTAssertEqual(decision(lease.deadlineUptime), .ready)
        XCTAssertEqual(decision(lease.deadlineUptime + 1), .ready)
        XCTAssertEqual(decision(999), .invalid)
        XCTAssertEqual(decision(.infinity), .invalid)
        XCTAssertEqual(decision(1005, nil), .invalid)
        XCTAssertEqual(decision(1005), .waiting,
                       "Presentation changes that do not qualify as a verified ON cannot mint a release")
        XCTAssertEqual(decision(1005, incomplete: false), .invalid)
        for stale in [
            ForegroundHistoryIntent.ReceiptIdentity(peer: UUID(), connectionGeneration: 4, historyGeneration: 12, clockRevision: 3),
            .init(peer: peer, connectionGeneration: 5, historyGeneration: 12, clockRevision: 3),
            .init(peer: peer, connectionGeneration: 4, historyGeneration: 13, clockRevision: 3),
            .init(peer: peer, connectionGeneration: 4, historyGeneration: 12, clockRevision: 4)
        ] {
            XCTAssertEqual(decision(1005, stale), .invalid)
            XCTAssertFalse(lease.noteVerifiedOn(identity: stale, measured: tick(110), current: tick(200)))
        }
        XCTAssertFalse(lease.noteVerifiedOn(identity: nil, measured: tick(110), current: tick(200)))
        XCTAssertFalse(lease.noteVerifiedOn(identity: identity, measured: tick(99), current: tick(200)))
        XCTAssertFalse(lease.noteVerifiedOn(identity: identity, measured: tick(100), current: tick(200)))
        XCTAssertFalse(lease.noteVerifiedOn(identity: identity, measured: tick(201), current: tick(200)))
        XCTAssertFalse(lease.noteVerifiedOn(identity: identity, measured: tick(110), current: nil))
        XCTAssertTrue(lease.noteVerifiedOn(identity: identity, measured: tick(110), current: tick(200)))
        XCTAssertFalse(lease.noteVerifiedOn(identity: identity, measured: tick(111), current: tick(200)),
                       "Repeated ON is not a new retry")
        XCTAssertEqual(decision(1005), .ready)
        let deadline = lease.deadlineUptime
        XCTAssertEqual(lease.decision(identity: identity, nowUptime: 1005,
            currentClock: nil, stillIncompleteForSameReason: true), .waiting)
        XCTAssertEqual(lease.decision(identity: identity, nowUptime: 1005,
            currentClock: .init(anchorID: UUID(), tick: 200), stillIncompleteForSameReason: true), .waiting)
        XCTAssertFalse(lease.noteExplicitOff(identity: nil, current: tick(120)))
        XCTAssertTrue(lease.noteExplicitOff(identity: identity, current: tick(120)))
        XCTAssertFalse(lease.noteExplicitOff(identity: identity, current: tick(120)),
                       "Repeated OFF at the same observed floor is not a new wait")
        XCTAssertEqual(lease.deadlineUptime, deadline, "Explicit OFF revokes release, never the fixed deadline")
        XCTAssertEqual(decision(1005), .waiting)
        XCTAssertFalse(lease.noteVerifiedOn(identity: identity, measured: tick(110), current: tick(200)))
        XCTAssertFalse(lease.noteVerifiedOn(identity: identity, measured: tick(120), current: tick(200)))
        XCTAssertEqual(decision(deadline), .ready)
        XCTAssertTrue(lease.noteVerifiedOn(identity: identity, measured: tick(121), current: tick(200)),
                      "A causally newer verified ON may release the same fixed wait again")
        XCTAssertNil(OffBodyBacklogRetryLease(identity: identity, nowUptime: .nan, silentFailures: 3))
        XCTAssertNil(OffBodyBacklogRetryLease(identity: identity, nowUptime: -1, silentFailures: 3))
    }

    func testOffBodyRetryClockFloorUsesExactAnchorAndNeverInventsMissingEvidence() throws {
        let peer = UUID()
        let scope = ExplicitOffEventFence.Scope(peer: peer, generation: 7, clockRevision: 4)
        var fence = ExplicitOffEventFence()
        XCTAssertNil(fence.retryWakeClockObservation(scope: scope, uptime: 1000))
        fence.noteClock(scope: scope, unix: 1_800_000_090, uptime: 990, plausible: true)
        let first = try XCTUnwrap(fence.retryWakeClockObservation(scope: scope, uptime: 998))
        let now = try XCTUnwrap(fence.retryWakeClockObservation(scope: scope, uptime: 1000))
        XCTAssertEqual(first.anchorID, now.anchorID)
        XCTAssertEqual(first.tick, UInt64(1_800_000_098) * 32768)
        XCTAssertEqual(now.tick, UInt64(1_800_000_100) * 32768)
        XCTAssertNil(fence.retryWakeClockObservation(scope: scope, uptime: .nan))
        XCTAssertNil(fence.retryWakeClockObservation(scope: scope, uptime: 989))
        XCTAssertNil(fence.retryWakeClockObservation(scope: nil, uptime: 1000))
        XCTAssertNil(fence.retryWakeClockObservation(scope: .init(peer: peer, generation: 8, clockRevision: 4), uptime: 1000))
        typealias WakeTick = OffBodyBacklogRetryLease.WakeTick
        let originalFloor = WakeTick(anchorID: first.anchorID, tick: first.tick)
        let current = WakeTick(anchorID: now.anchorID, tick: now.tick)
        let validOn = WakeTick(anchorID: now.anchorID, tick: UInt64(1_800_000_099) * 32768)
        var authority = OffBodyBacklogRetryLease.WakeAuthority(floor: originalFloor)
        XCTAssertFalse(authority.noteVerifiedOn(measured: originalFloor, current: current))
        XCTAssertTrue(authority.noteVerifiedOn(measured: validOn, current: current))
        XCTAssertTrue(authority.canRelease(current: current))
        fence.noteClock(scope: scope, unix: 1_800_000_100, uptime: 1000, plausible: true)
        let reanchored = try XCTUnwrap(fence.retryWakeClockObservation(scope: scope, uptime: 1001))
        XCTAssertNotEqual(reanchored.anchorID, first.anchorID)
        let newCurrent = WakeTick(anchorID: reanchored.anchorID, tick: reanchored.tick)
        XCTAssertFalse(authority.canRelease(current: newCurrent))
        XCTAssertTrue(authority.noteExplicitOff(current: newCurrent))
        XCTAssertNil(authority.floor)
        XCTAssertFalse(authority.noteVerifiedOn(measured: newCurrent, current: newCurrent))
        var noFloor = OffBodyBacklogRetryLease.WakeAuthority(floor: nil)
        XCTAssertFalse(noFloor.noteVerifiedOn(measured: validOn, current: current))
        XCTAssertFalse(noFloor.noteExplicitOff(current: current), "Missing initial evidence stays deadline-only")
        XCTAssertNil(noFloor.floor)
        fence.invalidateClock(uptime: 1002)
        XCTAssertNil(fence.retryWakeClockObservation(scope: scope, uptime: 1003))
    }

    func testCurrentZeroRangeWarningDoesNotAttributeOldPositiveIncidentToNewTransfer() {
        let incident = HistoryOffloadIncident(peerID: "synthetic", observedAt: Date(timeIntervalSince1970: 100),
            firmware: nil, stage: .backlogWithoutRecords, requestWritten: true, requestAccepted: true,
            reportedPages: 2, dataBytesDuringPass: 100, dataBytesAfterAcceptance: 100, rejectedDataCallbacks: 0,
            historicalFrames: 0)
        XCTAssertNil(HistorySyncWarningPresentation.incidentForCard(incident, incomplete: true,
            currentError: HistorySyncWarningPresentation.unverifiedZeroRange))
        XCTAssertNil(HistorySyncWarningPresentation.incidentForCard(incident, incomplete: true,
            currentError: HistorySyncWarningPresentation.unverifiedChangedZeroRange))
        XCTAssertEqual(HistorySyncWarningPresentation.incidentForCard(incident, incomplete: true,
            currentError: "Empty history transfer; archive freshness could not be verified. Saved records are retained."), incident)
        XCTAssertEqual(HistorySyncWarningPresentation.incidentForCard(incident, incomplete: true,
            currentError: nil), incident)
        XCTAssertNil(HistorySyncWarningPresentation.incidentForCard(incident, incomplete: false, currentError: nil))
        XCTAssertEqual(incident.reportedPages, 2, "The archived diagnostic is not mutated")
    }

    func testAuxiliaryOnlyWarningWaitsOnlyForTheExistingQualifiedRetryLease() throws {
        var receipt = incident(stage: .backlogWithoutRecords, bytes: 960, afterAcceptance: 960, pages: 4)
        var traffic = HistoryOffloadDataEvidence()
        traffic.observe(type: BandPacket.metadata)
        traffic.observe(type: BandPacket.consoleLog)
        traffic.observe(type: BandPacket.hardwareEvent)
        receipt.dataRouteEvidence = traffic
        receipt.confirmedScopedFrameCount = 3
        let error = OffBodyBacklogRetryLease.failureMessage

        let unverified = HistorySyncWarningPresentation.failureCard(
            incident: receipt, incomplete: true, currentError: error,
            qualifiedRetryWaiting: false, competingFailureEvidence: false)
        XCTAssertEqual(unverified.kind, .auxiliaryUnverified)
        XCTAssertEqual(unverified.title, "Sensor history still unverified")
        XCTAssertEqual(unverified.detail, error, "A specific label must not hide the actual failure")
        let advice = try XCTUnwrap(unverified.guidance)
        XCTAssertTrue(advice.contains("If the band is off wrist"))
        XCTAssertTrue(advice.contains("retry sync when available"))
        XCTAssertTrue(advice.contains("does not establish data loss"))
        XCTAssertFalse(advice.contains("will retry"), "No active lease means no promise of scheduled retry")

        let waiting = HistorySyncWarningPresentation.failureCard(
            incident: receipt, incomplete: true, currentError: error,
            qualifiedRetryWaiting: true, competingFailureEvidence: false)
        XCTAssertEqual(waiting.kind, .qualifiedRetryWait)
        XCTAssertEqual(waiting.title, "Waiting to retry band history")
        XCTAssertEqual(waiting.detail, error)
        let waitAdvice = try XCTUnwrap(waiting.guidance)
        XCTAssertTrue(waitAdvice.contains("reported off wrist during the last transfer"))
        XCTAssertTrue(waitAdvice.contains("Sensor history is still unverified"))
        XCTAssertTrue(waitAdvice.contains("normal sync checks"))
        XCTAssertFalse(waitAdvice.contains("currently off wrist"), "A historic observation is not current wear")
    }

    func testAuxiliaryWarningNeverMasksOtherFailuresOrAnOldIncident() {
        var receipt = incident(stage: .backlogWithoutRecords, bytes: 960, afterAcceptance: 960, pages: 4)
        var traffic = HistoryOffloadDataEvidence()
        traffic.observe(type: BandPacket.consoleLog)
        receipt.dataRouteEvidence = traffic
        receipt.confirmedScopedFrameCount = 2
        let error = OffBodyBacklogRetryLease.failureMessage
        let otherErrors: [String?] = [nil, "Raw history could not be saved.",
            "History sync stopped (band clock lost). Saved data is safe; retry to fetch the remaining records.",
            "History sync stopped (\(OffBodyBacklogRetryLease.failureReason); 3 history attempts without confirmed sensor-history progress; automatic retry cooldown 60s). Saved data is safe; retry to fetch the remaining records.",
            HistorySyncWarningPresentation.unverifiedZeroRange,
            HistorySyncWarningPresentation.unverifiedChangedZeroRange]
        for currentError in otherErrors {
            for waiting in [false, true] {
                let warning = HistorySyncWarningPresentation.failureCard(
                    incident: receipt, incomplete: true, currentError: currentError,
                    qualifiedRetryWaiting: waiting, competingFailureEvidence: false)
                XCTAssertEqual(warning.kind, .attention)
                XCTAssertEqual(warning.title, "History sync needs attention")
                XCTAssertEqual(warning.detail, currentError ?? "History is incomplete. The previous failure was retained locally.")
                XCTAssertNil(warning.guidance)
            }
        }
        for waiting in [false, true] {
            let competing = HistorySyncWarningPresentation.failureCard(
                incident: receipt, incomplete: true, currentError: error,
                qualifiedRetryWaiting: waiting, competingFailureEvidence: true)
            XCTAssertEqual(competing.kind, .attention)
            XCTAssertEqual(competing.detail, error)
            XCTAssertNil(competing.guidance)
            let complete = HistorySyncWarningPresentation.failureCard(
                incident: receipt, incomplete: false, currentError: error,
                qualifiedRetryWaiting: waiting, competingFailureEvidence: false)
            XCTAssertEqual(complete.kind, .attention)
            XCTAssertNil(complete.guidance)
            let absent = HistorySyncWarningPresentation.failureCard(
                incident: nil, incomplete: true, currentError: error,
                qualifiedRetryWaiting: waiting, competingFailureEvidence: false)
            XCTAssertEqual(absent.kind, .attention)
            XCTAssertNil(absent.guidance)
        }
    }

    func testUnqualifiedAuxiliaryIncidentsStayGenericFailures() {
        var auxiliary = HistoryOffloadDataEvidence()
        auxiliary.observe(type: BandPacket.consoleLog)
        var metadataOnly = HistoryOffloadDataEvidence()
        metadataOnly.observe(type: BandPacket.metadata)
        var badWire = auxiliary
        badWire.recordReassembly(dropped: 1, bad: 0, unsupported: 0)
        var corruptWire = auxiliary
        corruptWire.recordReassembly(dropped: 0, bad: 1, unsupported: 0)
        var unsupportedWire = auxiliary
        unsupportedWire.recordReassembly(dropped: 0, bad: 0, unsupported: 1)
        var sensorWire = auxiliary
        sensorWire.observe(type: BandPacket.historicalData)
        func receipt(stage: HistoryOffloadIncident.Stage = .backlogWithoutRecords,
                     written: Bool = true, accepted: Bool = true, pages: Int? = 4,
                     bytes: Int = 960, afterAcceptance: Int = 960, rejected: Int = 0,
                     historical: Int = 0, evidence: HistoryOffloadDataEvidence? = auxiliary,
                     acknowledged: Int? = 3, gaps: Int? = nil) -> HistoryOffloadIncident {
            .init(peerID: "fixture-peer", observedAt: Date(timeIntervalSince1970: 1000),
                  firmware: nil, stage: stage, requestWritten: written, requestAccepted: accepted,
                  reportedPages: pages, dataBytesDuringPass: bytes, dataBytesAfterAcceptance: afterAcceptance,
                  rejectedDataCallbacks: rejected, historicalFrames: historical, dataRouteEvidence: evidence,
                  unverifiedSequenceGaps: gaps, confirmedScopedFrameCount: acknowledged)
        }
        let error = OffBodyBacklogRetryLease.failureMessage
        for invalid in [receipt(stage: .persistence), receipt(stage: .firstFrame),
                        receipt(stage: .sequenceContinuity), receipt(stage: .burstVerification),
                        receipt(written: false), receipt(accepted: false), receipt(pages: nil),
                        receipt(pages: 0), receipt(pages: -1), receipt(bytes: 0),
                        receipt(afterAcceptance: 0), receipt(afterAcceptance: 961),
                        receipt(rejected: 1), receipt(historical: 1), receipt(evidence: nil),
                        receipt(evidence: metadataOnly), receipt(evidence: badWire),
                        receipt(evidence: corruptWire), receipt(evidence: unsupportedWire),
                        receipt(evidence: sensorWire), receipt(acknowledged: nil),
                        receipt(acknowledged: 0), receipt(gaps: 1)] {
            for waiting in [false, true] {
                let warning = HistorySyncWarningPresentation.failureCard(
                    incident: invalid, incomplete: true, currentError: error,
                    qualifiedRetryWaiting: waiting, competingFailureEvidence: false)
                XCTAssertEqual(warning.kind, .attention)
                XCTAssertEqual(warning.detail, error)
                XCTAssertNil(warning.guidance)
            }
        }
    }

    func testIncompleteNightResumesDespiteForegroundCooldown() {
        // Regression: a timed-out drain persisted an incomplete night whose
        // saved wake (06:08) preceded the real end (06:38). The foreground
        // cooldown must not suppress the recovery attempt on resume.
        let last = Date(timeIntervalSince1970: 1000)
        let justAttempted = last // 0s since last attempt: cooldown would block
        XCTAssertTrue(HistorySyncPolicy.shouldResumeIncompleteForeground(
            hasIncompleteHistory: true, now: justAttempted, lastAttempt: last))
        // Without an incomplete night, the foreground cooldown still applies.
        XCTAssertFalse(HistorySyncPolicy.shouldResumeIncompleteForeground(
            hasIncompleteHistory: false, now: justAttempted, lastAttempt: last))
        // After the cooldown elapses, a normal foreground sync resumes anyway.
        XCTAssertTrue(HistorySyncPolicy.shouldResumeIncompleteForeground(
            hasIncompleteHistory: false, now: last.addingTimeInterval(90), lastAttempt: last))
    }
    func testFirstEndSleepRefreshesStaleHistoryButNeverDuplicatesRecentPulls() {
        let now = Date(timeIntervalSince1970: 10_000)
        func due(_ tail: Int?, _ attempt: TimeInterval?, acknowledged: Bool = false) -> Bool {
            HistorySyncPolicy.shouldRefreshForManualSleepEnd(
                now: now, latestRetainedUnix: tail,
                lastAttempt: attempt.map { now.addingTimeInterval(-$0) },
                alreadyAcknowledged: acknowledged
            )
        }
        XCTAssertTrue(due(9_000, 91))
        XCTAssertTrue(due(9_910, 90))
        XCTAssertTrue(due(nil, nil))
        XCTAssertFalse(due(9_911, 91))
        XCTAssertFalse(due(10_001, 91))
        XCTAssertFalse(due(9_000, 89))
        XCTAssertFalse(due(nil, 0))
        XCTAssertFalse(due(9_000, nil, acknowledged: true))
    }

    func testAutomaticSyncBackoffNeverDelaysManualOrForegroundSync() {
        let last = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(899), lastAttempt: last))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(900), lastAttempt: last))
        XCTAssertFalse(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(900), lastAttempt: last, emptyStreak: 8))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(3600), lastAttempt: last, emptyStreak: 8))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last, lastAttempt: last, manual: true, emptyStreak: 8))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last.addingTimeInterval(90), lastAttempt: last,
                                                 foreground: true, emptyStreak: 8))
        XCTAssertTrue(HistorySyncPolicy.shouldSync(now: last, lastAttempt: nil))
    }
    func testBacklogContinuationRequiresProgressAndHasHardStop() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertTrue(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 8000, previous: 7000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: false, sealedAndAcknowledged: true, newestInserted: 8000, previous: 7000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 8000, previous: 8000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: nil, previous: 7000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 8000, previous: 7000, attempts: HistorySyncPolicy.maximumContinuationAttempts, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 9900, previous: 7000, attempts: 0, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 11_000, previous: 7000, attempts: 0, now: now))
    }
    func testClockLossRequiresSynchronizationFromTheSameBand() {
        let first = UUID()
        let second = UUID()
        var gate = HistoryClockGate()
        let originalRevision = gate.revision
        gate.noteLoss(on: first)
        XCTAssertNotEqual(gate.revision, originalRevision)
        XCTAssertFalse(gate.permitsHistory(on: first))
        XCTAssertTrue(gate.permitsHistory(on: second))
        gate.noteLoss(on: second)
        XCTAssertFalse(gate.permitsHistory(on: first))
        XCTAssertFalse(gate.permitsHistory(on: second))
        gate.noteSynchronization(on: second)
        XCTAssertTrue(gate.permitsHistory(on: second))
        XCTAssertFalse(gate.permitsHistory(on: first))
        gate.noteSynchronization(on: first)
        XCTAssertTrue(gate.permitsHistory(on: first))
        XCTAssertNotEqual(gate.revision, originalRevision, "Old continuation work stays invalid after RTC recovery")
    }
    func testContinuationBeyondOldThreePassLimitStillRequiresProgress() {
        let now = Date(timeIntervalSince1970: 50_000)
        XCTAssertTrue(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true,
            newestInserted: 8_000, previous: 7_000, attempts: 3, now: now))
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true,
            newestInserted: 8_000, previous: 8_000, attempts: 3, now: now))
    }

    func testContinuationRequiresASealedAndAcknowledgedPass() {
        let now = Date(timeIntervalSince1970: 50_000)
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: false,
            newestInserted: 2_000, previous: 1_000, attempts: 0, now: now))
    }

    func testContinuationBudgetRemainsBoundedWhileDurableRowsAdvance() {
        let now = Date(timeIntervalSince1970: 50_000)
        var frontier: Int? = 1_000
        for attempt in 0..<HistorySyncPolicy.maximumContinuationAttempts {
            let committed = 2_000 + attempt * 1_000
            XCTAssertTrue(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: committed,
                previous: frontier, attempts: attempt, now: now))
            frontier = committed
        }
        XCTAssertFalse(HistorySyncPolicy.shouldContinue(timedOut: true, sealedAndAcknowledged: true, newestInserted: 2_000 + HistorySyncPolicy.maximumContinuationAttempts * 1_000,
            previous: frontier, attempts: HistorySyncPolicy.maximumContinuationAttempts, now: now))
    }
}
