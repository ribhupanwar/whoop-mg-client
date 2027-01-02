import XCTest
@testable import Strap

final class PPGReliabilityDiagnosticsTests: XCTestCase {
    func testClassifyMatchesPythonParityVectors() {
        let ultra = PPGReliabilityDiagnostics.classify(signalQualityLogVariance: -5.2, cardiacFlags: 0x00)
        XCTAssertEqual(ultra.tier, .ultraClean)
        XCTAssertEqual(ultra.ch2SpectralRatioLow, false)
        XCTAssertEqual(ultra.multimodalGT5Peaks, false)
        XCTAssertEqual(ultra.ch1SpectralRatioLow, false)

        let calB5 = PPGReliabilityDiagnostics.classify(signalQualityLogVariance: -5.5, cardiacFlags: 0x20)
        XCTAssertEqual(calB5.tier, .cleanExpanded)
        XCTAssertEqual(calB5.ch2SpectralRatioLow, true)

        let recovered = PPGReliabilityDiagnostics.classify(signalQualityLogVariance: -4.1, cardiacFlags: 0x00)
        XCTAssertEqual(recovered.tier, .cleanExpanded)
        XCTAssertEqual(recovered.ch2SpectralRatioLow, false)

        let degraded = PPGReliabilityDiagnostics.classify(signalQualityLogVariance: -3.5, cardiacFlags: 0x70)
        XCTAssertEqual(degraded.tier, .degradedB5)
        XCTAssertEqual(degraded.ch1SpectralRatioLow, true)
        XCTAssertEqual(degraded.ch2SpectralRatioLow, true)
        XCTAssertEqual(degraded.multimodalGT5Peaks, true)

        let poor = PPGReliabilityDiagnostics.classify(signalQualityLogVariance: -3.49, cardiacFlags: 0x00)
        XCTAssertEqual(poor.tier, .poorSQ)

        let missingSQ = PPGReliabilityDiagnostics.classify(signalQualityLogVariance: nil, cardiacFlags: 0x20)
        XCTAssertEqual(missingSQ.tier, .unavailable)
        XCTAssertEqual(missingSQ.ch2SpectralRatioLow, true)

        let nanSQ = PPGReliabilityDiagnostics.classify(signalQualityLogVariance: .nan, cardiacFlags: 0x00)
        XCTAssertEqual(nanSQ.tier, .unavailable)

        let missingCF = PPGReliabilityDiagnostics.classify(signalQualityLogVariance: -5.5, cardiacFlags: nil)
        XCTAssertEqual(missingCF.tier, .unavailable)
        XCTAssertNil(missingCF.ch2SpectralRatioLow)
    }
}
