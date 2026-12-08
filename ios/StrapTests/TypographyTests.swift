import Foundation
import SwiftUI
import XCTest
@testable import Strap

final class TypographyTests: XCTestCase {
    func testPrivateFontSelectionUsesExactRoleAndClosestAvailableWeight() {
        XCTAssertEqual(StrapTypography.bodyCandidates(.regular), ["ProximaNova-Regular"])
        XCTAssertEqual(StrapTypography.bodyCandidates(.semibold), ["ProximaNova-Semibold", "ProximaNova-Bold"])
        XCTAssertEqual(StrapTypography.metricCandidates(.light), ["DINPro-Light", "DINPro-Regular"])
        XCTAssertEqual(StrapTypography.metricCandidates(.medium), ["DINPro-Medium", "DINPro-Regular"])
        XCTAssertEqual(StrapTypography.metricCandidates(.bold), ["DINPro-Bold", "DINPro-Medium"])
        XCTAssertTrue(PrivateTypography.supportedNames.contains("DINPro-Medium"))
        XCTAssertEqual(PrivateTypography.firstAvailable(StrapTypography.bodyCandidates(.semibold),
            available: ["ProximaNova-Bold"]), "ProximaNova-Bold")
        XCTAssertNil(PrivateTypography.firstAvailable(StrapTypography.metricCandidates(.bold),
            available: ["ProximaNova-Bold", "OTS-derived-font"]))
        XCTAssertNil(PrivateTypography.supportedPostScriptName(Data([0, 1, 2, 3])))
        XCTAssertFalse(PrivateTypography.supportedNames.contains("OTS-derived-font"))
        XCTAssertFalse(StrapBackup.allowedPath("PrivateTypography/DINPro-Bold.ttf"))
    }

    func testItalicUsesLicensedFaceForEachSupportedWeight() {
        XCTAssertEqual(StrapTypography.bodyCandidates(.light, italic: true).first, "ProximaNova-LightIt")
        XCTAssertEqual(StrapTypography.bodyCandidates(.regular, italic: true), ["ProximaNova-RegularIt"])
        XCTAssertEqual(StrapTypography.bodyCandidates(.bold, italic: true).first, "ProximaNova-BoldIt")
        XCTAssertFalse(PrivateTypography.resolvesInCoreTextAndUIKit("STRAP-UnavailableTestFace"))
    }

    func testPrivateBundleResolvesLicensedFacesOrDistributableBundleOmitsThem() {
        if Bundle.main.object(forInfoDictionaryKey: "StrapPrivateTypographyEnabled") as? Bool == true {
            XCTAssertNotNil(PrivateTypography.bundledDirectory)
            let required = PrivateTypography.supportedNames.subtracting(["DINPro-Medium"])
            XCTAssertTrue(required.isSubset(of: PrivateTypography.activeNames))
            XCTAssertTrue(PrivateTypography.activeNames.isSubset(of: PrivateTypography.supportedNames))
            for name in PrivateTypography.activeNames {
                XCTAssertTrue(PrivateTypography.resolvesInCoreTextAndUIKit(name), name)
            }
            return
        }
        XCTAssertNil(PrivateTypography.bundledDirectory)
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "UIAppFonts"))
        XCTAssertNil(Bundle.main.url(forResource: "ProximaNova-Regular", withExtension: "ttf"))
        XCTAssertNil(Bundle.main.url(forResource: "DINPro-Bold", withExtension: "ttf"))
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
