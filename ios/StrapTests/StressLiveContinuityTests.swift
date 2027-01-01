import XCTest
@testable import Strap

final class StressLiveContinuityTests: XCTestCase {
    func testLiveRRIsQualifiedAndSourceSeparated() throws {
        let now = 1_800_000_000
        let reference = StressEngineV2.QuietAwakeReference(hrMean: 65, hrMAD: 4,
            lnRMSSDMedian: log(50), lnRMSSDMAD: 0.2, calibrationDays: 3,
            dateRangeStart: now - 3 * 86400, dateRangeEnd: now - 3600)
        var windows = LiveRRSourceWindows()
        for offset in 0..<180 {
            let time = now - 179 + offset
            let sample = LiveSample(unix: time, heartRate: 60,
                rrIntervalsMS: [offset.isMultiple(of: 2) ? 980 : 1020])
            for source in ["WHOOP Type-40", "Bluetooth 2A37"] {
                windows.ingest(LiveRRRecord.received(sample, source: source,
                    at: Date(timeIntervalSince1970: Double(time))))
            }
        }
        let result = try XCTUnwrap(StressEngineV2.estimateLive(windows: windows,
            reference: reference, nowUnix: now, onWrist: true, workoutActive: false))
        XCTAssertEqual(result.confidence, .low)
        XCTAssertEqual(result.measuredDurationSeconds, 0)
        XCTAssertTrue(result.estimated)
        XCTAssertGreaterThan(result.index, 0)
        let ln = try XCTUnwrap(Hrv.fromLiveSamples(
            windows.samplesBySource(at: now)[result.source.rawValue] ?? []).lnRMSSD)
        let shared = try XCTUnwrap(StressEngineV2.hybridDeviation(lnRMSSD: ln, hr: 60, reference: reference))
        XCTAssertEqual(try XCTUnwrap(result.unclampedScore), shared, accuracy: 1e-10)
        XCTAssertEqual(result.index, Stats.rounded(max(0, min(3, shared)), 2))
        XCTAssertLessThanOrEqual(result.rrBeats, 180)
        XCTAssertNil(StressEngineV2.estimateLive(windows: windows, reference: reference,
            nowUnix: now, onWrist: false, workoutActive: false))
        XCTAssertNil(StressEngineV2.estimateLive(windows: windows, reference: reference,
            nowUnix: now, onWrist: true, workoutActive: true))
        XCTAssertNil(StressEngineV2.estimateLive(windows: windows, reference: reference,
            nowUnix: now + 120, onWrist: true, workoutActive: false))
    }

    func testLiveCalibrationRebuildsFromCompletedDaysWithoutHistoricalDrain() throws {
        let now = 1_800_000_000
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: Double(now))
        func day(_ offset: Int, hr: Double? = 65, ln: Double? = log(50)) throws -> DayMetrics {
            let dayDate = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: date))
            return DayMetrics(dateKey: JournalStore.dayKey(for: dayDate, calendar: calendar),
                state: "awake", restingHR: nil, lnRMSSD: nil, hrvWindowSeconds: 0,
                sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil, strain: nil, steps: nil,
                awakeLnRMSSD: ln, awakeRestingHR: hr)
        }
        let valid = try [day(-1), day(-2), day(-3)]
        let invalid = try [day(0), day(1), day(-15), day(-4, hr: nil), day(-5, ln: nil)]
        let old = StressEngineV2.QuietAwakeReference(hrMean: 100, hrMAD: 4,
            lnRMSSDMedian: log(100), lnRMSSDMAD: 0.2, calibrationDays: 3,
            dateRangeStart: now - 3 * 86400, dateRangeEnd: now - 3600)
        func resolve(_ days: [DayMetrics], model: Int? = 1) -> StressEngineV2.QuietAwakeReference? {
            StressEngineV2.referenceForLive(summaryReference: old, summaryModelVersion: model,
                priorDays: days, nowUnix: now, calendar: calendar, reuseCalibration: false)
        }
        let rebuilt = try XCTUnwrap(resolve(valid + invalid))
        XCTAssertEqual(rebuilt.calibrationDays, 3)
        XCTAssertEqual(rebuilt.hrMean, 65)
        XCTAssertEqual(rebuilt.lnRMSSDMedian, log(50), accuracy: 1e-10)
        XCTAssertNil(resolve(invalid))
        XCTAssertNil(resolve(Array(valid.prefix(2))))
        XCTAssertNil(resolve(valid + [valid[0]]))
        XCTAssertEqual(resolve([], model: StressEngineV2.modelVersion), old)

        var windows = LiveRRSourceWindows()
        for offset in 0..<180 {
            let time = now - 179 + offset
            let sample = LiveSample(unix: time, heartRate: 60,
                rrIntervalsMS: [offset.isMultiple(of: 2) ? 980 : 1020])
            windows.ingest(LiveRRRecord.received(sample, source: "WHOOP Type-40",
                at: Date(timeIntervalSince1970: Double(time))))
        }
        let result = try XCTUnwrap(StressEngineV2.estimateLive(windows: windows,
            reference: rebuilt, nowUnix: now, onWrist: true, workoutActive: false))
        XCTAssertTrue(result.estimated)
        XCTAssertEqual(result.confidence, .low)
        XCTAssertEqual(result.measuredDurationSeconds, 0)
        XCTAssertNil(StressEngineV2.estimateLive(windows: windows, reference: rebuilt,
            nowUnix: now + 120, onWrist: true, workoutActive: false))
    }

    func testFutureAndExpiredCalibrationRejected() {
        let now = 1_800_000_000
        for end in [now + 1, now - 15 * 86400] {
            let ref = StressEngineV2.QuietAwakeReference(hrMean: 65, hrMAD: 4,
                lnRMSSDMedian: log(50), lnRMSSDMAD: 0.2, calibrationDays: 3,
                dateRangeStart: end - 3 * 86400, dateRangeEnd: end)
            XCTAssertFalse(StressEngineV2.validReference(ref, nowUnix: now))
        }
    }

    func testStressClockShadowWindowDualClockIdentityAndAdversarialCases() throws {
        let baseUnix = 1_798_000_000
        let deviceID = "clock-band-a"
        let otherDeviceID = "clock-band-b"
        let tokenA = try XCTUnwrap(LiveRRRecord.stressDeviceToken(deviceID))
        let tokenB = try XCTUnwrap(LiveRRRecord.stressDeviceToken(otherDeviceID))

        func makeRecord(
            strapUnix: UInt32?,
            subsecQ15: UInt16? = 0,
            receivedAt: Double,
            rr: [Int],
            source: String = "WHOOP Type-40",
            token: String? = tokenA,
            device: String = deviceID,
            generation: UInt64 = 1,
            clockSync: Bool = true,
            prevMaxBand: Double? = nil,
            captureNotificationTime: Double? = nil
        ) -> (LiveRRRecord, Type40ClockResolver.ClockResolution) {
            let sample = LiveSample(unix: Int(floor(receivedAt)), heartRate: 68, rrIntervalsMS: rr)
            let res = Type40ClockResolver.resolve(
                strapUnix: strapUnix,
                subsecQ15: subsecQ15,
                deliveryUnix: receivedAt,
                captureNotificationTime: captureNotificationTime,
                clockSynchronized: clockSync,
                clockOffsetSeconds: 0,
                previousMaxBandUnix: prevMaxBand
            )
            let prov = LiveRRRecord.PacketProvenance(
                strapUnix: strapUnix,
                strapSubsecQ15: subsecQ15,
                packetRevision: 2,
                captureNotificationTime: captureNotificationTime,
                deviceID: device,
                connectionGeneration: generation,
                clockSynchronized: clockSync,
                clockOffsetSeconds: 0,
                measurementUnix: res.resolvedMeasurementUnix,
                staleBufferedAtReceipt: res.staleBufferedAtReceipt,
                clockRejectionReason: res.rejectionReason,
                rrDeclaredCount: rr.count,
                rrInvalidSlotMask: 0,
                packetIdentityKey: LiveRRRecord.packetIdentityKey(
                    source: source,
                    deviceID: device,
                    connectionGeneration: generation,
                    strapUnix: strapUnix,
                    strapSubsecQ15: subsecQ15,
                    receivedAtUnix: receivedAt,
                    sample: sample
                )
            )
            let rec = LiveRRRecord.received(
                sample,
                source: source,
                at: Date(timeIntervalSince1970: receivedAt),
                stressEligibleDeviceToken: token,
                provenance: prov
            )
            return (rec, res)
        }

        var shadow = LiveMeasurementShadowWindow()

        // 1. Genuinely distinct same-receipt-second frames (batched into same phone second 1005)
        let rxSameSec = Double(baseUnix + 105) + 0.25
        let (f1, _) = makeRecord(strapUnix: UInt32(baseUnix + 100), subsecQ15: 0, receivedAt: rxSameSec, rr: [810], captureNotificationTime: 10.1)
        let (f2, _) = makeRecord(strapUnix: UInt32(baseUnix + 101), subsecQ15: 0, receivedAt: rxSameSec + 0.2, rr: [825], captureNotificationTime: 10.3)
        let (f3, _) = makeRecord(strapUnix: UInt32(baseUnix + 101), subsecQ15: 16384, receivedAt: rxSameSec + 0.3, rr: [830], captureNotificationTime: 10.4)
        XCTAssertEqual(shadow.ingest(f1, requiredDeviceToken: tokenA, currentGeneration: 1), .accepted)
        XCTAssertEqual(shadow.ingest(f2, requiredDeviceToken: tokenA, currentGeneration: 1), .accepted)
        XCTAssertEqual(shadow.ingest(f3, requiredDeviceToken: tokenA, currentGeneration: 1), .accepted)
        XCTAssertEqual(shadow.stats.acceptedPackets, 3)
        XCTAssertEqual(shadow.stats.sameReceiptSecondDistinctCount, 2)
        var replay = LiveMeasurementShadowWindow()
        XCTAssertNotEqual(replay, shadow)
        for frame in [f1, f2, f3] {
            XCTAssertEqual(replay.ingest(frame, requiredDeviceToken: tokenA, currentGeneration: 1), .accepted)
        }
        XCTAssertEqual(replay, shadow)

        // 2. Exact duplicate is idempotent and does not count extra beats
        XCTAssertEqual(shadow.ingest(f1, requiredDeviceToken: tokenA, currentGeneration: 1), .ignoredDuplicate)
        XCTAssertEqual(shadow.stats.exactDuplicatesIgnored, 1)

        // 3. Conflicting duplicate prefers richer RR payload
        let (f1Richer, _) = makeRecord(strapUnix: UInt32(baseUnix + 100), subsecQ15: 0, receivedAt: rxSameSec + 0.4, rr: [810, 815])
        XCTAssertEqual(shadow.ingest(f1Richer, requiredDeviceToken: tokenA, currentGeneration: 1), .updatedPreferredRetransmission)
        XCTAssertEqual(shadow.stats.conflictingDuplicatesReplaced, 1)

        // 4. Late / out-of-order frame placed by logical strap time, not delivery time
        let (f103, _) = makeRecord(strapUnix: UInt32(baseUnix + 103), subsecQ15: 0, receivedAt: Double(baseUnix + 106), rr: [840])
        let (f102Late, _) = makeRecord(strapUnix: UInt32(baseUnix + 102), subsecQ15: 0, receivedAt: Double(baseUnix + 107), rr: [835])
        XCTAssertEqual(shadow.ingest(f103, requiredDeviceToken: tokenA, currentGeneration: 1), .accepted)
        XCTAssertEqual(shadow.ingest(f102Late, requiredDeviceToken: tokenA, currentGeneration: 1), .accepted)
        XCTAssertEqual(shadow.stats.outOfOrderAcceptedCount, 1)
        let ordered = shadow.entriesBySource(at: baseUnix + 110)["WHOOP Type-40"] ?? []
        XCTAssertEqual(ordered.map(\.measurementSecond), [baseUnix + 100, baseUnix + 101, baseUnix + 101, baseUnix + 102, baseUnix + 103])

        // 5. Invalid/zero/unsynced clock rejected
        let (zeroClock, _) = makeRecord(strapUnix: 0, receivedAt: Double(baseUnix + 108), rr: [800])
        XCTAssertEqual(shadow.ingest(zeroClock, requiredDeviceToken: tokenA, currentGeneration: 1), .rejectedInvalidOrUnsyncedClock)
        let (unsynced, _) = makeRecord(strapUnix: UInt32(baseUnix + 104), receivedAt: Double(baseUnix + 108), rr: [800], clockSync: false)
        XCTAssertEqual(shadow.ingest(unsynced, requiredDeviceToken: tokenA, currentGeneration: 1), .rejectedInvalidOrUnsyncedClock)

        // 6. Future clock and old stale buffered receipt rejected (does NOT refresh buffer)
        let (futurePkt, _) = makeRecord(strapUnix: UInt32(baseUnix + 150), receivedAt: Double(baseUnix + 108), rr: [800])
        XCTAssertEqual(shadow.ingest(futurePkt, requiredDeviceToken: tokenA, currentGeneration: 1), .rejectedFutureTimestamp)
        let (staleOld, _) = makeRecord(strapUnix: UInt32(baseUnix - 500), receivedAt: Double(baseUnix + 108), rr: [800])
        XCTAssertEqual(shadow.ingest(staleOld, requiredDeviceToken: tokenA, currentGeneration: 1), .rejectedStaleBuffered)
        var receiptWin = LiveRRSourceWindows()
        receiptWin.ingest(staleOld)
        XCTAssertTrue(receiptWin.coverage(at: baseUnix + 108).isEmpty, "New receipt must never make old buffered evidence fresh")

        // 7. Wrap / clock reset fences old epoch
        let (wrapped, wrapRes) = makeRecord(strapUnix: UInt32(baseUnix - 600), receivedAt: Double(baseUnix + 109), rr: [800], prevMaxBand: Double(baseUnix + 103))
        XCTAssertTrue(wrapRes.clockResetDetected)
        XCTAssertEqual(shadow.ingest(wrapped, requiredDeviceToken: tokenA, currentGeneration: 1), .rejectedClockResetOrWrap)
        XCTAssertEqual(shadow.stats.clockResetFences, 1)

        // 8. Cross-transport sources stay separated (never summed)
        let (t40, _) = makeRecord(strapUnix: UInt32(baseUnix + 200), receivedAt: Double(baseUnix + 200), rr: [800])
        let (sig, _) = makeRecord(strapUnix: nil, receivedAt: Double(baseUnix + 200) + 0.1, rr: [805], source: "Bluetooth 2A37")
        XCTAssertEqual(shadow.ingest(t40, requiredDeviceToken: tokenA, currentGeneration: 1), .accepted)
        XCTAssertEqual(shadow.ingest(sig, requiredDeviceToken: tokenA, currentGeneration: 1), .accepted)
        XCTAssertEqual(shadow.stats.crossTransportPacketsBySource["WHOOP Type-40"], 6)
        XCTAssertEqual(shadow.stats.crossTransportPacketsBySource["Bluetooth 2A37"], 1)
        let cov = shadow.coverage(at: baseUnix + 200)
        XCTAssertEqual(cov.count, 2)

        // 9. Reconnect/generation mismatch & device switch isolation & immutable Codable replay
        let (staleGen, _) = makeRecord(strapUnix: UInt32(baseUnix + 201), receivedAt: Double(baseUnix + 201), rr: [810], generation: 1)
        XCTAssertEqual(shadow.ingest(staleGen, requiredDeviceToken: tokenA, currentGeneration: 2), .rejectedDeviceOrGenerationMismatch)
        let (otherDev, _) = makeRecord(strapUnix: UInt32(baseUnix + 201), receivedAt: Double(baseUnix + 201), rr: [810], token: tokenB, device: otherDeviceID, generation: 2)
        XCTAssertEqual(shadow.ingest(otherDev, requiredDeviceToken: tokenB, currentGeneration: 2), .accepted)
        XCTAssertEqual(shadow.boundDeviceToken, tokenB)

        // Codable backward compatibility with legacy JSON missing provenance
        let legacyJSON = #"{"id":"old-1","source":"WHOOP Type-40","receivedAtUnix":1798000000,"sample":{"unix":1798000000,"heartRate":70,"rrIntervalsMS":[800,810]}}"#
        let decodedLegacy = try JSONDecoder().decode(LiveRRRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decodedLegacy.provenance)
        let encodedWithProv = try JSONEncoder().encode(f1)
        let decodedWithProv = try JSONDecoder().decode(LiveRRRecord.self, from: encodedWithProv)
        XCTAssertEqual(decodedWithProv, f1)
    }
}
