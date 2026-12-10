import Foundation
import XCTest
@testable import Strap

/// Export-to-replay round trip. Synthetic data only; establishes that the
/// exported sensor schema carries every field the replay CLI reads.
final class SleepStagingDiagnosticsExportTests: XCTestCase {
    private let start = 1_800_000_000

    private func sample(_ offset: Int, hr: Int, rr: [Int], state: Int?) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(offset),
                                     unix: UInt32(start + offset), subsecQ15: 0),
            heartRate: hr,
            rrIntervalsMS: rr,
            dynamicAccelG: 0.0123,
            gravityXG: 0.0,
            gravityYG: 0.5,
            gravityZG: 1.0,
            sleepState: state
        )
    }

    private func night(seconds: Int) -> [V18Sample] {
        (0..<seconds).map { offset in
            // Repeated identical RR values are legitimate and must survive export.
            sample(offset, hr: 58 + offset % 3, rr: offset % 5 == 0 ? [1000, 1000] : [1020], state: offset % 2)
        }
    }

    /// Mirrors the field handling of tools/replay_staging_v2.swift.
    private func parse(_ csv: String) -> (header: [String], rows: [[String]]) {
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: true).map {
            $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        }
        return (lines[0], Array(lines.dropFirst()))
    }

    func testSensorHeaderIsExactReplaySchema() throws {
        let period = SleepPeriod(startUnix: start, endUnix: start + 599, quietFraction: 0.9,
                                 meanHR: 58, wakeEvents: 0)
        let csv = try SleepStagingDiagnosticsExport.sensorCSV(samples: night(seconds: 600), period: period)
        XCTAssertEqual(parse(csv).header, SleepStagingDiagnosticsExport.sensorHeader)
    }

    func testExportToReplayRoundTripPreservesStagerInput() throws {
        let samples = night(seconds: 600)
        let period = SleepPeriod(startUnix: start, endUnix: start + 599, quietFraction: 0.9,
                                 meanHR: 58, wakeEvents: 0)
        let csv = try SleepStagingDiagnosticsExport.sensorCSV(samples: samples, period: period)
        let parsed = parse(csv)
        XCTAssertEqual(parsed.rows.count, samples.count)

        let columns = Dictionary(uniqueKeysWithValues: parsed.header.enumerated().map { ($1, $0) })
        for (row, original) in zip(parsed.rows, samples) {
            XCTAssertEqual(Int(row[columns["unix"]!]), original.unix)
            XCTAssertEqual(Int(row[columns["heart_rate_bpm"]!]), original.heartRate)
            XCTAssertEqual(row[columns["rr_ms"]!],
                           original.rrIntervalsMS.map(String.init).joined(separator: "|"))
            XCTAssertEqual(Int(row[columns["band_state"]!]), original.sleepState)
            XCTAssertEqual(Double(row[columns["gravity_z_g"]!]), original.gravityZG)
            XCTAssertEqual(Int(row[columns["window_start_unix"]!]), start)
            XCTAssertEqual(Int(row[columns["window_end_unix"]!]), start + 600)
        }
    }

    func testIdenticalConsecutiveRRIntervalsSurviveExport() throws {
        let period = SleepPeriod(startUnix: start, endUnix: start + 9, quietFraction: 0.9,
                                 meanHR: 58, wakeEvents: 0)
        let csv = try SleepStagingDiagnosticsExport.sensorCSV(samples: night(seconds: 10), period: period)
        let rrColumn = parse(csv).header.firstIndex(of: "rr_ms")!
        XCTAssertEqual(parse(csv).rows[0][rrColumn], "1000|1000")
    }

    func testExportIsDeterministicAndRefusesEmptyWindow() throws {
        let period = SleepPeriod(startUnix: start, endUnix: start + 599, quietFraction: 0.9,
                                 meanHR: 58, wakeEvents: 0)
        let samples = night(seconds: 600)
        XCTAssertEqual(try SleepStagingDiagnosticsExport.sensorCSV(samples: samples, period: period),
                       try SleepStagingDiagnosticsExport.sensorCSV(samples: samples.reversed(), period: period))
        let outside = SleepPeriod(startUnix: start + 10_000, endUnix: start + 10_599, quietFraction: 0.9,
                                  meanHR: 58, wakeEvents: 0)
        XCTAssertThrowsError(try SleepStagingDiagnosticsExport.sensorCSV(samples: samples, period: outside))
    }

    func testDiagnosticsBundleContainsSensorTracesAndSummary() throws {
        let period = SleepPeriod(startUnix: start, endUnix: start + 599, quietFraction: 0.9,
                                 meanHR: 58, wakeEvents: 0)
        let files = try SleepStagingDiagnosticsExport.diagnostics(
            samples: night(seconds: 600), period: period,
            timezoneIdentifier: "UTC", sessionID: "synthetic-1")
        XCTAssertNotNil(files["sensor.csv"])
        XCTAssertNotNil(files["summary.csv"])
        XCTAssertNotNil(files["trace-v1_production.csv"])
        XCTAssertNotNil(files["trace-v2_defaults_equal_v1.csv"])
    }
}
