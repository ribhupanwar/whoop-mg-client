import Foundation
import XCTest

#if canImport(Strap)
@testable import Strap
#endif

/// Synthetic input for the complete production detector, not a copied detector.
/// Kept outside the app test target because the first test intentionally expresses
/// a proposed fragment-entry contract that fails on the audited reference source.
/// This test does not establish a physiological error or the owner's night outcome.
final class SleepDetectFragmentEntryReproducer: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return value
    }

    private var firstStart: Int {
        Int(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 5, hour: 23, minute: 0
        ))!.timeIntervalSince1970)
    }

    private func row(_ unix: Int, hr: Int, accel: Double, state: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 0x80, recordIndex: UInt32(unix),
                unix: UInt32(unix), subsecQ15: 0
            ),
            heartRate: hr,
            rrIntervalsMS: [],
            dynamicAccelG: accel,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: state << 4, sleepState: state,
            cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    private func rows(_ range: Range<Int>, hr: Int, accel: Double, state: Int) -> [V18Sample] {
        range.map { row($0, hr: hr, accel: accel, state: state) }
    }

    func testFiftyMinuteMotionDelimitedFirstFragmentReachesNocturnalMerge() throws {
        let firstEnd = firstStart + 50 * 60
        let resumedStart = firstEnd + 10 * 60
        let finalEnd = resumedStart + 4 * 3600
        var samples = rows((firstStart - 30 * 60)..<firstStart, hr: 90, accel: 0.20, state: 0)
        samples += rows(firstStart..<firstEnd, hr: 55, accel: 0.007, state: 2)
        samples += rows(firstEnd..<resumedStart, hr: 80, accel: 0.10, state: 3)
        samples += rows(resumedStart..<finalEnd, hr: 55, accel: 0.007, state: 2)
        samples += rows(finalEnd..<(finalEnd + 30 * 60), hr: 90, accel: 0.20, state: 0)

        var trace: [[String: Any]] = []
        let detected = SleepDetect.detect(samples, calendar: calendar, traceSink: { trace.append($0) })
        let rejectedAtEntry = trace.contains {
            ($0["gate"] as? String) == "preSplitMinSleep"
                && ($0["verdict"] as? String) == "dropped"
                && ($0["start"] as? Int) == firstStart
        }
        print("FRAGMENT_ENTRY_RESULT expectedStart=\(firstStart) actualStart=\(detected.first?.startUnix ?? -1) preSplitRejected=\(rejectedAtEntry) periods=\(detected.count)")

        // Establish the narrower existing helper contract using identical sensor
        // rows. This does not bypass detect() in the tested assertion below.
        let first = SleepPeriod(startUnix: firstStart, endUnix: firstEnd - 1,
                                quietFraction: 1, meanHR: 55, wakeEvents: 0)
        let resumed = SleepPeriod(startUnix: resumedStart, endUnix: finalEnd - 1,
                                  quietFraction: 1, meanHR: 55, wakeEvents: 0)
        let directMerge = SleepDetect.mergeNocturnalPeriods(
            [first, resumed], samples: samples, calendar: calendar
        )
        XCTAssertEqual(directMerge.count, 1,
                       "Fixture must qualify under the existing merge helper's rules")
        XCTAssertEqual(directMerge.first?.startUnix, firstStart)

        XCTAssertEqual(detected.count, 1)
        let night = try XCTUnwrap(detected.first)
        XCTAssertEqual(night.startUnix, firstStart,
                       "Full detect() must allow the qualifying 50-minute first fragment to reach nocturnal merging; audited source rejects it at preSplitMinSleep")
        XCTAssertEqual(night.endUnix, finalEnd - 1)
    }

    func testIsolatedFiftyMinuteNocturnalFragmentRemainsRejected() {
        let end = firstStart + 50 * 60
        var samples = rows((firstStart - 30 * 60)..<firstStart, hr: 90, accel: 0.20, state: 0)
        samples += rows(firstStart..<end, hr: 55, accel: 0.007, state: 2)
        samples += rows(end..<(end + 30 * 60), hr: 90, accel: 0.20, state: 0)
        let detected = SleepDetect.detect(samples, calendar: calendar)
        XCTAssertTrue(detected.isEmpty,
                      "An isolated sub-hour fragment must still fail the final minimum-duration rule")
    }

    static var allTests: [(String, (SleepDetectFragmentEntryReproducer) -> () throws -> Void)] {
        [
            ("testFiftyMinuteMotionDelimitedFirstFragmentReachesNocturnalMerge",
             testFiftyMinuteMotionDelimitedFirstFragmentReachesNocturnalMerge),
            ("testIsolatedFiftyMinuteNocturnalFragmentRemainsRejected",
             testIsolatedFiftyMinuteNocturnalFragmentRemainsRejected)
        ]
    }
}
