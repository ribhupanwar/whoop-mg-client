import Foundation
import XCTest
@testable import Strap

final class NightVitalReferenceAuditTests: XCTestCase {
    private let start = 1_767_312_000
    private var end: Int { start + 600 }

    private func row(temp: String = "33", oxygen: String = "96", source: String = "WHOOP",
                     startShift: Int = 0) -> WhoopCSVImport.SupplementalRecord {
        let iso = ISO8601DateFormatter()
        return .init(source: "physiological_cycles", fields: [
            "Sleep onset": iso.string(from: Date(timeIntervalSince1970: Double(start + startShift))),
            "Wake onset": iso.string(from: Date(timeIntervalSince1970: Double(end))),
            "Skin temp (celsius)": temp, "Blood oxygen %": oxygen, "Source": source])
    }

    private func sample(_ unix: Int, temp: Double? = 34, oxygen: Int? = 97,
                        motion: Double? = 0.01, hr: Int = 60) -> V18Sample {
        .init(header: .init(version: 18, flags: 0, recordIndex: UInt32(unix - start + 1),
                            unix: UInt32(unix), subsecQ15: 0),
              heartRate: hr, dynamicAccelG: motion, skinTempC: temp,
              tempAux1C: 29, tempAux2C: 30,
              spo2CandidateRaw: oxygen, spo2CandidatePct: oxygen,
              spo2CandidateKind: oxygen == nil ? .absent : .pct, psnrA: 40)
    }

    func testExplicitUnitAndSourceAndConflictGates() {
        let clean = NightVitalReferenceAudit.references(["physiological_cycles": [row(), row()]])
        XCTAssertEqual(clean.rows.count, 1)
        XCTAssertEqual(clean.rows.first?.temperatureC, 33)
        XCTAssertEqual(clean.rows.first?.oxygenPct, 96)
        let conflict = NightVitalReferenceAudit.references(["physiological_cycles": [row(), row(temp: "34")]])
        XCTAssertTrue(conflict.rows.isEmpty)
        XCTAssertEqual(conflict.ambiguous, 1)
        XCTAssertTrue(NightVitalReferenceAudit.references(["physiological_cycles": [row(source: "STRAP")]]).rows.isEmpty)
        XCTAssertTrue(NightVitalReferenceAudit.references(["physiological_cycles": [row(temp: "NaN", oxygen: "0.97")]]).rows.isEmpty)
    }

    func testSameWindowAndMissingnessAndNoAuxiliarySubstitution() throws {
        let ref = try XCTUnwrap(NightVitalReferenceAudit.references(["physiological_cycles": [row()]]).rows.first)
        let qualified = (start..<(start + 300)).map { sample($0) }
        let result = NightVitalReferenceAudit.evaluate(ref, samples: qualified + [sample(end, temp: 42)])
        XCTAssertEqual(result.retainedSeconds, 300)
        XCTAssertEqual(result.expectedSeconds, 600)
        XCTAssertEqual(result.skinEligibleSeconds, 300)
        XCTAssertEqual(result.skinMedianCandidateC, 34)
        XCTAssertEqual(result.auxiliary61MedianCandidateC, 29)
        XCTAssertEqual(result.auxiliary63MedianCandidateC, 30)
        XCTAssertEqual(result.oxygenHighSignalCandidate, 97)
        let absent = NightVitalReferenceAudit.evaluate(ref,
            samples: (start..<(start + 300)).map { sample($0, temp: nil, oxygen: nil) })
        XCTAssertNil(absent.skinMedianCandidateC)
        XCTAssertNotNil(absent.auxiliary61MedianCandidateC)
        XCTAssertNil(absent.oxygenHighSignalCandidate)
        let moved = NightVitalReferenceAudit.evaluate(ref,
            samples: (start..<(start + 300)).map { sample($0, motion: nil) })
        XCTAssertNil(moved.skinMedianCandidateC)
        XCTAssertNil(moved.oxygenHighSignalCandidate)
    }

    func testDatabaseReplayProducesDescriptiveDifferencesWithoutMutatingHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("test.sqlite"))
        let samples = (start..<(start + 300)).map { sample($0) }
        _ = try db.commit(samples)
        let report = try NightVitalReferenceAudit.run(sources: ["physiological_cycles": [row()]], database: db)
        XCTAssertEqual(report.referenceNights, 1)
        XCTAssertEqual(report.nights.count, 1)
        XCTAssertEqual(report.skinComparison.pairedNights, 1)
        XCTAssertEqual(report.skinComparison.meanAbsoluteDifference, 1)
        XCTAssertEqual(report.oxygenHighSignalComparison.meanAbsoluteDifference, 1)
        XCTAssertEqual(try db.samples(from: start, through: end - 1), samples)
        XCTAssertNil(try db.metadata("last_history_chunk"))
    }
}
