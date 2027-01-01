import Foundation
import XCTest
@testable import Strap

/// Checks that the streaming export writes the same bytes as the in-memory path,
/// and that the sensor chunking does not change the output. Synthetic data only.
final class SleepStagingStreamingExportTests: XCTestCase {
    private let start = 1_800_000_000
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("stream-export-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func night(seconds: Int) -> [V18Sample] {
        var samples: [V18Sample] = []
        samples.reserveCapacity(seconds)
        for offset in 0..<seconds {
            let header = BandRecordHeader(version: 18, flags: 0x80,
                                          recordIndex: UInt32(offset),
                                          unix: UInt32(start + offset), subsecQ15: 0)
            let hr: Int = 58 + offset % 3
            let rr: [Int] = offset % 5 == 0 ? [1000, 1000] : [1020]
            let state: Int = offset % 2
            let sample = V18Sample(header: header, heartRate: hr, rrIntervalsMS: rr,
                                   dynamicAccelG: 0.0123, gravityXG: 0.0,
                                   gravityYG: 0.5, gravityZG: 1.0, sleepState: state)
            samples.append(sample)
        }
        return samples
    }

    private func period(seconds: Int) -> SleepPeriod {
        SleepPeriod(startUnix: start, endUnix: start + seconds - 1, quietFraction: 0.9,
                    meanHR: 58, wakeEvents: 0)
    }

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    func testStreamedSensorFileMatchesInMemorySensorCSVAcrossChunks() throws {
        // More rows than one chunk, so the chunk boundary is exercised.
        let seconds = SleepStagingDiagnosticsExport.sensorChunkRows * 2 + 137
        let samples = night(seconds: seconds)
        let window = period(seconds: seconds)
        let directory = scratch.appendingPathComponent("streamed", isDirectory: true)
        try SleepStagingDiagnosticsExport.writeDiagnostics(
            samples: samples, period: window, timezoneIdentifier: "UTC",
            sessionID: "synthetic-chunks", to: directory, variants: [])
        let streamed = try read(directory.appendingPathComponent("sensor.csv"))
        XCTAssertEqual(streamed, try SleepStagingDiagnosticsExport.sensorCSV(samples: samples, period: window))
    }

    func testStreamingWriterMatchesInMemoryDiagnosticsByteForByte() throws {
        let seconds = 600
        let samples = night(seconds: seconds)
        let window = period(seconds: seconds)
        let inMemory = try SleepStagingDiagnosticsExport.diagnostics(
            samples: samples, period: window, timezoneIdentifier: "UTC", sessionID: "synthetic-1")

        let directory = scratch.appendingPathComponent("streamed-full", isDirectory: true)
        let names = try SleepStagingDiagnosticsExport.writeDiagnostics(
            samples: samples, period: window, timezoneIdentifier: "UTC",
            sessionID: "synthetic-1", to: directory)

        XCTAssertEqual(Set(names), Set(inMemory.keys))
        for name in inMemory.keys {
            XCTAssertEqual(try read(directory.appendingPathComponent(name)), inMemory[name], name)
        }
    }

    func testNoPartialFilesRemainAfterSuccessfulStreamingWrite() throws {
        let seconds = 300
        let directory = scratch.appendingPathComponent("no-partials", isDirectory: true)
        try SleepStagingDiagnosticsExport.writeDiagnostics(
            samples: night(seconds: seconds), period: period(seconds: seconds),
            timezoneIdentifier: "UTC", sessionID: "synthetic-2", to: directory)
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(entries.contains { $0.hasSuffix(".partial") })
        XCTAssertTrue(entries.contains("summary.csv"))
    }

    func testStreamingWriterRefusesEmptyWindowBeforeWritingAnything() throws {
        let directory = scratch.appendingPathComponent("refused", isDirectory: true)
        let outside = period(seconds: 600)
        let far = SleepPeriod(startUnix: start + 10_000, endUnix: start + 10_599,
                              quietFraction: 0.9, meanHR: 58, wakeEvents: 0)
        XCTAssertThrowsError(try SleepStagingDiagnosticsExport.writeDiagnostics(
            samples: night(seconds: 600), period: far,
            timezoneIdentifier: "UTC", sessionID: "synthetic-3", to: directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("sensor.csv").path))
        _ = outside
    }
}
