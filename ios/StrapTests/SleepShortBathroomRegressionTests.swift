import Foundation
import XCTest
@testable import Strap

/// A real-world regression shape: a brief bathroom wake must not end the night.
/// Synthetic fixtures establish lifecycle behavior, not WHOOP score parity.
final class SleepShortBathroomRegressionTests: XCTestCase {
    private func sample(_ unix: Int, hr: Int, accel: Double, state: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80,
                                     recordIndex: UInt32(unix % 100000),
                                     unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr,
            rrIntervalsMS: [60000 / max(1, hr)],
            dynamicAccelG: accel,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: nil,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: state,
            cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    func testTwoAndThreeMinuteBathroomWakePreservesSingleNight() {
        let base = 1_795_039_200
        for bathroomSeconds in [120, 180] {
            var samples: [V18Sample] = []
            // Establish an observed waking HR reference before sleep.
            samples += (0..<1800).map { sample(base + $0, hr: 85, accel: 0.15, state: 0) }
            let sleepStart = base + 1800
            let bathroomStart = sleepStart + 3 * 3600
            samples += (sleepStart..<bathroomStart).map {
                sample($0, hr: 55, accel: 0.01, state: 2)
            }
            let resumed = bathroomStart + bathroomSeconds
            samples += (bathroomStart..<resumed).map {
                sample($0, hr: 88, accel: 0.20, state: 3)
            }
            let sleepEnd = resumed + 3 * 3600
            samples += (resumed..<sleepEnd).map {
                sample($0, hr: 54, accel: 0.01, state: 2)
            }
            samples += (sleepEnd..<(sleepEnd + 1800)).map {
                sample($0, hr: 85, accel: 0.15, state: 0)
            }
            let nights = SleepDetect.detect(samples)
            XCTAssertEqual(nights.count, 1, "Bathroom wake \(bathroomSeconds)s should preserve one night")
            guard let night = nights.first else { continue }
            XCTAssertEqual(night.startUnix, sleepStart)
            XCTAssertEqual(night.endUnix, sleepEnd - 1)
            XCTAssertGreaterThanOrEqual(night.wakeEvents, 1)
            let stages = SleepStager.stage(samples: samples, period: night)
            XCTAssertGreaterThanOrEqual(stages.wakeMinutes, Double(bathroomSeconds) / 60.0)
            XCTAssertGreaterThan(stages.asleepMinutes, 300)
        }
    }
}
