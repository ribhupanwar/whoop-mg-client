import XCTest
@testable import Strap

private func detectorSample(_ unix: Int,
                         hr: Int = 60,
                         rr: [Int] = [900],
                         temp: Double? = 33.1,
                         motion: Double? = 0.02,
                         spo2Raw: Int? = 0x62,
                         nativeRespRate: Int? = nil,
                         statusWord2: Int? = nil,
                         rrDeclaredCount: Int? = nil,
                         rrInvalidSlotMask: Int? = nil,
                         auxiliaryDiagnostics: V18AuxiliaryDiagnostics? = nil) -> V18Sample {
    let oxygen = V18Decoder.spo2Candidate(raw: spo2Raw)
    return V18Sample(
        header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
        heartRate: hr,
        rrIntervalsMS: rr,
        dynamicAccelG: motion,
        gravityXG: 0,
        gravityYG: 0,
        gravityZG: 1,
        stepCounter: 100,
        stepCadence: nil,
        activityClass: 0,
        skinTempC: temp,
        tempAux1C: nil,
        tempAux2C: nil,
        sleepStateByte: nil,
        sleepState: 2,
        cardiacFlags: nil,
        hrQualityFlags: 5,
        spo2CandidateRaw: spo2Raw,
        spo2CandidatePct: oxygen.pct,
        spo2CandidateKind: oxygen.kind,
        signalQualityLogVariance: 0.1,
        psnrB: 12,
        psnrA: 14,
        rrPaddingValid: true,
        rrDeclaredCount: rrDeclaredCount,
        rrInvalidSlotMask: rrInvalidSlotMask,
        nativeRespRateRPM: nativeRespRate,
        heartRateAlt: nil,
        statusWord: nil,
        statusWord1: nil,
        statusWord2: statusWord2,
        auxiliaryDiagnostics: auxiliaryDiagnostics
    )
}

final class HistoryDetectorCheckpointCancellationTests: XCTestCase {
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("detector.sqlite") }
    private let base = 1_800_000_000

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func night() -> [V18Sample] {
        (0..<4500).map { index in
            detectorSample(base + index, hr: index < 600 ? 75 : 55, motion: index < 600 ? 0.2 : 0.01)
        }
    }

    private func indiaCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        return calendar
    }

    /// Cancels from inside detection, then returns what that pass computed.
    private func cancelledPass(_ samples: [V18Sample], calendar: Calendar) throws -> [SleepPeriod] {
        var cancelled = false
        let result = try HistoryAnalysisCache(url: url).sleepPeriods(
            samples: samples, calendar: calendar,
            traceSink: { _ in cancelled = true },
            shouldContinue: { !cancelled })
        XCTAssertTrue(cancelled, "The fixture must cancel while detection is running")
        XCTAssertFalse(result.reused)
        return result.periods
    }

    func testPassCancelledDuringDetectionKeepsTheCompletedCheckpoint() throws {
        let calendar = try indiaCalendar()
        let samples = night()
        let first = try cancelledPass(samples, calendar: calendar)

        let second = try HistoryAnalysisCache(url: url).sleepPeriods(samples: samples, calendar: calendar)
        XCTAssertTrue(second.reused)
        XCTAssertEqual(second.periods, first)
        XCTAssertEqual(second.periods, SleepDetect.detect(samples, calendar: calendar))
    }

    func testCheckpointFromCancelledPassIsRejectedAfterHistoryChanges() throws {
        let calendar = try indiaCalendar()
        let samples = night()
        _ = try cancelledPass(samples, calendar: calendar)

        let appended = samples + [detectorSample(base + samples.count, hr: 55, motion: 0.01)]
        let afterAppend = try HistoryAnalysisCache(url: url).sleepPeriods(samples: appended, calendar: calendar)
        XCTAssertFalse(afterAppend.reused)
        XCTAssertEqual(afterAppend.periods, SleepDetect.detect(appended, calendar: calendar))

        var edited = appended
        edited[0] = detectorSample(base, hr: 76, motion: 0.2)
        XCTAssertFalse(try HistoryAnalysisCache(url: url)
            .sleepPeriods(samples: edited, calendar: calendar).reused)
    }

    func testCacheOnlyCommitLeavesTheHydrationTokenUnchanged() throws {
        let writer = try HistoryDatabase(url: url)
        let analysisConnection = try HistoryDatabase(url: url)
        let before = try writer.hydrationDataVersion()
        try analysisConnection.cache([1], key: "derived", fingerprint: "input")
        let after = try writer.hydrationDataVersion()

        XCTExpectFailure("Known defect: PRAGMA data_version also moves for derived-cache commits, "
            + "so unchanged history is treated as changed on the next hydration.")
        XCTAssertEqual(after, before)
    }
}
