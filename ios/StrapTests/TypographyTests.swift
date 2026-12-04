import XCTest
@testable import Strap

final class TypographyTests: XCTestCase {
    func testEveryRequiredLicensedFontFaceIsRegisteredInTheApp() {
        XCTAssertTrue(StrapTypography.missingBundledFaces.isEmpty,
                      "Missing or unregistered licensed font faces: \(StrapTypography.missingBundledFaces)")
    }
}

extension TypographyTests {
    func testActualRenderedFacesAreTheBundledPurchasedFonts() {
        let expected = ["ProximaNova-Regular": "ProximaNova-Regular",
                        "ProximaNova-Bold": "ProximaNova-Bold",
                        "proxima-nova-medium": "ProximaNova-Medium",
                        "proxima-nova-semibold": "ProximaNova-Semibold",
                        "DINPro-Regular": "DINPro-Regular", "DINPro-Bold": "DINPro-Bold"]
        for (file, name) in expected {
            for size in [CGFloat(12), 17, 26, 64] {
                XCTAssertEqual(StrapTypography.resolvedPostScriptName(file, size: size), name)
            }
        }
    }
}

extension TypographyTests {
    func testSleepChartRejectsOutOfWindowAndNonFiniteSamplesAndSorts() {
        let points: [(unix: Int, bpm: Double)] = [
            (150, 63), (99, 60), (120, .nan), (110, 61),
            (205, 68), (170, .infinity), (150, 65), (180, 0)
        ]
        XCTAssertEqual(SleepHeartRateChart.sanitizedIndices(points, start: 100, end: 200),
                       [3, 0, 6])
        XCTAssertTrue(SleepHeartRateChart.sanitizedIndices(points, start: 200, end: 100).isEmpty)
    }
}

extension TypographyTests {
    func testPhase4ChartReductionPreservesPeaksFlatsAndGaps() {
        let points: [(unix: Int, bpm: Double)] = (0..<100).map { ($0, $0 == 42 ? 180.0 : 60.0) } + [(300, 70), (360, 70)]
        let indices = SleepHeartRateChart.sanitizedIndices(points, start: 0, end: 360)
        let segments = SleepHeartRateChart.plotSegments(points, indices: indices, maxPointsPerSegment: 12)
        XCTAssertEqual(segments.count, 2)
        XCTAssertLessThanOrEqual(segments[0].count, 12)
        XCTAssertTrue(segments[0].contains(42))
        XCTAssertEqual(segments[0].first, 0)
        XCTAssertEqual(segments[0].last, 99)
        XCTAssertEqual(segments[1], [100,101])
    }
}
