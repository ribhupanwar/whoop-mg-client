import XCTest
@testable import Strap

/// Regression coverage for terminal band-up wake detection. Synthetic records only:
/// no assumptions about WHOOP stage semantics or real sensor accuracy.
final class SleepWakeTailBoundaryTests: XCTestCase {
    private func row(_ unix: Int, hr: Int, accel: Double, state: Int?) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80,
                                     recordIndex: UInt32(unix), unix: UInt32(unix),
                                     subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: [], dynamicAccelG: accel,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: state.map { $0 << 4 }, sleepState: state,
            cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    private func capture(upSeconds: Int, sampleStride: Int = 1) -> ([V18Sample], Int, Int) {
        let day = Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 2, minute: 0
        ))!
        let base = Int(day.timeIntervalSince1970)
        let sleepStart = base + 600
        let tailStart = sleepStart + 4200
        let end = tailStart + upSeconds - 1
        var rows = (0..<600).map {
            row(base + $0, hr: 90, accel: 0.3, state: 0)
        }
        rows += stride(from: sleepStart, through: end, by: sampleStride).map { unix in
            row(unix, hr: 55, accel: 0.01, state: unix >= tailStart ? 3 : 2)
        }
        return (rows, tailStart, end)
    }

    func testRelaunchRestoresManualWakeBeforePublishingStaleSummary() throws {
        let day = Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 0, minute: 0))!
        let frontier = Int(day.timeIntervalSince1970)
        let start = frontier - 68 * 60
        let active = ((start - 600)..<start).map { row($0, hr: 85, accel: 0.2, state: 0) }
        let early = (start..<frontier).map { row($0, hr: 55, accel: 0.007, state: 2) }
        var stale = CaptureSummary.make(samples: active + early, sex: .unspecified, maxHR: nil)
        let session = try XCTUnwrap(stale.latestSleepSession)
        stale.confirmedWakeSessionID = nil
        XCTAssertTrue(stale.latestSleepWakePending)

        let suite = "SleepWakeRestore-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = SavedBandMetrics(days: [], summary: stale, sleepAnalysis: nil,
                                     estimatedSleepPerformance: nil)
        let restored = try JSONDecoder().decode(SavedBandMetrics.self, from: JSONEncoder().encode(saved))
        XCTAssertTrue(try XCTUnwrap(SavedBandMetrics.restoringManualWake(
            in: restored.summary, defaults: defaults)).latestSleepWakePending)

        // The receipt survived, but the async snapshot did not.
        defaults.set(session.lifecycleID, forKey: "strap.manuallyEndedSleepSessionID")
        defaults.set(session.endUnix + 60, forKey: "strap.manuallyEndedSleepAtUnix")
        let reconciled = try XCTUnwrap(SavedBandMetrics.restoringManualWake(
            in: restored.summary, defaults: defaults))
        XCTAssertFalse(reconciled.latestSleepWakePending)
        XCTAssertEqual(reconciled.confirmedWakeSessionID, session.lifecycleID)
        XCTAssertEqual(reconciled.latestSleepSession, stale.latestSleepSession)
        XCTAssertEqual(reconciled.confirmedOnsetSessionID, stale.confirmedOnsetSessionID)

        // An earlier acknowledgement must not hide a genuinely resumed sleep.
        let earlierEnd = session.endUnix - 600
        defaults.set("\(session.startUnix)-\(earlierEnd)", forKey: "strap.manuallyEndedSleepSessionID")
        defaults.set(earlierEnd + 60, forKey: "strap.manuallyEndedSleepAtUnix")
        XCTAssertTrue(try XCTUnwrap(SavedBandMetrics.restoringManualWake(
            in: restored.summary, defaults: defaults)).latestSleepWakePending)

        // A receipt from an unrelated night cannot confirm the current night.
        defaults.set("\(session.startUnix - 86400)-\(session.endUnix - 86400)", forKey: "strap.manuallyEndedSleepSessionID")
        defaults.set(session.endUnix - 86400 + 60, forKey: "strap.manuallyEndedSleepAtUnix")
        XCTAssertTrue(try XCTUnwrap(SavedBandMetrics.restoringManualWake(
            in: restored.summary, defaults: defaults)).latestSleepWakePending)
    }

    func testConfirmedEveningSleepBacktracksThroughQuietLowHRPrelude() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 21, minute: 45))!.timeIntervalSince1970)
        var rows = (0..<600).map { row(base + $0, hr: 85, accel: 0.3, state: 0) }
        let quietStart = base + 600
        rows += (quietStart..<(quietStart + 900)).map {
            row($0, hr: $0 < quietStart + 300 ? 74 : 62,
                accel: 0.008, state: 1)
        }
        let confirmedStart = quietStart + 900
        rows += (confirmedStart..<(confirmedStart + 7200)).map {
            row($0, hr: 61, accel: 0.008, state: 2)
        }
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        XCTAssertEqual(night.startUnix, quietStart + 300)
    }

    func testMovingPreludeDoesNotBacktrackConfirmedEveningSleep() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 21, minute: 45))!.timeIntervalSince1970)
        var rows = (0..<600).map { row(base + $0, hr: 85, accel: 0.3, state: 0) }
        rows += ((base + 600)..<(base + 1500)).map {
            row($0, hr: 62, accel: 0.07, state: 1)
        }
        let confirmedStart = base + 1500
        rows += (confirmedStart..<(confirmedStart + 7200)).map {
            row($0, hr: 61, accel: 0.008, state: 2)
        }
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        XCTAssertEqual(night.startUnix, confirmedStart)
    }

    func testFourMinuteTerminalUpDoesNotEndSleepEarly() throws {
        let (rows, _, end) = capture(upSeconds: 299)
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        XCTAssertEqual(night.endUnix, end)
    }

    func testFiveMinuteTerminalUpTrimsAtFirstUpObservation() throws {
        let (rows, tailStart, _) = capture(upSeconds: 300)
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        XCTAssertEqual(night.endUnix, tailStart - 1)
    }

    func testShortTerminalUnknownStateDoesNotHideConfirmedWake() throws {
        let (baseRows, tailStart, end) = capture(upSeconds: 300)
        let unknown = (1...60).map { row(end + $0, hr: 55, accel: 0.01, state: 0) }
        let night = try XCTUnwrap(SleepDetect.detect(baseRows + unknown).first)
        XCTAssertEqual(night.endUnix, tailStart - 1,
                       "A short state=0 suffix must not undo sustained state=3 wake")
    }

    func testFiveMinuteMidNightUpIntervalDoesNotEndTheNight() throws {
        let day = Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 2, minute: 0
        ))!
        let base = Int(day.timeIntervalSince1970)
        let sleepStart = base + 600
        let upStart = sleepStart + 1800
        let sleepEnd = sleepStart + 7200
        var rows = (0..<600).map { row(base + $0, hr: 90, accel: 0.3, state: 0) }
        rows += (sleepStart..<sleepEnd).map { unix in
            row(unix, hr: 55, accel: 0.01,
                state: (upStart..<(upStart + 300)).contains(unix) ? 3 : 2)
        }
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        XCTAssertEqual(night.startUnix, sleepStart)
        XCTAssertEqual(night.endUnix, sleepEnd - 1,
                       "A sustained mid-night up interval is wake time, not the final wake boundary")
    }

    func testBriefBathroomAwakeningFollowedBySleepDoesNotTrimNight() throws {
        let (baseRows, tailStart, end) = capture(upSeconds: 180)
        let resumed = (1...900).map { row(end + $0, hr: 55, accel: 0.01, state: 2) }
        let night = try XCTUnwrap(SleepDetect.detect(baseRows + resumed).first)
        XCTAssertEqual(night.endUnix, end + 900,
                       "A short mid-night up interval is not the final wake-up")
        XCTAssertLessThan(tailStart, night.endUnix)
    }


    func testTerminalUpWithSustainedHRAndMotionTrimsWakePrelude() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 19, hour: 2, minute: 0))!.timeIntervalSince1970)
        let sleepStart = base + 600
        let wakeStart = sleepStart + 7200
        let end = wakeStart + 360
        var rows = (0..<600).map { row(base + $0, hr: 90, accel: 0.3, state: 0) }
        rows += (sleepStart..<wakeStart).map { row($0, hr: 55, accel: 0.008, state: 2) }
        rows += (wakeStart..<end).map {
            row($0, hr: 70, accel: 0.025, state: $0 >= end - 20 ? 3 : 1)
        }
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        XCTAssertLessThanOrEqual(abs(night.endUnix - (wakeStart - 1)), 1,
                                 "Minute-window wake detection may differ by one sampled second, not minutes")
    }

    func testTerminalUpWithoutMotionDoesNotTrimQuietTail() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 19, hour: 2, minute: 0))!.timeIntervalSince1970)
        let sleepStart = base + 600
        let wakeStart = sleepStart + 7200
        let end = wakeStart + 360
        var rows = (0..<600).map { row(base + $0, hr: 90, accel: 0.3, state: 0) }
        rows += (sleepStart..<wakeStart).map { row($0, hr: 55, accel: 0.008, state: 2) }
        rows += (wakeStart..<end).map {
            row($0, hr: 70, accel: 0.008, state: $0 >= end - 20 ? 3 : 1)
        }
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        XCTAssertEqual(night.endUnix, end - 1,
                       "HR rise without measured movement must not imply wake onset")
    }

    func testConfirmedEveningSleepBacktracksThroughPositionAdjustmentRustle() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 21, minute: 45))!.timeIntervalSince1970)
        var rows = (0..<600).map { row(base + $0, hr: 85, accel: 0.3, state: 0) }
        let bedtime = base + 600
        // Prelude has settling HR (62-64) but includes a 4-second position shift rustle (accel 0.25, HR 70)
        rows += (bedtime..<(bedtime + 960)).map { offset in
            let isRustle = (bedtime + 300..<(bedtime + 305)).contains(offset)
            return row(offset, hr: isRustle ? 70 : (offset < bedtime + 300 ? 74 : 62), accel: isRustle ? 0.25 : 0.008, state: 1)
        }
        let confirmedStart = bedtime + 960
        rows += (confirmedStart..<(confirmedStart + 7200)).map {
            row($0, hr: 61, accel: 0.008, state: 2)
        }
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        // Backtracking should successfully traverse the momentary rustle back to bedtime settling
        XCTAssertEqual(night.startUnix, bedtime + 300,
                       "Backtrack through brief rustle to the verified low-HR settling prelude")
    }

    /// Alarm-like wake with band state remaining 2: regression fixture.
    /// A sustained waking HR/motion tail must not be mistaken for a short
    /// bathroom visit; a return to sleep must still preserve the night.
    func testAlarmLikeTerminalWakeWithBandStillReportingSleep() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 19, hour: 23, minute: 0
        ))!.timeIntervalSince1970)
        let sleepStart = base + 600
        let wakeStart = sleepStart + 6 * 3600
        let end = wakeStart + 5 * 60
        var rows = (0..<600).map { row(base + $0, hr: 90, accel: 0.3, state: 0) }
        rows += (sleepStart..<wakeStart).map { row($0, hr: 60, accel: 0.008, state: 2) }
        rows += (wakeStart..<end).map {
            row($0, hr: 78, accel: $0 % 20 < 10 ? 0.09 : 0.02, state: 2)
        }
        let night = try XCTUnwrap(SleepDetect.detect(rows).first)
        XCTAssertLessThanOrEqual(night.endUnix, wakeStart + 60,
            "Sustained terminal wake evidence should not require a band-up state")
    }

    /// User-observed morning bathroom interruption: the band reports up for
    /// three minutes, then records a quiet return to sleep for nine minutes.
    /// A terminal-wake trim must not discard the resumed sleep.
    func testThreeMinuteMorningBathroomUpThenResumedSleep() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 24, hour: 0, minute: 0
        ))!.timeIntervalSince1970)
        let sleepStart = base + 60
        let bathroomStart = sleepStart + 6 * 3600
        let bathroomEnd = bathroomStart + 3 * 60
        let resumedEnd = bathroomEnd + 9 * 60
        var rows = (0..<60).map { row(base + $0, hr: 85, accel: 0.2, state: 0) }
        rows += (sleepStart..<bathroomStart).map { row($0, hr: 58, accel: 0.008, state: 2) }
        rows += (bathroomStart..<bathroomEnd).map { row($0, hr: 82, accel: 0.15, state: 3) }
        rows += (bathroomEnd..<resumedEnd).map { row($0, hr: 59, accel: 0.008, state: 2) }
        let detected = SleepDetect.detect(rows)
        XCTAssertEqual(detected.count, 1, "Bathroom trip followed by resumed sleep must remain one night")
        XCTAssertEqual(detected.first?.endUnix, resumedEnd - 1,
                       "Do not end sleep at the bathroom start when sleep resumes")
    }

    func testLateEveningSettlingSurvivesBriefArousalBeforeBandDeclaration() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 21, minute: 30))!.timeIntervalSince1970)
        let quietRest = base + 10 * 60
        let bedtimeMovement = quietRest + 35 * 60
        let onset = bedtimeMovement + 2 * 60
        let hint = onset + 28 * 60
        let active = (base..<quietRest).map { row($0, hr: 99, accel: 0.2, state: 0) }
        let presleep = (quietRest..<bedtimeMovement).map { row($0, hr: 76, accel: 0.02, state: 0) }
        let settling = (bedtimeMovement..<onset).map {
            row($0, hr: 84, accel: $0 < bedtimeMovement + 24 ? 0.18 : 0.02, state: 0)
        }
        let delayed = (onset..<hint).map {
            let arousal = (onset + 12 * 60..<(onset + 14 * 60)).contains($0)
            return row($0, hr: arousal ? 74 : 64, accel: arousal ? 0.03 : 0.007, state: 1)
        }
        let confirmed = (hint..<(hint + 7200)).map { row($0, hr: 61, accel: 0.007, state: 2) }
        let rows = active + presleep + settling + delayed + confirmed
        XCTAssertEqual(try XCTUnwrap(SleepDetect.detect(rows).first).startUnix, onset)
        let unobserved = rows.filter { !((onset + 4 * 60)..<(onset + 7 * 60)).contains($0.unix) }
        XCTAssertGreaterThan(try XCTUnwrap(SleepDetect.detect(unobserved).first).startUnix, onset)
    }

    func testLateArchiveRecoversShortMorningResumptionWithLatchedUp() throws {
        let base = Int(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 4, minute: 30))!.timeIntervalSince1970)
        let start = base + 600
        let interruption = start + 7200
        let resumed = interruption + 6 * 60
        let finalWake = resumed + 14 * 60
        let active = (base..<start).map { row($0, hr: 90, accel: 0.3, state: 0) }
        let sleeping = (start..<interruption).map { row($0, hr: 55, accel: 0.008, state: 2) }
        let bathroom = (interruption..<resumed).map { row($0, hr: 81, accel: 0.25, state: 3) }
        let returned = (resumed..<finalWake).map { row($0, hr: 57, accel: 0.008, state: 3) }
        let awake = (finalWake..<(finalWake + 600)).map { row($0, hr: 76, accel: 0.03, state: 3) }
        let partial = active + sleeping + bathroom
        let original = try XCTUnwrap(SleepDetect.detect(partial).first)
        XCTAssertEqual(original.endUnix, interruption - 1)

        let full = partial + returned + awake
        let periods = SleepDetect.detect(full)
        let reconciled = try XCTUnwrap(periods.first)
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(reconciled.startUnix, start)
        XCTAssertEqual(reconciled.endUnix, finalWake - 1)
        XCTAssertEqual(SleepDetect.detect(full + returned), periods)

        let previous = SleepSession.make(samples: partial, period: original)
        let next = SleepSession.make(samples: full, period: reconciled)
        let observedWake = next.staging.segments.filter { $0.stage == .wake }.reduce(0) {
            $0 + max(0, min($1.endUnix, resumed) - max($1.startUnix, interruption))
        }
        XCTAssertGreaterThanOrEqual(observedWake, 5 * 60)
        let retained = SleepSession.retainingUncovered(previous: [previous], fresh: [next],
            coverageStart: full.first?.unix, coverageEnd: full.last?.unix, samples: full)
        XCTAssertEqual(retained.map(\.endUnix), [finalWake])

        // A partial offload can stop inside the interruption. Reconciliation
        // uses the corroborated transition from the later, complete replay.
        let frontier = interruption + 64
        let provisionalPeriod = SleepPeriod(startUnix: start, endUnix: frontier - 1,
            quietFraction: 0.99, meanHR: 55, wakeEvents: 1)
        let provisional = SleepSession.make(samples: partial, period: provisionalPeriod)
        let restored = try JSONDecoder().decode(SleepSession.self, from: JSONEncoder().encode(provisional))
        let extended = SleepSession.retainingUncovered(previous: [restored], fresh: [next],
            coverageStart: full.first?.unix, coverageEnd: full.last?.unix, samples: full)
        XCTAssertEqual(extended.map(\.endUnix), [finalWake])

        // Quiet elevated-HR reading after the same movement is not a return to sleep.
        let awakeInBed = (resumed..<finalWake).map { row($0, hr: 70, accel: 0.008, state: 3) }
        XCTAssertEqual(SleepDetect.detect(partial + awakeInBed + awake).first?.endUnix, interruption - 1)
        XCTAssertEqual(SleepDetect.detect(partial + Array(returned.enumerated().compactMap {
            $0.offset.isMultiple(of: 2) ? $0.element : nil
        }) + awake).first?.endUnix, interruption - 1)
    }

    // Synthetic regression for a dense low-motion bathroom interruption:
    // strong joint evidence is below the legacy threshold, but later state=2
    // with resting HR independently confirms return to sleep.
    func testModerateMorningInterruptionRequiresDeclaredResumptionAndStopsAtFinalWake() throws {
        let start = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 0, minute: 0)))
        let onset = Int(start.timeIntervalSince1970)
        let wake = onset + 6 * 3600
        let period = SleepPeriod(startUnix: onset, endUnix: wake - 1,
                                 quietFraction: 0.99, meanHR: 60, wakeEvents: 0)
        let before = (onset..<wake).map { row($0, hr: 60, accel: 0.008, state: 2) }
        func replay(motion: Bool, declared: Bool, sparse: Bool = false) -> [V18Sample] {
            var rows = before
            for offset in 0..<(38 * 60) {
                let minute = offset / 60
                let second = offset % 60
                if sparse && minute < 3 && second.isMultiple(of: 2) { continue }
                let up = minute >= 16
                let active = (minute == 0 && second < 40)
                    || (minute == 1 && second < 20) || (minute == 3 && second < 40)
                    || (minute == 18 && second < 20) || minute >= 27
                var accel = 0.008
                if minute == 0 && motion && second < 12 {
                    accel = second < 6 ? 0.10 : 0.025
                } else if minute == 18 && second < 12 {
                    accel = 0.025
                } else if minute >= 27 {
                    accel = 0.15
                }
                rows.append(row(wake + offset, hr: active ? 75 : 60, accel: accel,
                                state: (up || (!declared && minute >= 2)) ? 3 : 2))
            }
            return rows
        }
        let horizon = wake + 38 * 60
        let valid = replay(motion: true, declared: true)
        XCTAssertEqual(SleepDetect.observedShortResumption(after: period, samples: valid,
                                                            before: horizon), wake + 18 * 60 - 1)
        XCTAssertNil(SleepDetect.observedShortResumption(after: period,
            samples: replay(motion: false, declared: true), before: horizon))
        XCTAssertNil(SleepDetect.observedShortResumption(after: period,
            samples: replay(motion: true, declared: false), before: horizon))
        XCTAssertNil(SleepDetect.observedShortResumption(after: period,
            samples: replay(motion: true, declared: true, sparse: true), before: horizon))
    }

    func testStableWristAfterFinalWakeDoesNotImplyResumption() throws {
        let (early, wake, _) = capture(upSeconds: 0)
        let movementEnd = wake + 3 * 60
        let restEnd = movementEnd + 7 * 60
        let movement = (wake..<movementEnd).map { row($0, hr: 83, accel: 0.2, state: 3) }
        let settledAwake = (movementEnd..<restEnd).map { row($0, hr: 59, accel: 0.008, state: 3) }
        let laterMovement = (restEnd..<(restEnd + 600)).map { row($0, hr: 81, accel: 0.2, state: 3) }
        let period = try XCTUnwrap(SleepDetect.detect(early).first)
        let rows = early + movement + settledAwake + laterMovement
        XCTAssertNil(SleepDetect.observedShortResumption(after: period, samples: rows,
                                                        before: restEnd + 600))
        XCTAssertEqual(SleepDetect.detect(rows).first?.endUnix, period.endUnix)
    }

    func testWakeAnchorMinuteCanBeQuietBeforeObservedMovementAndResettling() throws {
        let (early, wake, _) = capture(upSeconds: 0)
        let anchor = (wake..<(wake + 60)).map { row($0, hr: 55, accel: 0.008, state: 3) }
        let interruption = ((wake + 60)..<(wake + 180)).map { row($0, hr: 85, accel: 0.2, state: 3) }
        let end = wake + 12 * 60
        let returned = ((wake + 180)..<end).map { row($0, hr: 56, accel: 0.008, state: 3) }
        let period = try XCTUnwrap(SleepDetect.detect(early).first)
        let rows = early + anchor + interruption + returned
        XCTAssertEqual(SleepDetect.observedShortResumption(after: period, samples: rows, before: end), end - 1)
    }

    func testQuietAwakeCandidateCannotPublishOnsetEvenWithLaterActivity() throws {
        let day = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: 2026, month: 10, day: 18, hour: 22, minute: 20)))
        let start = Int(day.timeIntervalSince1970)
        let end = start + 68 * 60
        let active = ((start - 600)..<start).map { row($0, hr: 93, accel: 0.2, state: 0) }
        let seated = (start..<end).map {
            row($0, hr: 86, accel: $0.isMultiple(of: 5) ? 0.025 : 0.012, state: 0)
        }
        let after = (end..<(end + 25 * 60)).map { row($0, hr: 105, accel: 0.2, state: 3) }
        let rows = active + seated + after
        let summary = CaptureSummary.make(samples: rows, sex: .unspecified, maxHR: nil)
        let candidate = try XCTUnwrap(summary.latestSleepSession)
        XCTAssertFalse(candidate.isEdited)
        XCTAssertTrue(summary.latestSleepOnsetPending)
        XCTAssertEqual(summary.provisionalSleepSessionID, candidate.lifecycleID)

        let genuine = (start..<end).map { row($0, hr: 60, accel: 0.006, state: 1) }
        let settling = CaptureSummary.make(samples: active + genuine, sex: .unspecified, maxHR: nil)
        XCTAssertFalse(try XCTUnwrap(settling.latestSleepSession).bandSleepConfirmed ?? false)
        XCTAssertFalse(settling.latestSleepOnsetPending)
        XCTAssertTrue(settling.latestSleepWakePending)
    }

    func testAutomaticPartialArchiveDoesNotPublishCompletedActivityBeforeAnyTap() throws {
        let midnight = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: 2026, month: 10, day: 18, hour: 0)))
        let frontier = Int(midnight.timeIntervalSince1970)
        let start = frontier - 68 * 60
        let wake = frontier + 4 * 3600
        let active = ((start - 600)..<start).map { row($0, hr: 85, accel: 0.2, state: 0) }
        let early = (start..<frontier).map { row($0, hr: 55, accel: 0.006, state: 1) }
        let late = (frontier..<wake).map { row($0, hr: 53, accel: 0.006, state: 2) }
        let awake = (wake..<(wake + 25 * 60)).map { row($0, hr: 85, accel: 0.2, state: 3) }
        let partial = CaptureSummary.make(samples: active + early, sex: .unspecified, maxHR: nil)
        let restored = try JSONDecoder().decode(CaptureSummary.self, from: JSONEncoder().encode(partial))
        let provisional = try XCTUnwrap(restored.latestSleepSession)
        XCTAssertEqual(provisional.endUnix, frontier)
        XCTAssertFalse(provisional.isEdited)
        XCTAssertTrue(restored.latestSleepWakePending, "Home must withhold the wake time and scores after relaunch")
        let provisionalDays = DailyAnalysis.metrics(from: active + early, sex: .unspecified, maxHR: nil,
            analyzedSleepSessions: restored.sleepSessions, provisionalSleepSessionID: restored.provisionalSleepSessionID)
        XCTAssertNil(DailyAnalysis.recoveryDay(for: provisional, in: provisionalDays))

        let rows = active + early + late + awake
        var complete = CaptureSummary.make(samples: rows, sex: .unspecified, maxHR: nil)
        var stale = restored
        stale.refreshLatestSleepBoundaryEvidence(samples: rows)
        XCTAssertTrue(stale.latestSleepWakePending, "Valid sleep after the obsolete boundary is not wake evidence")
        XCTAssertFalse(SleepDetect.hasObservedFinalWake(after: provisional.endUnix,
                                                         samples: active + early + awake),
                       "A gap followed by later activity does not validate the frontier")

        complete.sleepSessions = SleepSession.retainingUncovered(
            previous: restored.sleepSessions ?? [], fresh: complete.sleepSessions ?? [],
            coverageStart: complete.firstUnix, coverageEnd: complete.lastUnix, samples: rows
        )
        complete.refreshLatestSleepBoundaryEvidence(samples: rows)
        XCTAssertEqual(complete.sleepSessions?.map(\.endUnix), [wake])
        XCTAssertEqual(complete.latestSleepSession?.isEdited, false)
        XCTAssertFalse(complete.latestSleepWakePending)
        let days = DailyAnalysis.metrics(from: rows, sex: .unspecified, maxHR: nil,
            analyzedSleepSessions: complete.sleepSessions, provisionalSleepSessionID: complete.provisionalSleepSessionID)
        XCTAssertEqual(days.compactMap(\.sleepEndUnix), [wake - 1])
        let final = try XCTUnwrap(complete.latestSleepSession)
        XCTAssertEqual(DailyAnalysis.recoveryDay(for: final, in: days)?.sleepHours, final.asleepHours)
    }

    func testPendingOlderNightDoesNotEnterRecoveryWhenNextNightCompletes() throws {
        let midnight = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: 2026, month: 10, day: 18, hour: 0)))
        let frontier = Int(midnight.timeIntervalSince1970)
        let start = frontier - 68 * 60
        let nextStart = Int(try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1,
            to: Date(timeIntervalSince1970: Double(start)))).timeIntervalSince1970)
        let nextWake = nextStart + 6 * 3600
        let first = ((start - 600)..<start).map { row($0, hr: 85, accel: 0.2, state: 0) }
            + (start..<frontier).map { row($0, hr: 55, accel: 0.006, state: 2) }
        let previous = CaptureSummary.make(samples: first, sex: .unspecified, maxHR: nil)
        let restored = try JSONDecoder().decode(CaptureSummary.self, from: JSONEncoder().encode(previous))
        let older = try XCTUnwrap(restored.latestSleepSession)
        XCTAssertTrue(restored.unscoredSleepSessionIDs.contains(older.lifecycleID))

        let second = ((nextStart - 600)..<nextStart).map { row($0, hr: 85, accel: 0.2, state: 0) }
            + (nextStart..<nextWake).map { row($0, hr: 55, accel: 0.006, state: 2) }
            + (nextWake..<(nextWake + 25 * 60)).map { row($0, hr: 85, accel: 0.2, state: 3) }
        let rows = first + second
        var fresh = CaptureSummary.make(samples: rows, sex: .unspecified, maxHR: nil)
        fresh.sleepSessions = SleepSession.retainingUncovered(previous: restored.sleepSessions ?? [],
            fresh: fresh.sleepSessions ?? [], coverageStart: fresh.firstUnix,
            coverageEnd: fresh.lastUnix, samples: rows)
        fresh.refreshLatestSleepBoundaryEvidence(samples: rows)
        fresh.retainPendingSleepHistory(from: restored.unscoredSleepSessionIDs, samples: rows)
        let reloaded = try JSONDecoder().decode(CaptureSummary.self, from: JSONEncoder().encode(fresh))
        let newer = try XCTUnwrap(reloaded.latestSleepSession)
        XCTAssertEqual(newer.endUnix, nextWake)
        XCTAssertEqual(reloaded.sleepSessions?.count, 2)
        XCTAssertEqual(reloaded.unscoredSleepSessionIDs, [older.lifecycleID])
        let days = DailyAnalysis.metrics(from: rows, sex: .unspecified, maxHR: nil,
            analyzedSleepSessions: reloaded.sleepSessions, retainedPendingSleepIDs: reloaded.unscoredSleepSessionIDs)
        XCTAssertNil(DailyAnalysis.recoveryDay(for: older, in: days))
        XCTAssertEqual(DailyAnalysis.recoveryDay(for: newer, in: days)?.sleepEndUnix, nextWake - 1)
    }

    func testManualWakeReceiptSurvivesFullyContainedPreTapRefinementAcrossRefreshAndRelaunch() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let base = Int(try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 25, hour: 0))).timeIntervalSince1970)
        let wake = base + 7 * 3600
        let tap = wake + 300
        func session(start: Int, end: Int, edited: Bool = false) -> SleepSession {
            SleepSession(version: SleepSession.algorithmVersion,
                sourceStartUnix: start, startUnix: start, endUnix: end,
                staging: .unavailable, heartRate: [], movementBouts: 0,
                isEdited: edited, sourceEndUnix: end, timezoneIdentifier: "UTC")
        }
        let original = session(start: base + 3 * 3600, end: wake)
        let early = session(start: base, end: wake)
        let latePreTap = session(start: base, end: wake + 120)
        XCTAssertFalse(early.matchesSameLogicalNight(expectedSessionID: original.lifecycleID),
                       "Ordinary two-hour identity guard must remain unchanged")
        XCTAssertTrue(early.matchesManualWake(sessionID: original.lifecycleID, confirmedAtUnix: tap))
        XCTAssertTrue(latePreTap.matchesManualWake(sessionID: original.lifecycleID, confirmedAtUnix: tap))
        let suite = "SleepWakeContained-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(original.lifecycleID, forKey: "strap.manuallyEndedSleepSessionID")
        defaults.set(tap, forKey: "strap.manuallyEndedSleepAtUnix")

        // Exercise actual summary boundary reset and the relaunch receipt
        // reconciliation repeatedly. These are known synthetic canonical
        // sessions (not a new detector/physiological accuracy claim).
        for candidate in [original, early, latePreTap, early, latePreTap] {
            var refreshed = CaptureSummary.empty
            refreshed.sleepSessions = [candidate]
            refreshed.refreshLatestSleepBoundaryEvidence(samples: [])
            XCTAssertTrue(refreshed.latestSleepWakePending)
            let saved = SavedBandMetrics(days: [], summary: refreshed,
                sleepAnalysis: nil, estimatedSleepPerformance: nil)
            let reloaded = try JSONDecoder().decode(SavedBandMetrics.self,
                from: JSONEncoder().encode(saved))
            let restored = try XCTUnwrap(SavedBandMetrics.restoringManualWake(
                in: reloaded.summary, defaults: defaults))
            XCTAssertEqual(restored.latestSleepSession, candidate)
            XCTAssertEqual(restored.confirmedWakeSessionID, candidate.lifecycleID)
            XCTAssertNil(restored.confirmedOnsetSessionID, "Manual wake is not onset evidence")
            XCTAssertFalse(restored.latestSleepWakePending)
            XCTAssertFalse(HomeSleepPresentation.shouldOfferEndSleep(session: restored.latestSleepSession,
                wakePending: restored.latestSleepWakePending))
            XCTAssertEqual(HomeSleepPresentation.resolve(isCurrentDay: true, isPreview: false,
                phase: .idle, wakePending: restored.latestSleepWakePending,
                onsetPending: restored.latestSleepOnsetPending), .onsetPending)
            XCTAssertEqual(defaults.string(forKey: "strap.manuallyEndedSleepSessionID"), original.lifecycleID)
            XCTAssertEqual(defaults.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int, tap)
        }

        let postTap = session(start: base, end: tap + 600)
        let ambiguous = session(start: base, end: wake - 60)
        let newNight = session(start: base + 19 * 3600, end: base + 25 * 3600)
        let tooLong = session(start: base - 19 * 3600, end: wake)
        let edited = session(start: base, end: wake, edited: true)
        for candidate in [postTap, ambiguous, newNight, tooLong, edited] {
            XCTAssertFalse(candidate.matchesManualWake(sessionID: original.lifecycleID, confirmedAtUnix: tap))
        }
        XCTAssertFalse(early.matchesManualWake(sessionID: original.lifecycleID, confirmedAtUnix: nil),
                       "Incomplete legacy receipt must not authorize broadened identity")
        XCTAssertFalse(early.matchesManualWake(sessionID: original.lifecycleID, confirmedAtUnix: wake - 1))
        XCTAssertFalse(early.matchesManualWake(sessionID: "invalid-receipt", confirmedAtUnix: tap))

        // Genuinely extended and disjoint sessions still need their own End
        // action. A manual edit remains authoritative, not re-acknowledged.
        for candidate in [postTap, newNight] {
            var summary = CaptureSummary.empty
            summary.sleepSessions = [candidate]
            summary.refreshLatestSleepBoundaryEvidence(samples: [])
            let restored = try XCTUnwrap(SavedBandMetrics.restoringManualWake(in: summary, defaults: defaults))
            XCTAssertTrue(restored.latestSleepWakePending)
            XCTAssertTrue(HomeSleepPresentation.shouldOfferEndSleep(session: restored.latestSleepSession,
                wakePending: restored.latestSleepWakePending))
        }
        XCTAssertFalse(HomeSleepPresentation.shouldOfferEndSleep(session: edited, wakePending: true))
        XCTAssertFalse(HomeSleepPresentation.shouldOfferEndSleep(session: nil, wakePending: true))
    }

    func testMorningWakeAcknowledgementSurvivesBoundaryChurnButNotNewNight() throws {
        let start = 1_800_000_000
        let end = start + 6 * 3600
        let oldID = "\(start)-\(end)"
        let refined = SleepSession.make(samples: [], period: SleepPeriod(startUnix: start + 3 * 60,
            endUnix: end + 2 * 60 - 1, quietFraction: 1, meanHR: 55, wakeEvents: 0))
        XCTAssertTrue(refined.matchesSameLogicalNight(expectedSessionID: oldID))
        XCTAssertTrue(refined.matchesManualWake(sessionID: oldID, confirmedAtUnix: end + 26 * 60))
        XCTAssertFalse(refined.matchesManualWake(sessionID: oldID, confirmedAtUnix: end + 60))
        XCTAssertFalse(refined.matchesManualWake(sessionID: oldID, confirmedAtUnix: nil))
        XCTAssertFalse(refined.matchesPreviouslyObservedOnset(oldID),
                       "Material onset shifts need fresh evidence")
        let endOnly = SleepSession.make(samples: [], period: SleepPeriod(startUnix: start,
            endUnix: end + 24 * 60 - 1, quietFraction: 1, meanHR: 55, wakeEvents: 0))
        XCTAssertTrue(endOnly.matchesPreviouslyObservedOnset(oldID))
        XCTAssertTrue(endOnly.matchesManualWake(sessionID: oldID, confirmedAtUnix: end + 26 * 60))
        let nextNight = SleepSession.make(samples: [], period: SleepPeriod(startUnix: start + 86400,
            endUnix: end + 86400 - 1, quietFraction: 1, meanHR: 55, wakeEvents: 0))
        XCTAssertFalse(nextNight.matchesSameLogicalNight(expectedSessionID: oldID))
        XCTAssertFalse(nextNight.matchesManualWake(sessionID: oldID, confirmedAtUnix: end + 86400))
    }

    func testSleepEndWithPartialArchiveReplaysIntoOneFullSessionAfterRelaunch() throws {
        let day = Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 18, hour: 0, minute: 0))!
        let frontier = Int(day.timeIntervalSince1970)
        let start = frontier - 68 * 60
        let wake = frontier + 5 * 3600
        let active = ((start - 600)..<start).map { row($0, hr: 85, accel: 0.2, state: 0) }
        let early = (start..<frontier).map { row($0, hr: 55, accel: 0.007, state: 2) }
        let late = (frontier..<wake).map { row($0, hr: 56, accel: 0.007, state: 2) }
        let awake = (wake..<(wake + 600)).map { row($0, hr: 80, accel: 0.2, state: 3) }
        let partial = CaptureSummary.make(samples: active + early, sex: .unspecified, maxHR: nil)
        let old = try XCTUnwrap(partial.latestSleepSession)
        XCTAssertEqual(old.endUnix, frontier)
        XCTAssertFalse(old.isEdited)
        let suite = "SleepEndReplay-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SleepLifecyclePersistence(defaults: defaults)
        var lifecycle = persistence.load()
        lifecycle.confirm(sessionID: old.lifecycleID, startUnix: old.startUnix)
        XCTAssertFalse(lifecycle.finishAutomaticSession(old, expectedSessionID: "stale-confirmation"))
        XCTAssertTrue(lifecycle.finishAutomaticSession(old, expectedSessionID: old.lifecycleID))
        XCTAssertFalse(lifecycle.finishAutomaticSession(old, expectedSessionID: old.lifecycleID))
        persistence.save(lifecycle)
        lifecycle = persistence.load()
        XCTAssertEqual(lifecycle.phase, .processing)
        XCTAssertEqual(lifecycle.endedAtUnix, frontier)
        let corrections = defaults.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
        XCTAssertTrue(corrections.isEmpty)
        let restored = try JSONDecoder().decode(SleepSession.self, from: JSONEncoder().encode(old))

        let rows = active + early + late + awake
        let full = CaptureSummary.make(samples: rows, sex: .unspecified, maxHR: nil)
        let firstPass = SleepSession.retainingUncovered(previous: [restored], fresh: full.sleepSessions ?? [],
            coverageStart: full.firstUnix, coverageEnd: full.lastUnix, samples: rows, overrides: corrections)
        XCTAssertEqual(firstPass.map(\.endUnix), [wake])
        XCTAssertEqual(firstPass.first?.startUnix, start)
        XCTAssertEqual(firstPass.first?.isEdited, false)
        let final = try XCTUnwrap(firstPass.first)
        XCTAssertTrue(old.matchesManualWake(sessionID: old.lifecycleID, confirmedAtUnix: wake))
        XCTAssertTrue(final.matchesManualWake(sessionID: old.lifecycleID, confirmedAtUnix: wake),
                      "Refining the same night must not reopen a manually confirmed wake")
        XCTAssertFalse(final.matchesManualWake(sessionID: old.lifecycleID, confirmedAtUnix: wake - 1),
                       "Sleep beyond the explicit wake action requires new evidence")
        XCTAssertFalse(final.matchesManualWake(sessionID: "1-2", confirmedAtUnix: wake))
        XCTAssertTrue(lifecycle.reconcileAutomaticExtension(
            final.sourcePeriod, id: final.lifecycleID, isEdited: final.isEdited, isOngoing: false
        ))
        XCTAssertEqual(lifecycle.endedAtUnix, wake)
        let oldDays = DailyAnalysis.metrics(from: active + early, sex: .unspecified, maxHR: nil,
                                           analyzedSleepSessions: [restored])
        XCTAssertNil(DailyAnalysis.recoveryDay(for: final, in: oldDays))
        let days = DailyAnalysis.metrics(from: rows, sex: .unspecified, maxHR: nil,
                                        analyzedSleepSessions: firstPass)
        let recoveryDay = try XCTUnwrap(DailyAnalysis.recoveryDay(for: final, in: days))
        XCTAssertEqual(recoveryDay.sleepEndUnix, wake - 1)
        XCTAssertEqual(recoveryDay.sleepHours, final.asleepHours)
        XCTAssertEqual(SleepSession.retainingUncovered(previous: firstPass, fresh: full.sleepSessions ?? [],
            coverageStart: full.firstUnix, coverageEnd: full.lastUnix, samples: rows), firstPass)
    }
}


extension SleepWakeTailBoundaryTests {
    // Characterization of the current detector, not independent wake labels.
    // A future separately approved policy change must update the expected
    // current behavior only after running the full entry point and controls.
    func testCurrentTerminalSuffixMissingStateInterruptsPriorFiveMinuteUpEvidence() throws {
        let (baseRows, upStart, upEnd) = capture(upSeconds: 300)
        let knownSuffix = (1...60).map { row(upEnd + $0, hr: 55, accel: 0.01, state: 0) }
        let currentKnown = try XCTUnwrap(SleepDetect.detect(baseRows + knownSuffix).first)
        XCTAssertEqual(currentKnown.endUnix, upStart - 1)

        let missingState = (1...60).map {
            row(upEnd + $0, hr: 55, accel: 0.01, state: $0 == 30 ? nil : 0)
        }
        XCTAssertNil(missingState[29].sleepState)
        XCTAssertTrue(missingState[29].wearing)
        let result = SleepDetect.detect(baseRows + missingState)
        XCTAssertEqual(result.count, 1)
        let currentMissing = try XCTUnwrap(result.first)
        XCTAssertEqual(currentMissing.startUnix, currentKnown.startUnix)
        XCTAssertEqual(currentMissing.endUnix, upEnd + 60,
                       "Current code stops at a valid-worn row with missing coarse state.")
        XCTAssertEqual(currentMissing.endUnix - currentKnown.endUnix, 360)

        // Existing nonwear/invalid-HR dropout is distinct from a valid-worn
        // missing-state row. Keep it as a control, not proof of actual wake.
        let nonwearSuffix = (1...60).map {
            row(upEnd + $0, hr: $0 == 30 ? 0 : 55, accel: 0.01, state: $0 == 30 ? nil : 0)
        }
        XCTAssertFalse(nonwearSuffix[29].wearing)
        XCTAssertEqual(try XCTUnwrap(SleepDetect.detect(baseRows + nonwearSuffix).first).endUnix,
                       currentKnown.endUnix)
    }

    func testCurrentMissingStateInsideUpDoesNotJoinTheTwoRuns() throws {
        let (baseRows, upStart, upEnd) = capture(upSeconds: 300)
        let interrupted = baseRows.map { sample in
            sample.unix == upStart + 150
                ? row(sample.unix, hr: 55, accel: 0.01, state: nil) : sample
        }
        let actual = SleepDetect.detect(interrupted)
        XCTAssertEqual(actual.count, 1)
        XCTAssertEqual(try XCTUnwrap(actual.first).endUnix, upEnd,
                       "One missing state within the explicit run must not join the two up fragments.")
    }

    func testCurrentQuietMissingStateWithoutUpAndAfterDeclaredResumptionRetainsTail() throws {
        let (withoutUp, _, quietEnd) = capture(upSeconds: 0)
        let missing = (1...300).map { row(quietEnd + $0, hr: 55, accel: 0.01, state: nil) }
        let quiet = SleepDetect.detect(withoutUp + missing)
        XCTAssertEqual(quiet.count, 1)
        XCTAssertEqual(try XCTUnwrap(quiet.first).endUnix, quietEnd + 300,
                       "Missing coarse state with low HR and motion is not affirmative wake.")
        let (withUp, _, upEnd) = capture(upSeconds: 300)
        for resumedState in [1, 2] {
            let resumed = (1...900).map {
                row(upEnd + $0, hr: 55, accel: 0.01, state: resumedState)
            }
            let tail = row(upEnd + 901, hr: 55, accel: 0.01, state: nil)
            let result = SleepDetect.detect(withUp + resumed + [tail])
            XCTAssertEqual(result.count, 1)
            XCTAssertEqual(try XCTUnwrap(result.first).endUnix, tail.unix,
                           "A state-\(resumedState) suffix plus later unknown must not expose the earlier up interval.")
        }
    }

    /// A test-only transcription of the *suffix-scan* accounting (current
    /// SleepDetect.swift terminal-up loop), with one hypothetical nil branch.
    /// It is not SleepDetect.detect, not a stage or wake classifier, and does
    /// not execute the upstream run gates, extended HR validation, fallback
    /// terminalWake, wake prelude, merge, or post-wake resumption. Its result
    /// is only whether the loop would expose an up candidate for those gates.
    private struct TerminalSuffixShadow {
        var firstUpUnix: Int? = nil
        var countedUpSeconds = 0
        var observedUpRows = 0
        var trailingSeconds = 0
        var dropoutSeconds = 0

        var hasCountedUpCandidate: Bool {
            firstUpUnix != nil && countedUpSeconds >= 300
        }
        var requiresExtendedValidation: Bool { trailingSeconds > 30 * 60 }
    }

    private func suffixShadow(_ chronological: [V18Sample], nilAsDropout: Bool) -> TerminalSuffixShadow {
        let limit = SleepDetect.gapToleranceS
        let maxSuffix = 90 * 60
        var candidate = TerminalSuffixShadow()
        var nextUnix: Int?
        for sample in chronological.reversed() {
            let gap = nextUnix.map { $0 - sample.unix } ?? 1
            if candidate.countedUpSeconds == 0 {
                guard gap <= limit else { break }
                if gap > 2 {
                    candidate.trailingSeconds += gap - 1
                    candidate.dropoutSeconds += gap - 1
                    guard candidate.trailingSeconds <= maxSuffix, candidate.dropoutSeconds <= limit else { break }
                }
                let validWornHR = sample.wearing && (35...220).contains(sample.heartRate)
                if !validWornHR || (nilAsDropout && sample.sleepState == nil) {
                    candidate.trailingSeconds += 1
                    candidate.dropoutSeconds += 1
                } else if sample.sleepState == 0 {
                    candidate.trailingSeconds += 1
                } else if sample.sleepState == 3 {
                    candidate.firstUpUnix = sample.unix
                    candidate.countedUpSeconds += 1
                    candidate.observedUpRows += 1
                } else {
                    break
                }
                guard candidate.trailingSeconds <= maxSuffix, candidate.dropoutSeconds <= limit else { break }
            } else {
                guard sample.wearing, (35...220).contains(sample.heartRate),
                      gap <= 2, sample.sleepState == 3 else { break }
                candidate.firstUpUnix = sample.unix
                candidate.countedUpSeconds += gap
                candidate.observedUpRows += 1
            }
            nextUnix = sample.unix
        }
        return candidate
    }

    private func shadowUp(_ base: Int, count: Int = 300) -> [V18Sample] {
        (0..<count).map { row(base + $0, hr: 55, accel: 0.01, state: 3) }
    }

    func testShadowMissingStateConsumesExistingDropoutBudgetAndDoesNotIncreaseUpCount() {
        let base = 1_700_000_000
        let up = shadowUp(base)
        XCTAssertEqual(SleepDetect.gapToleranceS, 300)
        for missingCount in [1, 299, 300, 301] {
            let tail = (0..<missingCount).map { row(base + 300 + $0, hr: 55, accel: 0.01, state: nil) }
            let legacy = suffixShadow(up + tail, nilAsDropout: false)
            let hypothetical = suffixShadow(up + tail, nilAsDropout: true)
            XCTAssertFalse(legacy.hasCountedUpCandidate)
            XCTAssertEqual(hypothetical.dropoutSeconds, missingCount)
            XCTAssertEqual(hypothetical.hasCountedUpCandidate, missingCount <= 300)
            XCTAssertEqual(hypothetical.observedUpRows, missingCount <= 300 ? 300 : 0)
            XCTAssertEqual(hypothetical.countedUpSeconds, missingCount <= 300 ? 300 : 0)
            let expectedStart: Int? = missingCount <= 300 ? base : nil
            XCTAssertEqual(hypothetical.firstUpUnix, expectedStart)
        }
        let shortUp = shadowUp(base, count: 299)
        let oneNil = row(base + 299, hr: 55, accel: 0.01, state: nil)
        XCTAssertFalse(suffixShadow(shortUp + [oneNil], nilAsDropout: true).hasCountedUpCandidate)
    }

    func testShadowMissingTimeAndNilShareTheCumulativeExistingBudget() {
        let base = 1_700_000_000
        let up = shadowUp(base)
        // At least two absent timestamp seconds are an existing counted
        // gap (gap > 2); a single absent timestamp is characterized below.
        for absentCount in [149, 150, 151] {
            let presentNil = (0..<150).map {
                row(base + 300 + absentCount + $0, hr: 55, accel: 0.01, state: nil)
            }
            let hypothetical = suffixShadow(up + presentNil, nilAsDropout: true)
            XCTAssertEqual(hypothetical.dropoutSeconds, absentCount + 150)
            XCTAssertEqual(hypothetical.hasCountedUpCandidate, absentCount + 150 <= 300)
            let expectedStart: Int? = absentCount + 150 <= 300 ? base : nil
            XCTAssertEqual(hypothetical.firstUpUnix, expectedStart)
        }
        // One absent timestamp is tolerated, not counted by the existing
        // gap > 2 suffix rule; do not claim exact measured 300-second proof.
        let singleGap = row(base + 301, hr: 55, accel: 0.01, state: nil)
        let oneGap = suffixShadow(up + [singleGap], nilAsDropout: true)
        XCTAssertEqual(oneGap.dropoutSeconds, 1)
        XCTAssertTrue(oneGap.hasCountedUpCandidate)
        // Likewise gaps of two inside the up run contribute elapsed rather
        // than strictly observed seconds in the existing scan.
        let sparseUp = up.filter { $0.unix != base + 150 }
        let sparse = suffixShadow(sparseUp, nilAsDropout: true)
        XCTAssertEqual(sparse.observedUpRows, 299)
        XCTAssertEqual(sparse.countedUpSeconds, 300)
    }

    func testShadowMissingStateDoesNotJoinUpOrOverrideDeclaredResumption() {
        let base = 1_700_000_000
        let up = shadowUp(base)
        let interrupted = up.map { sample in
            sample.unix == base + 150 ? row(sample.unix, hr: 55, accel: 0.01, state: nil) : sample
        }
        let innerNil = suffixShadow(interrupted, nilAsDropout: true)
        XCTAssertEqual(innerNil.observedUpRows, 149)
        XCTAssertFalse(innerNil.hasCountedUpCandidate)
        let onlyNil = (0..<300).map { row(base + $0, hr: 55, accel: 0.01, state: nil) }
        XCTAssertFalse(suffixShadow(onlyNil, nilAsDropout: true).hasCountedUpCandidate)
        for resumedState in [1, 2] {
            let resumed = (300..<360).map { row(base + $0, hr: 55, accel: 0.01, state: resumedState) }
            let nilTail = row(base + 360, hr: 55, accel: 0.01, state: nil)
            let hypothetical = suffixShadow(up + resumed + [nilTail], nilAsDropout: true)
            XCTAssertFalse(hypothetical.hasCountedUpCandidate)
            XCTAssertEqual(hypothetical.dropoutSeconds, 1)
            XCTAssertEqual(hypothetical.observedUpRows, 0)
        }
    }

    func testShadowNilAndNonwearShareBudgetAndLongSuffixStillRequiresExtendedValidation() {
        let base = 1_700_000_000
        let up = shadowUp(base)
        for nonwearCount in [149, 150, 151] {
            let nilRows = (0..<150).map { row(base + 300 + $0, hr: 55, accel: 0.01, state: nil) }
            let nonwear = (0..<nonwearCount).map { row(base + 450 + $0, hr: 0, accel: 0.01, state: 0) }
            let hypothetical = suffixShadow(up + nilRows + nonwear, nilAsDropout: true)
            XCTAssertEqual(hypothetical.dropoutSeconds, 150 + nonwearCount)
            XCTAssertEqual(hypothetical.hasCountedUpCandidate, 150 + nonwearCount <= 300)
        }
        // The 90-minute bound applies to combined trailing seconds, not just
        // dropout. Even an admitted long suffix still needs native HR proof.
        for suffixCount in [5400, 5401] {
            let suffix = (0..<suffixCount).map {
                row(base + 300 + $0, hr: 55, accel: 0.01, state: $0 == suffixCount - 1 ? nil : 0)
            }
            let hypothetical = suffixShadow(up + suffix, nilAsDropout: true)
            XCTAssertEqual(hypothetical.trailingSeconds, suffixCount)
            XCTAssertEqual(hypothetical.dropoutSeconds, 1)
            XCTAssertEqual(hypothetical.hasCountedUpCandidate, suffixCount == 5400)
            XCTAssertTrue(hypothetical.requiresExtendedValidation)
        }
    }
}
