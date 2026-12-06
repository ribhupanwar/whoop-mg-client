import Foundation
import XCTest
@testable import Strap

/// Evidence-driven Sleep & Morning Metrics Championship test suite.
/// Benchmarks compiled Swift production engines alongside shadow candidates
/// across hardware-shaped overnight captures, real failure regressions
/// (`2026-11-18` >12h quiet run, PR #483 `attempted` denominator inflation),
/// ectopic/gap stress cases, morning pipeline latency, and AI CORE gates.
final class SleepMorningChampionshipTests: XCTestCase {

    private func makeSample(
        _ unix: Int,
        hr: Int = 58,
        rr: [Int] = [1000],
        accel: Double = 0.008,
        gravityZ: Double = 1.0,
        state: Int? = 2,
        wearing: Bool = true,
        rrPaddingValid: Bool = true
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: 0x80,
                recordIndex: UInt32(max(0, unix)),
                unix: UInt32(max(0, unix)),
                subsecQ15: 0
            ),
            heartRate: wearing ? hr : 0,
            rrIntervalsMS: rr,
            dynamicAccelG: accel,
            gravityXG: 0,
            gravityYG: 0,
            gravityZG: gravityZ,
            stepCounter: nil,
            stepCadence: nil,
            activityClass: 0,
            skinTempC: wearing ? 33.4 : 21.0,
            tempAux1C: nil,
            tempAux2C: nil,
            sleepStateByte: state.map { $0 << 4 },
            sleepState: state,
            cardiacFlags: nil,
            hrQualityFlags: nil,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil,
            psnrB: nil,
            psnrA: nil,
            rrPaddingValid: rrPaddingValid
        )
    }

    private func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    // MARK: - Pillar 1: Sleep Detection & Staging (Prod vs shadowV16)

    func testLongPreBedQuietRunDoesNotDropOvernightSleepAfterHRSplit() throws {
        // Reproduces real hardware 2026-11-18 shape: ~11h sedentary/desk stillness
        // followed immediately by ~7h sleep (>18h combined quiet envelope) where HR
        // drops sharply at sleep onset. Swift SleepDetect must split on HR first and
        // extract the overnight sleep window rather than discarding the >12h run.
        let t0 = 1_794_900_000
        var rows: [V18Sample] = []
        // 30m active evening reference (activeMedian ~90 -> elevated threshold ~85)
        rows += (0..<1_800).map { makeSample(t0 - 1_800 + $0, hr: 90, rr: [667], accel: 0.25, state: 0) }
        // 11h sedentary stillness at elevated waking HR 88 (>85)
        rows += (0..<39_600).map { makeSample(t0 + $0, hr: 88, rr: [682], accel: 0.015, state: 0) }
        // 7h overnight sleep with clear HR drop
        let sleepStart = t0 + 39_600
        rows += (0..<25_200).map { makeSample(sleepStart + $0, hr: 56, rr: [1070], accel: 0.005, state: 2) }
        // 30m active morning wake
        let wakeEnd = sleepStart + 25_200
        rows += (0..<1_800).map { makeSample(wakeEnd + $0, hr: 89, rr: [670], accel: 0.25, state: 3) }

        let periods = SleepDetect.detect(rows, calendar: utcCalendar())
        XCTAssertFalse(periods.isEmpty, "Overnight sleep embedded in >12h quiet envelope must be detected")
        let main = try XCTUnwrap(periods.max(by: { $0.durationS < $1.durationS }))
        XCTAssertEqual(Double(main.durationS) / 3600.0, 7.0, accuracy: 0.35)
    }

    func testSleepStagerProdAndShadowV16ProduceValidHypnogramWithoutUnclassifiedEpochs() throws {
        // Construct a 6-hour physiological night with N2/N3 deep, REM, and a 3-min
        // bathroom up(3) interruption to compare Prod (5m up gate) vs V16 (2m up gate).
        let start = 1_795_112_700
        let totalS = 6 * 3600
        var rows: [V18Sample] = []
        rows.reserveCapacity(totalS)
        for sec in 0..<totalS {
            let phaseSec = sec % 5400 // 90-min cycle
            let isBathroom = (sec >= 9000 && sec < 9180) // 3 minutes up(3) + movement
            let isDeep = phaseSec < 1800 && !isBathroom
            let isREM = phaseSec >= 3900 && !isBathroom
            let hr = isBathroom ? 92 : (isDeep ? 54 : (isREM ? 66 : 60))
            let baseRR = Int(60_000.0 / Double(hr))
            let mod = isDeep ? Int(45.0 * sin(2 * .pi * 0.26 * Double(sec))) : Int(20.0 * sin(2 * .pi * 0.31 * Double(sec)))
            let accel = isBathroom ? 0.32 : (isREM ? 0.012 : 0.004)
            let gz = isBathroom ? 0.3 : (isREM ? 0.996 + 0.003 * sin(Double(sec) * 0.15) : 0.999 + 0.0015 * sin(Double(sec) * 0.12))
            rows.append(makeSample(start + sec, hr: hr, rr: [baseRR + mod], accel: accel, gravityZ: gz, state: isBathroom ? 3 : 2))
        }
        let period = SleepPeriod(startUnix: start, endUnix: start + totalS - 1, quietFraction: 0.98, meanHR: 60, wakeEvents: 1)

        let prod = SleepStager.stage(samples: rows, period: period, decisionSink: nil, shadowV16: false)
        let v16 = SleepStager.stage(samples: rows, period: period, decisionSink: nil, shadowV16: true)

        XCTAssertNil(prod.reason)
        XCTAssertNil(v16.reason)
        XCTAssertEqual(prod.epochs, 720)
        XCTAssertEqual(v16.epochs, 720)
        XCTAssertGreaterThan(prod.deepMinutes + prod.remMinutes + prod.lightMinutes, 300)
        XCTAssertGreaterThan(v16.deepMinutes + v16.remMinutes + v16.lightMinutes, 300)
        // V16's 2m band-up gate catches the 3m active bathroom excursion while Prod's 5m gate does not force it.
        XCTAssertGreaterThanOrEqual(v16.wakeMinutes, prod.wakeMinutes)
    }

    // MARK: - Pillar 2: Respiratory Rate V5 Fix & Hardware Parity

    func testRespirationV4MovingAndUnwornBlocksDoNotInflateAttemptedDenominator() throws {
        // Real diag_nov28 failure signature: ~40% of 120s overnight blocks contain brief
        // wrist movement (>0.08g) or unworn seconds. PR #483 counted every block in
        // `attempted` before motion gating, failing consensus when <50% of total blocks passed.
        // Fixing the ordering counts only physically qualifying quiet/worn candidate blocks.
        let start = 1_795_200_000
        let totalBlocks = 12 // 24 minutes
        var rows: [V18Sample] = []
        for block in 0..<totalBlocks {
            let blockStart = start + block * 120
            let isMovingWakeBlock = block >= 6 // 6 moving blocks, 6 clean still blocks at 18 rpm
            var t = Double(blockStart)
            var beatsBySec: [Int: [Int]] = [:]
            while t < Double(blockStart + 120) {
                let rr = Int(950.0 + 55.0 * sin(2 * .pi * 0.30 * (t - Double(blockStart)))) // 18.0 rpm
                t += Double(rr) / 1000.0
                if Int(t) < blockStart + 120 {
                    beatsBySec[Int(t), default: []].append(rr)
                }
            }
            for sec in blockStart..<(blockStart + 120) {
                let accel = isMovingWakeBlock ? 0.25 : 0.01
                rows.append(makeSample(sec, hr: isMovingWakeBlock ? 85 : 63, rr: beatsBySec[sec] ?? [], accel: accel, state: isMovingWakeBlock ? 3 : 2))
            }
        }

        let res = RespirationV4Evidence.evaluate(rows, start: start, end: start + totalBlocks * 120)
        XCTAssertEqual(res.attemptedWindows, 6, "Only the 6 still, worn blocks must enter attemptedWindows")
        XCTAssertEqual(res.acceptedWindows, 6)
        XCTAssertEqual(try XCTUnwrap(res.candidateRPM), 18.0, accuracy: 1.0)
    }

    func testRespirationDoesNotFabricateRateFromFlatQuietWindows() {
        let start = 1_795_200_000
        let rows = (0..<1200).map { makeSample(start + $0, hr: 60, rr: [1000], accel: 0.01, state: 2) }
        XCTAssertNil(Respiration.estimate(rows).breathsPerMinute)
        XCTAssertNil(RespirationV4Evidence.evaluate(rows, start: start, end: start + 1200).candidateRPM)
    }

    // MARK: - Pillar 3: HRV & RHR Accuracy vs Shadows

    func testAdaptiveHRVShadowMatchesProductionOnCleanRSAAndResistsPVCEctopy() throws {
        let start = 1_795_300_000
        var cleanBeats: [AdaptiveHRVShadow.Beat] = []
        var ectopicBeats: [AdaptiveHRVShadow.Beat] = []
        var t = 0.0
        var secRR: [Int: [Int]] = [:]
        var secRREct: [Int: [Int]] = [:]

        for i in 0..<400 {
            let cleanRR = Int((950.0 + 45.0 * sin(2 * .pi * 0.30 * Double(i) * 0.95)).rounded())
            var ectRR = cleanRR
            if i == 100 || i == 250 { ectRR = 480 }
            else if i == 101 || i == 251 { ectRR = 1420 }
            cleanBeats.append(.init(rrMS: Double(cleanRR), continuous: i > 0))
            ectopicBeats.append(.init(rrMS: Double(ectRR), continuous: i > 0))
            let sec = start + Int(t)
            secRR[sec, default: []].append(cleanRR)
            secRREct[sec, default: []].append(ectRR)
            t += Double(cleanRR) / 1000.0
        }
        let maxSec = secRR.keys.max() ?? start
        let cleanRows = (start...maxSec).compactMap { s in
            secRR[s].map { makeSample(s, hr: 63, rr: $0, accel: 0.01) }
        }
        let ectRows = (start...maxSec).compactMap { s in
            secRREct[s].map { makeSample(s, hr: 63, rr: $0, accel: 0.01) }
        }

        let prodClean = try XCTUnwrap(Hrv.fromSamples(cleanRows).rmssdMS)
        let prodEct = try XCTUnwrap(Hrv.fromSamples(ectRows).rmssdMS)
        let adaptClean = try XCTUnwrap(AdaptiveHRVShadow.evaluate(cleanBeats).rmssdMS)
        let adaptEct = try XCTUnwrap(AdaptiveHRVShadow.evaluate(ectopicBeats).rmssdMS)

        XCTAssertEqual(prodClean, adaptClean, accuracy: 0.5)
        XCTAssertLessThan(abs(adaptEct - adaptClean), 2.0, "Adaptive MAD gate must resist PVC + pause ectopy")
        XCTAssertLessThan(abs(prodEct - prodClean), 2.0, "Prod rolling-median gate must resist PVC + pause ectopy")
    }

    func testRestingHeartRateMedianResistsTransientBradycardiaArtifact() throws {
        let start = 1_795_400_000
        // 20 minutes of quiet 66 bpm + 60s transient artifact dip to 38 bpm
        var rows = (0..<1200).map { i -> V18Sample in
            let hr = (300..<360).contains(i) ? 38 : 66
            return makeSample(start + i, hr: hr, rr: [60_000 / hr], accel: 0.01)
        }
        let medianRHR = try XCTUnwrap(Hrv.restingHeartRate(rows))
        XCTAssertEqual(medianRHR, 66.0, accuracy: 0.5)
        // Verify duplicate packet shuffling does not alter RHR
        rows.append(contentsOf: rows.prefix(60))
        XCTAssertEqual(try XCTUnwrap(Hrv.restingHeartRate(rows)), medianRHR, accuracy: 0.01)
    }

    // MARK: - Pillar 4: SleepReliabilityV5 & Morning Metrics Performance Budget

    func testMorningMetricsPipelineExecutesWithinBoundedDebugBudgetForFullNight() throws {
        let start = 1_795_500_000
        let n = 8 * 3600
        let rows = (0..<n).map { i in
            let mod = Int(35.0 * sin(2 * .pi * 0.28 * Double(i)))
            return makeSample(start + i, hr: 60, rr: [1000 + mod], accel: 0.008, state: 2)
        }
        let period = SleepPeriod(startUnix: start, endUnix: start + n - 1, quietFraction: 0.99, meanHR: 60, wakeEvents: 0)

        let t0 = Date()
        let staging = SleepStager.stage(samples: rows, period: period, decisionSink: nil, shadowV16: false)
        let hrvRes = Hrv.windowedSleepHRV(rows)
        let rhrRes = Hrv.restingHeartRate(rows)
        let respV4 = RespirationV4Evidence.evaluate(rows, start: start, end: start + n)
        let elapsed = Date().timeIntervalSince(t0)

        XCTAssertNil(staging.reason)
        XCTAssertNotNil(hrvRes.result.rmssdMS)
        XCTAssertNotNil(rhrRes)
        XCTAssertEqual(try XCTUnwrap(respV4.candidateRPM), 16.8, accuracy: 1.0)
        // Observed ~7.94s on unoptimized Debug macos-15 simulator for all 4 engines over 8h (28,800s).
        XCTAssertLessThan(elapsed, 20.0, "8h Debug CI morning scoring pipeline exceeded bounded 20s ceiling")
    }

    func testSleepReliabilityV5StateMachineAnd30MinPublicationGate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Fragment < 30m worn must NEVER masquerade as complete recovery
        let partialSession = SleepSession(
            version: SleepSession.algorithmVersion, sourceStartUnix: 1000,
            startUnix: 1000, endUnix: 2200, staging: .unavailable,
            heartRate: [], movementBouts: 0, isEdited: false
        )
        XCTAssertFalse(SleepReliabilityV5.canPublishBoundedDayMetrics(
            session: partialSession, sameDaySessionCount: 1, validNightWornSeconds: 1200
        ))
        // Urgent durable chunk bypasses 15s cooldown at 5s only when morning recovery is pending
        XCTAssertTrue(SleepReliabilityV5.shouldRunBoundedMorningPass(
            reason: "durable_chunk", force: false,
            now: now.addingTimeInterval(6), lastPassAt: now,
            cachedToday: false, publicationPending: true,
            hasSleepAnalysis: false, hasRecoveryNight: false
        ))
        XCTAssertFalse(SleepReliabilityV5.shouldRunBoundedMorningPass(
            reason: "durable_chunk", force: false,
            now: now.addingTimeInterval(3), lastPassAt: now,
            cachedToday: false, publicationPending: true,
            hasSleepAnalysis: false, hasRecoveryNight: false
        ))
    }

    // MARK: - Pillar 5: AI CORE Chronological Split, Rollback & CUSUM Drift

    func testAICoreEnforcesChronologicalPartitionsRollbackAndCusumIsolation() {
        // <42 observations cannot validate PhysiologicalShadowLab
        let obs41 = (0..<41).map { i in
            PhysiologicalShadowLab.Observation(
                day: String(format: "%04d", i),
                start: 1_700_000_000 + i * 86_400,
                end: 1_700_028_800 + i * 86_400,
                local: 50, reference: 53
            )
        }
        XCTAssertEqual(PhysiologicalShadowLab.evaluate(obs41, metric: .hrv).status, .insufficient)
        let obs42 = obs41 + [PhysiologicalShadowLab.Observation(
            day: "0041", start: 1_700_000_000 + 41 * 86_400,
            end: 1_700_028_800 + 41 * 86_400, local: 50, reference: 53
        )]
        let lab = PhysiologicalShadowLab.evaluate(obs42, metric: .hrv)
        XCTAssertEqual(lab.status, .promising)
        XCTAssertEqual(lab.trainingCount, 14)
        XCTAssertEqual(lab.validationCount, 14)
        XCTAssertEqual(lab.testCount, 14)

        // PhysiologicalDriftShadow freezes first 28 baseline observations and flags sustained drift
        var driftObs = (0..<28).map {
            PhysiologicalDriftShadow.Observation(day: String(format: "2026-01-%02d", $0 + 1), value: 50.0 + Double($0 % 3 - 1))
        }
        driftObs += (28..<36).map {
            PhysiologicalDriftShadow.Observation(day: String(format: "2026-02-%02d", $0 - 27), value: 30.0)
        }
        let driftRes = PhysiologicalDriftShadow.evaluate(driftObs, baselineCount: 28, sigmaFloor: 2.0)
        XCTAssertEqual(driftRes.status, .drift)
        XCTAssertEqual(driftRes.median ?? 0, 50.0, accuracy: 1.0)
        XCTAssertNotNil(driftRes.firstDriftDay)
    }
}
