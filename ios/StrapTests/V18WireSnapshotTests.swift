import Foundation
import XCTest
@testable import Strap

final class V18WireSnapshotTests: XCTestCase {
    private let unix: UInt32 = 1_796_000_000

    private func put16(_ word: UInt16, at i: Int, into bytes: inout [UInt8]) {
        bytes[i] = UInt8(truncatingIfNeeded: word)
        bytes[i + 1] = UInt8(truncatingIfNeeded: word >> 8)
    }

    private func put32(_ word: UInt32, at i: Int, into bytes: inout [UInt8]) {
        put16(UInt16(truncatingIfNeeded: word), at: i, into: &bytes)
        put16(UInt16(truncatingIfNeeded: word >> 16), at: i + 2, into: &bytes)
    }

    func testWireSnapshotRetainsExactRawEvidenceWithoutPromotingMetrics() throws {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 47; bytes[1] = 18; bytes[2] = 0x80
        put32(7, at: 3, into: &bytes)
        put32(unix, at: 7, into: &bytes)
        put16(123, at: 11, into: &bytes)
        bytes[14] = 60
        bytes[24] = 0x40; bytes[25] = 1; bytes[26] = 0x23; bytes[27] = 0x91
        bytes[28] = 0x80; bytes[29] = 65; bytes[30] = 66; bytes[31] = 67; bytes[32] = 255
        put16(12, at: 49, into: &bytes)
        put16(99, at: 53, into: &bytes)
        bytes[56] = 0x10
        put16(0, at: 67, into: &bytes)
        put16(1, at: 69, into: &bytes)
        put16(2, at: 71, into: &bytes)
        bytes[74] = 98; bytes[97] = 0; bytes[98] = 17; bytes[99] = 0
        bytes[100] = 0x80; bytes[101] = 42
        let sample = try XCTUnwrap(V18Decoder.decode(bytes))
        let measuredAt = Date(timeIntervalSince1970: Double(unix))
        let now = measuredAt.addingTimeInterval(1200)
        let snapshot = try XCTUnwrap(NativeSensorSnapshot.build(
            latestSample: sample, statusPacket: nil, statusObservedAt: nil,
            fallbackWristState: .onWrist, fallbackWristObservedAt: now))
        let evidence = try XCTUnwrap(snapshot.wireEvidence)
        XCTAssertEqual(evidence.recordIndex, 7)
        XCTAssertEqual(evidence.unix, unix)
        XCTAssertEqual(evidence.subsecQ15, 123)
        XCTAssertEqual(evidence.cardiacWordRaw, 0x91230140)
        XCTAssertEqual(evidence.secondCardiacWordRaw, 0x43424180)
        XCTAssertEqual(evidence.cardiacStatusRaw, 255)
        XCTAssertEqual(evidence.primaryStepCounterRaw, 12)
        XCTAssertEqual(evidence.hardwareStepCounterCandidate, 99)
        XCTAssertEqual(evidence.softwareStepCounterCandidate, 12)
        XCTAssertEqual(evidence.stepOverrideRaw, 0x10)
        XCTAssertEqual(evidence.signalByte97Raw, 0)
        XCTAssertEqual(evidence.opticalBRaw98, 17)
        XCTAssertEqual(evidence.opticalARaw99, 0)
        XCTAssertEqual(evidence.psnrBRaw100, 128)
        XCTAssertEqual(evidence.psnrARaw101, 42)
        XCTAssertEqual(evidence.statusWordsRaw, [0, 1, 2])
        XCTAssertEqual(evidence.oxygenRaw74, 98)
        XCTAssertNil(snapshot.psnrB)
        XCTAssertTrue(evidence.opticalSummary.contains("0x80 (unavailable or lower rail)"))
        XCTAssertTrue(evidence.cardiacSummary.contains("byte 29: 65 (raw; model age unknown)"))
        XCTAssertEqual(snapshot.sampleObservedAt, measuredAt)
        XCTAssertTrue(snapshot.isContactFresh(at: now))
        XCTAssertFalse(snapshot.isSampleFresh(at: now))
        XCTAssertNil(snapshot.recentStepCadence(at: now, connected: true))
        XCTAssertEqual(try JSONDecoder().decode(NativeSensorSnapshot.self,
            from: JSONEncoder().encode(snapshot)), snapshot)
        var old = snapshot
        old.wireEvidence = nil
        XCTAssertNil(try JSONDecoder().decode(NativeSensorSnapshot.self,
            from: JSONEncoder().encode(old)).wireEvidence)
    }


    func testOpticalDiagnosticsUseDisjointPopulationsAndPreserveUnknownStatus() throws {
        let known: [UInt16] = [0x50, 0x51, 0x52]
        let noSatQualification: [UInt16] = [0x50, 0x0C01, 0x0C06]
        // Match Python actual-wire test vectors and the same pre-existing thresholds.
        let cases: [(name: String, quality: UInt8, psnr: Int, motion: Float, words: [UInt16],
                     hr: UInt8, expected: [Int])] = [
            ("old contradiction", 40, 3, 0.20, known, 120, [0, 60, 0, 60, 0, 0]),
            ("pSNR conflict", 200, 3, 0.20, noSatQualification, 120, [0, 60, 0, 0, 0, 60]),
            ("clean control", 255, 35, 0.01, known, 120, [60, 0, 0, 60, 0, 0]),
            ("saturated control", 255, 35, 0.20, [0x4050, 0x51, 0x52], 120, [0, 60, 0, 0, 60, 0]),
            ("quiet poor quality", 40, 3, 0.01, known, 120, [0, 0, 60, 60, 0, 0]),
            ("unknown saturation", 255, 35, 0.01, noSatQualification, 120, [0, 0, 60, 0, 0, 60]),
            ("ambiguous signed floor", 255, -128, 0.01, known, 120, [0, 0, 60, 60, 0, 0]),
            ("off wrist", 255, 35, 0.01, known, 0, [0, 0, 60, 60, 0, 0]),
            ("missing motion", 255, 35, .nan, known, 120, [0, 0, 60, 60, 0, 0])
        ]
        for c in cases {
            var rows: [V18Sample] = []
            for second in 0..<60 {
                var bytes = [UInt8](repeating: 0, count: 112)
                bytes[0] = 47; bytes[1] = 18; bytes[2] = 128
                put32(UInt32(second), at: 3, into: &bytes)
                put32(unix + UInt32(second), at: 7, into: &bytes)
                bytes[14] = c.hr; bytes[15] = 1
                put16(500, at: 16, into: &bytes)
                bytes[28] = 128; bytes[29] = 120; bytes[32] = c.quality
                put32(c.motion.bitPattern, at: 33, into: &bytes)
                put32(Float(-1).bitPattern, at: 41, into: &bytes)
                put16(3400, at: 65, into: &bytes)
                for (i, word) in c.words.enumerated() {
                    put16(word, at: 67 + 2*i, into: &bytes)
                }
                bytes[100] = UInt8(truncatingIfNeeded: c.psnr)
                bytes[101] = bytes[100]
                let row = try XCTUnwrap(V18Decoder.decode(bytes))
                XCTAssertEqual(row.heartRate, Int(c.hr), c.name)
                XCTAssertEqual(row.heartRateAlt, 120, c.name)
                if c.psnr == -128 { XCTAssertNil(row.availablePSNRA, c.name) }
                rows.append(row)
            }
            let report = DataQuality.opticalDiagnostics(rows)
            XCTAssertEqual(report.total, 60, c.name)
            XCTAssertEqual([report.qualified, report.contaminated, report.unqualified,
                            report.nonSaturated, report.saturated, report.saturationUnknown],
                           c.expected, c.name)
            XCTAssertEqual(report.qualified + report.contaminated + report.unqualified, report.total, c.name)
            XCTAssertEqual(report.nonSaturated + report.saturated + report.saturationUnknown, report.total, c.name)
        }
        XCTAssertEqual(DataQuality.opticalDiagnostics([]).total, 0)
        XCTAssertNil(DataQuality.opticalDiagnostics([]).signalQualityLogVarianceMedian)
    }

    func testSignalQualityLogVarianceDiagnosticsParity() throws {
        var rows: [V18Sample] = []
        for second in 0..<60 {
            var bytes = [UInt8](repeating: 0, count: 112)
            bytes[0] = 47; bytes[1] = 18; bytes[2] = 128
            put32(UInt32(second), at: 3, into: &bytes)
            put32(unix + UInt32(second), at: 7, into: &bytes)
            bytes[14] = 65; bytes[15] = 1
            put16(900, at: 16, into: &bytes)
            put32(Float(0.01).bitPattern, at: 33, into: &bytes)
            put32(Float(-1).bitPattern, at: 41, into: &bytes)
            put16(3400, at: 65, into: &bytes)
            let lv: Float = second < 36 ? -5.8 : (second == 36 ? -5.2 : -4.0)
            put32(lv.bitPattern, at: 105, into: &bytes)
            rows.append(try XCTUnwrap(V18Decoder.decode(bytes)))
        }
        // Append a row with missing (NaN) log-variance; must be ignored cleanly.
        var missingBytes = [UInt8](repeating: 0, count: 112)
        missingBytes[0] = 47; missingBytes[1] = 18; missingBytes[2] = 128
        put32(60, at: 3, into: &missingBytes)
        put32(unix + 60, at: 7, into: &missingBytes)
        missingBytes[14] = 65; missingBytes[15] = 1
        put16(900, at: 16, into: &missingBytes)
        put32(Float.nan.bitPattern, at: 105, into: &missingBytes)
        rows.append(try XCTUnwrap(V18Decoder.decode(missingBytes)))

        let report = DataQuality.opticalDiagnostics(rows)
        XCTAssertEqual(report.signalQualityLogVarianceAssessed, 60)
        XCTAssertEqual(report.signalQualityLogVarianceElevated, 24) // seconds 36..59 inclusive
        XCTAssertEqual(DataQuality.OpticalDiagnostics.signalQualityLogVarianceThreshold, -5.2)
        let median = try XCTUnwrap(report.signalQualityLogVarianceMedian)
        XCTAssertEqual(median, -5.8, accuracy: 0.001)
        let sigma = try XCTUnwrap(DataQuality.pdafHRSigmaBPM(-5.2))
        XCTAssertEqual(sigma, 4.456, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(DataQuality.pdafHRSigmaBPM(0.0)), 60.0, accuracy: 0.001)
        XCTAssertNil(DataQuality.pdafHRSigmaBPM(nil))
        XCTAssertNil(DataQuality.pdafHRSigmaBPM(.nan))
        XCTAssertNil(DataQuality.pdafHRSigmaBPM(25.0))
    }

    func testLegacyAndStatusOnlyEvidenceDoNotInventMissingWireFields() throws {
        let sample = V18Sample(header: BandRecordHeader(version: 18, flags: 0,
            recordIndex: 1, unix: unix, subsecQ15: 0), heartRate: 60, psnrB: -128)
        let legacy = try XCTUnwrap(NativeSensorSnapshot.build(latestSample: sample,
            statusPacket: nil, statusObservedAt: nil, fallbackWristState: .unknown))
        let evidence = try XCTUnwrap(legacy.wireEvidence)
        XCTAssertNil(evidence.auxiliary)
        XCTAssertNil(evidence.cardiacWordRaw)
        XCTAssertNil(evidence.signalByte97Raw)
        XCTAssertNil(evidence.opticalARaw99)
        XCTAssertNil(evidence.psnrARaw101)
        XCTAssertEqual(evidence.psnrBRaw100, 128)
        XCTAssertNil(evidence.hardwareStepCounterCandidate)
        XCTAssertTrue(evidence.opticalSummary.contains("missing"))
        let statusOnly = try XCTUnwrap(NativeSensorSnapshot.build(latestSample: nil,
            statusPacket: nil, statusObservedAt: nil, fallbackWristState: .onWrist,
            fallbackWristObservedAt: Date(timeIntervalSince1970: Double(unix))))
        XCTAssertNil(statusOnly.wireEvidence)
        XCTAssertNil(statusOnly.sampleObservedAt)
    }

    func testStrapFitStateAndState2CardiacFlagParity() throws {
        // 50.41.1.0: STRAP_FIT_DETECTOR (0..3) packs into inner[73] bits 2..3,
        // and state == 2 sets inner[25] bit 3 (0x08).
        for fit in 0...3 {
            var inner = [UInt8](repeating: 0, count: 112)
            inner[0] = 0x2F
            inner[1] = 18
            inner[2] = 0x80
            inner[7] = 0x00; inner[8] = 0x56; inner[9] = 0x53; inner[10] = 0x6B
            inner[14] = 80
            inner[25] = fit == 2 ? 0x08 : 0x00
            inner[73] = UInt8((fit << 2) & 0x0C)
            let sample = try XCTUnwrap(V18Decoder.decode(inner))
            XCTAssertEqual(sample.strapFitStateRaw, fit)
            XCTAssertEqual(sample.strapFitState2Flag, fit == 2)
        }
    }

    func testCardiacFlagDiagnosticBitsAndBurstStartParity() throws {
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F
        inner[1] = 18
        inner[2] = 0x80
        inner[7] = 0x00; inner[8] = 0x56; inner[9] = 0x53; inner[10] = 0x6B
        inner[14] = 74
        inner[25] = 0xD1 // bits 0, 4, 6, 7
        inner[27] = 0x80 // burst-start marker
        let sample = try XCTUnwrap(V18Decoder.decode(inner))
        XCTAssertEqual(sample.ppgGateBit0Flag, true)
        XCTAssertEqual(sample.strapFitState2Flag, false)
        XCTAssertEqual(sample.ch1SpectralRatioLowFlag, true)
        XCTAssertEqual(sample.ch2SpectralRatioLowFlag, false)
        XCTAssertEqual(sample.multimodalPeaksFlag, true)
        XCTAssertEqual(sample.fftHRDisagreementFlag, true)
        XCTAssertEqual(sample.spectralBurstStartFlag, true)
    }
}
