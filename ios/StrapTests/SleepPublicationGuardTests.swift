import XCTest
@testable import Strap

/// Deterministic regression coverage for same-tail publication ordering,
/// morning trigger coalescing, external-vs-internal retry separation,
/// background/foreground work preservation, recovery timer cancellation,
/// score-only generation tracking, and session-protection handling.
/// Every input is a synthetic value; no private recording is used.
/// These tests have NOT been compiled or executed in this offline environment.
final class SleepPublicationGuardTests: XCTestCase {
    private let tail = 1_796_511_900

    // MARK: - P1: Full-Recalculation Publication & Stale-Tail Guard

    func testUnchangedRecalculationPublishes() {
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: false, tailStale: false,
            retainedAdvanced: false, retryAttempts: 0), .publish)
    }

    func testSameTailCalendarChangeIsBoundedAndSameZoneIsNotStale() throws {
        var captured = Calendar(identifier: .gregorian)
        captured.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        var changed = captured
        changed.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        XCTAssertFalse(SleepPublicationGuard.calendarChanged(captured: captured, current: captured))
        XCTAssertTrue(SleepPublicationGuard.calendarChanged(captured: captured, current: changed))
        var changedIdentifier = Calendar(identifier: .buddhist)
        changedIdentifier.timeZone = captured.timeZone
        XCTAssertTrue(SleepPublicationGuard.calendarChanged(captured: captured, current: changedIdentifier))
        let drift = SleepPublicationGuard.calendarChanged(captured: captured, current: changed)
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: drift, tailStale: false,
            retainedAdvanced: false, retryAttempts: 0), .retryFromFreshSnapshot)
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: drift, tailStale: false,
            retainedAdvanced: false, retryAttempts: SleepPublicationGuard.maxFullRecalcRetries), .deferToNextTrigger)
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: SleepPublicationGuard.calendarChanged(captured: changed, current: changed),
            tailStale: false, retainedAdvanced: false, retryAttempts: 1), .publish)
    }

    func testSameTailMorningPublicationBlocksOlderFullResult() {
        // Morning publishes a completed session at the same tail, so the tail check passes.
        let tailStale = SleepReliabilityV5.isStaleRecalculation(
            resultTail: tail, shownTail: tail, morningTail: tail)
        XCTAssertFalse(tailStale, "precondition: this is the case the tail comparison misses")
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: true, tailStale: tailStale,
            retainedAdvanced: false, retryAttempts: 0), .retryFromFreshSnapshot)
    }

    func testOlderFullResultNeverOverwritesNewerMorningResult() {
        // Scripted sequence: capture generation 0, morning publishes generation 1
        // at the same tail, the old result completes, a fresh calculation captures 1.
        var generation = 0
        let captured = generation
        generation += 1
        let first = SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: generation != captured,
            tailStale: SleepReliabilityV5.isStaleRecalculation(resultTail: tail, shownTail: tail, morningTail: tail),
            retainedAdvanced: false, retryAttempts: 0)
        XCTAssertNotEqual(first, .publish, "older result must not be published")

        let freshCapture = generation
        let second = SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: generation != freshCapture,
            tailStale: false, retainedAdvanced: false, retryAttempts: 1)
        XCTAssertEqual(second, .publish)
    }

    func testNewerMorningTailWithoutRetainedAdvanceDefersAsBefore() {
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: false, tailStale: true,
            retainedAdvanced: false, retryAttempts: 0), .deferToNextTrigger)
    }

    func testStaleTailWithGenerationChangeDefersWhenRetainedHasNotAdvancedEnough() {
        // Morning published a newer tail (+600 s) AND advanced generation, while
        // retained history only partially hydrated (+300 s). Retrying cannot pass
        // the staleness check yet, so full recalc must defer instead of thrashing.
        let resultTail = tail
        let morningTail = tail + 600
        let partialRetainedTail = tail + 300
        let tailStale = SleepReliabilityV5.isStaleRecalculation(
            resultTail: resultTail, shownTail: tail, morningTail: morningTail)
        XCTAssertTrue(tailStale)
        let retainedCanResolve = SleepPublicationGuard.retainedTailCanResolveStaleResult(
            resultTail: resultTail, retainedTail: partialRetainedTail,
            shownTail: tail, morningTail: morningTail)
        XCTAssertFalse(retainedCanResolve)
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: true, tailStale: tailStale,
            retainedAdvanced: retainedCanResolve, retryAttempts: 0), .deferToNextTrigger)
    }

    func testRetainedAdvanceReachingMorningTailRetriesUpToCap() {
        let resultTail = tail
        let morningTail = tail + 600
        let caughtUpRetainedTail = tail + 600
        XCTAssertTrue(SleepPublicationGuard.retainedTailCanResolveStaleResult(
            resultTail: resultTail, retainedTail: caughtUpRetainedTail,
            shownTail: tail, morningTail: morningTail))
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: true, tailStale: true,
            retainedAdvanced: true, retryAttempts: 0), .retryFromFreshSnapshot)
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: false, tailStale: true,
            retainedAdvanced: true, retryAttempts: SleepPublicationGuard.maxFullRecalcRetries),
            .deferToNextTrigger)
    }

    func testRepeatedSameTailChangesAreBoundedNotInfinite() {
        var retries = 0
        var decision = SleepPublicationGuard.FullResultDecision.publish
        for attempt in 0..<50 {
            decision = SleepPublicationGuard.fullResultDecision(
                sleepGenerationChanged: true, tailStale: false,
                retainedAdvanced: false, retryAttempts: attempt)
            guard decision == .retryFromFreshSnapshot else { break }
            retries += 1
        }
        XCTAssertEqual(retries, SleepPublicationGuard.maxFullRecalcRetries)
        XCTAssertEqual(decision, .deferToNextTrigger)
    }

    func testFullRecalcRetryBudgetResetsForIndependentExternalEpisodes() {
        // Internal retry preserves the incremented attempt counter.
        XCTAssertEqual(SleepPublicationGuard.initialFullRecalcRetryAttempts(
            isInternalRetry: true, currentAttempts: 2), 2)
        // Independent external recalculation (e.g. after cancellation or revision mismatch)
        // resets to 0 instead of inheriting stale attempts.
        XCTAssertEqual(SleepPublicationGuard.initialFullRecalcRetryAttempts(
            isInternalRetry: false, currentAttempts: 2), 0)
        XCTAssertEqual(SleepPublicationGuard.initialFullRecalcRetryAttempts(
            isInternalRetry: false, currentAttempts: SleepPublicationGuard.maxFullRecalcRetries), 0)
    }

    // MARK: - P2: Score-Only & Meaningful Generation Tracking

    func testScoreOnlyMorningPublicationAdvancesGenerationAndRejectsOlderFullResult() {
        // Same tail and identical summary, but score/recovery state changed.
        var generation = 0
        let capturedByFull = generation
        if SleepPublicationGuard.shouldAdvanceSleepGeneration(
            summaryChanged: false, scoreOrRecoveryChanged: true
        ) {
            generation += 1
        }
        XCTAssertEqual(generation, 1)
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: generation != capturedByFull,
            tailStale: false, retainedAdvanced: false, retryAttempts: 0),
            .retryFromFreshSnapshot)
    }

    func testNoOpMorningPublicationDoesNotAdvanceGeneration() {
        var generation = 4
        let capturedByFull = generation
        if SleepPublicationGuard.shouldAdvanceSleepGeneration(
            summaryChanged: false, scoreOrRecoveryChanged: false
        ) {
            generation += 1
        }
        XCTAssertEqual(generation, 4)
        XCTAssertEqual(SleepPublicationGuard.fullResultDecision(
            sleepGenerationChanged: generation != capturedByFull,
            tailStale: false, retainedAdvanced: false, retryAttempts: 0),
            .publish)
    }

    // MARK: - P3: Morning Trigger Coalescing & Manual End Sleep Separation

    func testRunningNonForcedTriggerInsideCooldownIsCoalescedNotDropped() {
        let t0 = Date(timeIntervalSince1970: 1_796_500_000)
        let cooldownOpen = SleepReliabilityV5.shouldRunBoundedMorningPass(
            reason: "durable_chunk", force: false, now: t0.addingTimeInterval(3), lastPassAt: t0,
            cachedToday: true, publicationPending: true, hasSleepAnalysis: true, hasRecoveryNight: true)
        XCTAssertFalse(cooldownOpen, "precondition: the cooldown alone would have dropped this trigger")
        let needed = SleepPublicationGuard.morningPassStillNeeded(
            cachedToday: true, publicationPending: true, hasSleepAnalysis: true, hasRecoveryNight: true)
        XCTAssertEqual(SleepPublicationGuard.morningTriggerAction(
            running: true, force: false, needed: needed, cooldownOpen: cooldownOpen), .coalesce)
    }

    func testIdleNonForcedTriggerRespectsCooldownAndNeeded() {
        XCTAssertEqual(SleepPublicationGuard.morningTriggerAction(
            running: false, force: false, needed: true, cooldownOpen: false), .drop)
        XCTAssertEqual(SleepPublicationGuard.morningTriggerAction(
            running: false, force: false, needed: false, cooldownOpen: true), .drop)
        XCTAssertEqual(SleepPublicationGuard.morningTriggerAction(
            running: false, force: false, needed: true, cooldownOpen: true), .start)
    }

    func testMorningPassStillNeededTruthTable() {
        XCTAssertFalse(SleepPublicationGuard.morningPassStillNeeded(
            cachedToday: true, publicationPending: false, hasSleepAnalysis: true, hasRecoveryNight: true))
        XCTAssertTrue(SleepPublicationGuard.morningPassStillNeeded(
            cachedToday: false, publicationPending: false, hasSleepAnalysis: true, hasRecoveryNight: true))
        XCTAssertTrue(SleepPublicationGuard.morningPassStillNeeded(
            cachedToday: true, publicationPending: true, hasSleepAnalysis: true, hasRecoveryNight: true))
        XCTAssertTrue(SleepPublicationGuard.morningPassStillNeeded(
            cachedToday: true, publicationPending: false, hasSleepAnalysis: false, hasRecoveryNight: true))
        XCTAssertTrue(SleepPublicationGuard.morningPassStillNeeded(
            cachedToday: true, publicationPending: false, hasSleepAnalysis: true, hasRecoveryNight: false))
    }

    func testPublishedStateDoesNotRerunWhileRunning() {
        let needed = SleepPublicationGuard.morningPassStillNeeded(
            cachedToday: true, publicationPending: false, hasSleepAnalysis: true, hasRecoveryNight: true)
        XCTAssertFalse(needed)
        XCTAssertEqual(SleepPublicationGuard.morningTriggerAction(
            running: true, force: false, needed: needed, cooldownOpen: true), .drop)
    }

    func testForcedTriggersStartOrCoalesceAndNeverDrop() {
        XCTAssertEqual(SleepPublicationGuard.morningTriggerAction(
            running: false, force: true, needed: false, cooldownOpen: false), .start)
        XCTAssertEqual(SleepPublicationGuard.morningTriggerAction(
            running: true, force: true, needed: false, cooldownOpen: false), .coalesce)
    }

    func testAutomaticAndManualRetryBounds() {
        XCTAssertEqual(SleepPublicationGuard.morningRetryDecision(reason: "durable_chunk", attempts: 0), .rerun)
        XCTAssertEqual(SleepPublicationGuard.morningRetryDecision(reason: "durable_chunk", attempts: 2), .rerun)
        XCTAssertEqual(SleepPublicationGuard.morningRetryDecision(reason: "durable_chunk", attempts: 3), .capped)
        XCTAssertEqual(SleepPublicationGuard.morningRetryDecision(reason: "manual_end", attempts: 5), .rerun)
        XCTAssertEqual(SleepPublicationGuard.morningRetryDecision(reason: "manual_end", attempts: 6), .capped)
        XCTAssertEqual(SleepPublicationGuard.morningRetryDecision(reason: "manual_correction", attempts: 5), .rerun)
        XCTAssertEqual(SleepPublicationGuard.morningRetryDecision(reason: "manual_correction", attempts: 6), .capped)
    }

    func testEndSleepPriorityIsPreservedWhenCoalescing() {
        XCTAssertEqual(SleepReliabilityV5.prioritizedMorningReason(
            existing: "manual_end", incoming: "durable_chunk"), "manual_end")
        XCTAssertEqual(SleepReliabilityV5.prioritizedMorningReason(
            existing: "durable_chunk", incoming: "manual_end"), "manual_end")
    }

    func testCoalescedExternalManualEndStartsFreshEligibleEpisodeEvenAfterExhaustion() {
        // Even if the running pass was already at the retry cap (attempt 6) and
        // prior recovery episodes were exhausted, a coalesced external manual_end
        // starts a fresh episode (retryAttempt 0) rather than being capped immediately.
        XCTAssertTrue(SleepPublicationGuard.isExternalTrigger(reason: "manual_end", retryAttempt: 0))
        XCTAssertFalse(SleepPublicationGuard.isExternalTrigger(reason: "manual_end", retryAttempt: 1))
        XCTAssertFalse(SleepPublicationGuard.isExternalTrigger(
            reason: SleepPublicationGuard.recoveryReason, retryAttempt: 0))

        let deferred = SleepPublicationGuard.deferredMorningAction(
            foregroundActive: true,
            pendingReason: "manual_end",
            pendingIsExternal: true,
            currentAttempts: SleepPublicationGuard.maxManualMorningRetries
        )
        XCTAssertEqual(deferred, .startFreshExternal(reason: "manual_end"))
    }

    func testCoalescedInternalRetryStillHonorsRetryCapAndArmsRecovery() {
        // Internal invalidation (pendingIsExternal: false) at attempt 3 caps and arms recovery.
        // This also governs the defensive idle path in requestMorningRetry.
        let deferred = SleepPublicationGuard.deferredMorningAction(
            foregroundActive: true,
            pendingReason: "durable_chunk",
            pendingIsExternal: false,
            currentAttempts: SleepPublicationGuard.maxAutomaticMorningRetries
        )
        XCTAssertEqual(deferred, .capAndRecover(reason: "durable_chunk"))
    }

    func testRecoveryReasonCannotBeTreatedAsExternalInDeferredAction() {
        let deferred = SleepPublicationGuard.deferredMorningAction(
            foregroundActive: true,
            pendingReason: SleepPublicationGuard.recoveryReason,
            pendingIsExternal: true,
            currentAttempts: SleepPublicationGuard.maxAutomaticMorningRetries
        )
        XCTAssertEqual(deferred, .capAndRecover(reason: SleepPublicationGuard.recoveryReason))
    }

    // MARK: - P4: Background / Foreground Preservation & Obsolete Recovery Cancellation

    func testBackgroundSuspensionPreservesPendingManualEndAndRunsOnForegroundReturn() {
        // 1. Running pass ends while backgrounded with pending external manual_end.
        let deferredWhileBackgrounded = SleepPublicationGuard.deferredMorningAction(
            foregroundActive: false,
            pendingReason: "manual_end",
            pendingIsExternal: true,
            currentAttempts: 3
        )
        XCTAssertEqual(deferredWhileBackgrounded, .preserveForForeground)

        // 2. App returns to foreground and triggers non-forced "foreground" pass inside cooldown.
        let prioritized = SleepReliabilityV5.prioritizedMorningReason(
            existing: "manual_end", incoming: "foreground")
        let merged = SleepPublicationGuard.mergePreservedMorningTrigger(
            hasPendingPreserved: true,
            prioritizedPreservedReason: prioritized,
            preservedIsExternal: true,
            incomingReason: "foreground",
            incomingForce: false,
            incomingRetryAttempt: 0
        )
        XCTAssertEqual(merged, SleepPublicationGuard.MergedMorningTrigger(
            reason: "manual_end", force: true, retryAttempt: 0, isExternal: true))
        // Because force is elevated to true, cooldown cannot drop the resumed manual_end.
        XCTAssertEqual(SleepPublicationGuard.morningTriggerAction(
            running: false, force: merged.force, needed: false, cooldownOpen: false), .start)
    }

    func testRecoveryTimerFiringWhileBackgroundedIsPreservedForForeground() {
        XCTAssertTrue(SleepPublicationGuard.shouldPreserveWhenBackgrounded(
            reason: SleepPublicationGuard.recoveryReason, force: true, retryAttempt: 0))
        XCTAssertTrue(SleepPublicationGuard.shouldPreserveWhenBackgrounded(
            reason: "manual_end", force: false, retryAttempt: 0))
        XCTAssertFalse(SleepPublicationGuard.shouldPreserveWhenBackgrounded(
            reason: "durable_chunk", force: false, retryAttempt: 0))

        let merged = SleepPublicationGuard.mergePreservedMorningTrigger(
            hasPendingPreserved: true,
            prioritizedPreservedReason: SleepReliabilityV5.prioritizedMorningReason(
                existing: SleepPublicationGuard.recoveryReason, incoming: "foreground"),
            preservedIsExternal: false,
            incomingReason: "foreground",
            incomingForce: false,
            incomingRetryAttempt: 0
        )
        XCTAssertTrue(merged.force)
        XCTAssertTrue(merged.isExternal)
        XCTAssertEqual(merged.retryAttempt, 0)
    }

    func testIdleNoPreservedWorkLeavesIncomingTriggerUnchanged() {
        let merged = SleepPublicationGuard.mergePreservedMorningTrigger(
            hasPendingPreserved: false,
            prioritizedPreservedReason: nil,
            preservedIsExternal: false,
            incomingReason: "durable_chunk",
            incomingForce: false,
            incomingRetryAttempt: 0
        )
        XCTAssertEqual(merged, SleepPublicationGuard.MergedMorningTrigger(
            reason: "durable_chunk", force: false, retryAttempt: 0, isExternal: true))
    }

    // MARK: - P5: Session-Protection Rejection (No Retry Storm)

    func testSessionProtectionRejectionStopsWithoutRetryStorm() {
        XCTAssertEqual(SleepPublicationGuard.morningFailureAction(for: .transientInvalidation),
                       .requestRetry)
        XCTAssertEqual(SleepPublicationGuard.morningFailureAction(for: .sessionProtectionRejected),
                       .stopWithoutRetry)
    }

    // MARK: - P6: Recovery Schedule & Bounded Retry-Episode Arithmetic

    func testRecoveryBudgetIsBoundedAndDelaysGrow() {
        XCTAssertTrue(SleepPublicationGuard.recoveryAllowed(episodes: 0))
        XCTAssertTrue(SleepPublicationGuard.recoveryAllowed(episodes: 2))
        XCTAssertFalse(SleepPublicationGuard.recoveryAllowed(episodes: 3))
        XCTAssertEqual(SleepPublicationGuard.recoveryDelaySeconds(episode: -1), 30)
        XCTAssertEqual(SleepPublicationGuard.recoveryDelaySeconds(episode: 0), 30)
        XCTAssertEqual(SleepPublicationGuard.recoveryDelaySeconds(episode: 1), 60)
        XCTAssertEqual(SleepPublicationGuard.recoveryDelaySeconds(episode: 2), 120)
        XCTAssertEqual(SleepPublicationGuard.recoveryDelaySeconds(episode: 99), 120)
    }

    func testRecoveryReasonIsAutomaticNotManual() {
        XCTAssertEqual(SleepPublicationGuard.morningRetryDecision(
            reason: SleepPublicationGuard.recoveryReason, attempts: 3), .capped)
    }

    func testPermanentInvalidationTerminatesWithBoundedPasses() {
        // 1 external automatic episode of 4 passes, plus 3 recovery episodes of 4 passes each = 16.
        let outcome = MorningLaneModel.runInvalidationEpisode(
            externalReason: "durable_chunk", invalidations: Int.max)
        XCTAssertEqual(outcome.recoveries, SleepPublicationGuard.maxRecoveryEpisodes)
        XCTAssertEqual(outcome.passes, 4 * (1 + SleepPublicationGuard.maxRecoveryEpisodes))
        XCTAssertTrue(outcome.exhausted)
    }

    func testManualEndPermanentInvalidationIsBoundedByManualThenAutomaticRecoveryLimits() {
        // Episode 0 ("manual_end"): 6 retries + 1 initial = 7 passes.
        // Recovery episodes 1...3 ("capped_recovery"): 3 * (3 retries + 1 initial) = 12 passes.
        // Total = 19 passes (v2 mistakenly asserted 7 * 4 = 28).
        let outcome = MorningLaneModel.runInvalidationEpisode(
            externalReason: "manual_end", invalidations: Int.max)
        let expectedPasses = (SleepPublicationGuard.maxManualMorningRetries + 1)
            + SleepPublicationGuard.maxRecoveryEpisodes * (SleepPublicationGuard.maxAutomaticMorningRetries + 1)
        XCTAssertEqual(outcome.passes, expectedPasses)
        XCTAssertEqual(outcome.passes, 19)
        XCTAssertEqual(outcome.recoveries, SleepPublicationGuard.maxRecoveryEpisodes)
        XCTAssertTrue(outcome.exhausted)
    }

    func testTransientInvalidationRecoversWithoutRecoveryArming() {
        let outcome = MorningLaneModel.runInvalidationEpisode(
            externalReason: "durable_chunk", invalidations: 2)
        XCTAssertEqual(outcome, MorningLaneModel.Outcome(
            passes: 3, recoveries: 0, exhausted: false, activeRecoveryTimers: 0))
    }

    func testCapExhaustionArmsRecoveryWhichThenAcceptsAndCancelsObsoleteTimer() {
        // Four consecutive invalidations exhaust the automatic episode (attempts 0, 1, 2, 3);
        // the first recovery pass is accepted and cancels any further scheduled recovery.
        let outcome = MorningLaneModel.runInvalidationEpisode(
            externalReason: "durable_chunk", invalidations: 4)
        XCTAssertEqual(outcome, MorningLaneModel.Outcome(
            passes: 5, recoveries: 1, exhausted: false, activeRecoveryTimers: 0))
    }

    func testSessionProtectionRejectionTerminatesInSinglePassInModel() {
        let outcome = MorningLaneModel.runSessionProtectionRejection(reason: "manual_end")
        XCTAssertEqual(outcome, MorningLaneModel.Outcome(
            passes: 1, recoveries: 0, exhausted: false, activeRecoveryTimers: 0))
    }

    func testAcceptedPublicationInvalidatesObsoleteRecoveryTimerToken() {
        var model = MorningLaneModel()
        // Exhaust automatic episode -> arms recovery timer with token 1.
        model.armRecovery()
        let obsoleteToken = model.recoveryToken
        XCTAssertEqual(model.recoveryEpisodes, 1)
        XCTAssertTrue(model.hasPendingRecoveryTimer)

        // An accepted publication cancels the timer and advances the token.
        model.acceptPublication(summaryChanged: false, scoreOrRecoveryChanged: true)
        XCTAssertEqual(model.recoveryEpisodes, 0)
        XCTAssertFalse(model.hasPendingRecoveryTimer)
        XCTAssertEqual(model.sleepPublicationGeneration, 1)

        // Late-firing obsolete work item is ignored because its token no longer matches.
        XCTAssertFalse(model.fireRecoveryTimer(token: obsoleteToken))
    }

    func testManualEndAfterRecoveryExhaustionResetsEpisodesAndRunsFresh() {
        var model = MorningLaneModel()
        // Exhaust all 3 recovery episodes from an earlier automatic failure.
        model.armRecovery()
        model.armRecovery()
        model.armRecovery()
        XCTAssertFalse(SleepPublicationGuard.recoveryAllowed(episodes: model.recoveryEpisodes))

        // External manual_end coalesces while an automatic pass is at attempt 3.
        let action = SleepPublicationGuard.deferredMorningAction(
            foregroundActive: true,
            pendingReason: "manual_end",
            pendingIsExternal: true,
            currentAttempts: SleepPublicationGuard.maxAutomaticMorningRetries
        )
        XCTAssertEqual(action, .startFreshExternal(reason: "manual_end"))

        model.startExternalEpisode(reason: "manual_end")
        XCTAssertEqual(model.recoveryEpisodes, 0)
        XCTAssertFalse(model.hasPendingRecoveryTimer)
        XCTAssertTrue(SleepPublicationGuard.recoveryAllowed(episodes: model.recoveryEpisodes))
    }

    func testValueEqualityGenerationGuardPreventsStaleOverwriteAndSpuriousFullRecalcAborts() {
        let initialRecovery = DayMetrics(
            dateKey: "2026-12-08",
            state: "sleep",
            restingHR: 56,
            lnRMSSD: 3.95,
            hrvWindowSeconds: 300,
            sleepHours: 6.5,
            sleepStartUnix: 1_765_148_400,
            sleepEndUnix: 1_765_171_799,
            strain: nil,
            steps: nil,
            sleepDurationReliable: true
        )
        let refinedRecovery = DayMetrics(
            dateKey: initialRecovery.dateKey,
            state: initialRecovery.state,
            restingHR: 53,
            lnRMSSD: 4.12,
            hrvWindowSeconds: initialRecovery.hrvWindowSeconds,
            sleepHours: initialRecovery.sleepHours,
            sleepStartUnix: initialRecovery.sleepStartUnix,
            sleepEndUnix: initialRecovery.sleepEndUnix,
            strain: initialRecovery.strain,
            steps: initialRecovery.steps,
            sleepDurationReliable: initialRecovery.sleepDurationReliable
        )

        // 1. Value refinement on an already non-nil immediateRecoveryDay must advance sleepPublicationGeneration
        //    so a concurrent same-tail full-history pass begun earlier cannot overwrite it.
        let changedWhenRecoveryRefined = initialRecovery != refinedRecovery
        XCTAssertTrue(changedWhenRecoveryRefined)
        XCTAssertTrue(
            SleepPublicationGuard.shouldAdvanceSleepGeneration(
                summaryChanged: false,
                scoreOrRecoveryChanged: changedWhenRecoveryRefined
            )
        )
        XCTAssertEqual(
            SleepPublicationGuard.fullResultDecision(
                sleepGenerationChanged: true,
                tailStale: false,
                retainedAdvanced: false,
                retryAttempts: 0
            ),
            .retryFromFreshSnapshot
        )

        // 2. Identical estimatedSleepPerformance re-evaluation (78.0 == 78.0) must not spuriously advance generation.
        let prevEstimated: Double? = 78.0
        let nextEstimated: Double? = 78.0
        let changedWhenIdentical = (prevEstimated != nextEstimated) || (initialRecovery != initialRecovery)
        XCTAssertFalse(changedWhenIdentical)
        XCTAssertFalse(
            SleepPublicationGuard.shouldAdvanceSleepGeneration(
                summaryChanged: false,
                scoreOrRecoveryChanged: changedWhenIdentical
            )
        )
        XCTAssertEqual(
            SleepPublicationGuard.fullResultDecision(
                sleepGenerationChanged: false,
                tailStale: false,
                retainedAdvanced: false,
                retryAttempts: 0
            ),
            .publish
        )
    }
}

// MARK: - Deterministic Lane Model

/// Exercises BandLink's retry, recovery-token cancellation, and generation policy
/// through SleepPublicationGuard's exact decision functions. Does not invoke
/// CoreBluetooth, SQLite, or BandLink's asynchronous dispatch queues.
private struct MorningLaneModel {
    struct Outcome: Equatable {
        var passes: Int
        var recoveries: Int
        var exhausted: Bool
        var activeRecoveryTimers: Int
    }

    var recoveryEpisodes = 0
    var recoveryToken = 0
    var hasPendingRecoveryTimer = false
    var sleepPublicationGeneration = 0

    mutating func armRecovery() {
        guard SleepPublicationGuard.recoveryAllowed(episodes: recoveryEpisodes) else { return }
        recoveryEpisodes += 1
        recoveryToken &+= 1
        hasPendingRecoveryTimer = true
    }

    mutating func cancelRecovery(resetEpisodes: Bool) {
        recoveryToken &+= 1
        hasPendingRecoveryTimer = false
        if resetEpisodes {
            recoveryEpisodes = 0
        }
    }

    mutating func startExternalEpisode(reason: String) {
        if SleepPublicationGuard.isExternalTrigger(reason: reason, retryAttempt: 0) {
            cancelRecovery(resetEpisodes: true)
        }
    }

    mutating func acceptPublication(summaryChanged: Bool, scoreOrRecoveryChanged: Bool) {
        if SleepPublicationGuard.shouldAdvanceSleepGeneration(
            summaryChanged: summaryChanged, scoreOrRecoveryChanged: scoreOrRecoveryChanged
        ) {
            sleepPublicationGeneration += 1
        }
        cancelRecovery(resetEpisodes: true)
    }

    mutating func fireRecoveryTimer(token: Int) -> Bool {
        guard hasPendingRecoveryTimer, recoveryToken == token else { return false }
        hasPendingRecoveryTimer = false
        return true
    }

    static func runInvalidationEpisode(externalReason: String, invalidations: Int) -> Outcome {
        var model = MorningLaneModel()
        var passes = 0
        var recoveries = 0
        var attempts = 0
        var reason = externalReason
        var invalidated = 0
        model.startExternalEpisode(reason: externalReason)
        while passes < 200 {
            passes += 1
            if invalidated >= invalidations {
                model.acceptPublication(summaryChanged: true, scoreOrRecoveryChanged: false)
                return Outcome(passes: passes, recoveries: recoveries, exhausted: false,
                               activeRecoveryTimers: model.hasPendingRecoveryTimer ? 1 : 0)
            }
            invalidated += 1
            switch SleepPublicationGuard.deferredMorningAction(
                foregroundActive: true,
                pendingReason: reason,
                pendingIsExternal: false,
                currentAttempts: attempts
            ) {
            case .rerun(let nextReason, let nextAttempt):
                reason = nextReason
                attempts = nextAttempt
            case .capAndRecover:
                guard SleepPublicationGuard.recoveryAllowed(episodes: model.recoveryEpisodes) else {
                    return Outcome(passes: passes, recoveries: recoveries, exhausted: true,
                                   activeRecoveryTimers: model.hasPendingRecoveryTimer ? 1 : 0)
                }
                model.armRecovery()
                let token = model.recoveryToken
                XCTAssertTrue(model.fireRecoveryTimer(token: token))
                recoveries += 1
                reason = SleepPublicationGuard.recoveryReason
                attempts = 0
            case .startFreshExternal, .preserveForForeground:
                XCTFail("unexpected deferred action during synchronous foreground invalidation loop")
                return Outcome(passes: passes, recoveries: recoveries, exhausted: false,
                               activeRecoveryTimers: model.hasPendingRecoveryTimer ? 1 : 0)
            }
        }
        XCTFail("model did not terminate")
        return Outcome(passes: passes, recoveries: recoveries, exhausted: false,
                       activeRecoveryTimers: model.hasPendingRecoveryTimer ? 1 : 0)
    }

    static func runSessionProtectionRejection(reason: String) -> Outcome {
        var passes = 0
        passes += 1
        let action = SleepPublicationGuard.morningFailureAction(for: .sessionProtectionRejected)
        if action == .stopWithoutRetry {
            return Outcome(passes: passes, recoveries: 0, exhausted: false, activeRecoveryTimers: 0)
        }
        XCTFail("session protection rejection must not request retry")
        return Outcome(passes: passes, recoveries: 0, exhausted: false, activeRecoveryTimers: 0)
    }
}
