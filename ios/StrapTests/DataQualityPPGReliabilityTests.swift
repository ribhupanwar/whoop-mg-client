import XCTest
@testable import Strap

final class DataQualityPPGReliabilityTests: XCTestCase {
    private func sample(
        unix: UInt32,
        hr: Int = 60,
        sq: Double? = nil,
        cf: Int? = nil,
        byte24: UInt8? = nil,
        fitState: Int? = nil,
        skinTempC: Double? = nil
    ) -> V18Sample {
        var aux: V18AuxiliaryDiagnostics? = nil
        if let byte24 {
            var inner = Array(repeating: UInt8(0), count: 112)
            inner[0] = 0x2F
            inner[1] = 18
            inner[24] = byte24
            aux = V18AuxiliaryDiagnostics(inner: inner)
        }
        return V18Sample(
            header: BandRecordHeader(version: 1, flags: 0, recordIndex: unix, unix: unix, subsecQ15: 0),
            heartRate: hr,
            skinTempC: skinTempC,
            sleepStateByte: fitState.map { ($0 & 0x03) << 2 },
            cardiacFlags: cf,
            signalQualityLogVariance: sq,
            auxiliaryDiagnostics: aux
        )
    }

    func testTierClassificationAndExplanatorySeparation() {
        let rows = [
            // ultra_clean (sq <= -5.2 && !b5)
            sample(unix: 1, hr: 60, sq: -5.5, cf: 0x00),
            // clean_expanded (sq <= -5.2 && b5)
            sample(unix: 2, hr: 62, sq: -5.5, cf: 0x20),
            // clean_expanded (-5.2 < sq <= -3.5 && !b5), plus separate b0 + b24.b7 + fit==2
            sample(unix: 3, hr: 65, sq: -4.2, cf: 0x01, byte24: 0x80, fitState: 2),
            // degraded_b5 (-5.2 < sq <= -3.5 && b5), plus fitState==3 (proves fit!=0 differs from fit==2)
            sample(unix: 4, hr: 70, sq: -4.2, cf: 0x20, fitState: 3),
            // poor_sq + HR==0 + b5 + warmup b24.b2 + cold skin
            sample(unix: 5, hr: 0, sq: -2.0, cf: 0x20, byte24: 0x04, skinTempC: 25.0),
            // missing sq / cf (excluded from assessed denominator)
            sample(unix: 6, hr: 60, sq: nil, cf: nil),
        ]
        let s = DataQuality.ppgReliabilityDiagnostics(rows)
        XCTAssertEqual(s.assessed, 5)
        XCTAssertEqual(s.ultraClean, 1)
        XCTAssertEqual(s.cleanExpanded, 2)
        XCTAssertEqual(s.degradedB5, 1)
        XCTAssertEqual(s.poorSQ, 1)
        XCTAssertEqual(s.ibiIrregularBit0, 1)
        XCTAssertEqual(s.directIBIFallbackB24Bit7, 1)
        XCTAssertEqual(s.strapFitNonzero, 2)
        XCTAssertEqual(s.strapFitState2, 1)
        XCTAssertEqual(s.hrZeroTotal, 1)
        XCTAssertEqual(s.hrZeroPoorSQ, 1)
        XCTAssertEqual(s.hrZeroB5, 1)
        XCTAssertEqual(s.hasAux12HRZero, 1)
        XCTAssertEqual(s.hrZeroWarmupB24Bit2, 1)
        XCTAssertEqual(s.hrZeroColdSkin, 1)
    }
}
