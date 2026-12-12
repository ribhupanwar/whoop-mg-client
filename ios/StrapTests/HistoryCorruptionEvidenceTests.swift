import XCTest
@testable import Strap

final class HistoryCorruptionEvidenceTests: XCTestCase {
    private let base = 1_800_000_000
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var databaseURL: URL { directory.appendingPathComponent("history.sqlite") }

    private func sample(_ offset: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(offset),
                                     unix: UInt32(base + offset), subsecQ15: 0),
            heartRate: 62, rrIntervalsMS: [920], dynamicAccelG: 0.02,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: 100, stepCadence: nil, activityClass: 0,
            skinTempC: 33.4, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func rows(at url: URL) throws -> Int {
        try HistoryDatabase(url: url).samples(from: base, through: base + 100).count
    }

    func testRowsThatExistOnlyInTheWALSurviveInThePreservedPair() throws {
        let writer = try HistoryDatabase(url: databaseURL)
        XCTAssertEqual(try writer.commit((0..<12).map { sample($0) }, token: "seed"), 12)

        // The open writer keeps the committed rows in the WAL.
        try withExtendedLifetime(writer) {
            let mainOnly = directory.appendingPathComponent("main-only.sqlite")
            try FileManager.default.copyItem(at: databaseURL, to: mainOnly)
            XCTAssertEqual(try rows(at: mainOnly), 0, "A main-file copy alone loses committed rows")

            let preserved = try XCTUnwrap(HistoryCorruptionEvidence.preserveWALPair(databaseURL: databaseURL))
            XCTAssertEqual(try HistoryCorruptionEvidence.preserveWALPair(databaseURL: databaseURL), preserved)
            let quarantined = try FileManager.default.contentsOfDirectory(
                atPath: preserved.deletingLastPathComponent().path)
            XCTAssertEqual(quarantined.count, 2, "Retries must not accumulate copies")
            XCTAssertEqual(try rows(at: preserved), 12)
        }
    }

    func testHealthyDatabaseIsLeftAlone() throws {
        let writer = try HistoryDatabase(url: databaseURL)
        XCTAssertEqual(try writer.commit([sample(0)], token: "seed"), 1)
        try withExtendedLifetime(writer) {
            XCTAssertNil(try HistoryCorruptionEvidence.preserveIfCorrupt(databaseURL: databaseURL))
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("quarantine").path))
    }

    func testCorruptDatabaseKeepsItsSidecarBytesAndOriginals() throws {
        let main = Data("NOT_A_VALID_SQLITE_HEADER_CORRUPT_STORE_TEST".utf8)
        let log = Data(repeating: 0x5A, count: 256)
        let logURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        try main.write(to: databaseURL)
        try log.write(to: logURL)

        let preserved = try XCTUnwrap(HistoryCorruptionEvidence.preserveIfCorrupt(databaseURL: databaseURL))
        XCTAssertEqual(try Data(contentsOf: preserved), main)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: preserved.path + "-wal")), log)
        XCTAssertEqual(try Data(contentsOf: databaseURL), main)
    }
}
