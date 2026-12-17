import XCTest
import SwiftUI
@testable import Strap

final class PresentationGlyphGeometryTests: XCTestCase {
    func testReferenceNavigationHeightScalesAndClamps() {
        let height = StrapDesign.Navigation.referenceBarHeight
        XCTAssertEqual(height(440), 64, accuracy: 0.001)
        XCTAssertEqual(height(420), 64 * 420.0 / 440, accuracy: 0.001)
        XCTAssertEqual(height(402), 64 * 402.0 / 440, accuracy: 0.001)
        XCTAssertEqual(height(320), 58)
        XCTAssertEqual(height(600), 64)
        XCTAssertEqual(height(.nan), 58)
        XCTAssertEqual(height(0), 58)
    }

    func testCoachSignalStrokeFitsItsIndependentArtworkFrame() {
        let rect = CGRect(x: 0, y: 0, width: 18, height: 15)
        let path = StrapCoachSignal().path(in: rect).cgPath.copy(
            strokingWithWidth: 1.35, lineCap: .round, lineJoin: .round, miterLimit: 1
        ).boundingBoxOfPath
        XCTAssertTrue(rect.contains(path))
        XCTAssertGreaterThan(path.width, 12)
        XCTAssertGreaterThan(path.height, 8)
    }

    func testCompleteMonogramStrokeFitsItsFrameAtEveryDisplayScale() {
        // Includes translated/non-square frames: fixed-coordinate artwork can
        // otherwise look correct in one preview and clip in the live indicator.
        for scale in [CGFloat(1), 2, 3, 1.65] {
            let rect = CGRect(x: 7.25, y: 2.5,
                              width: HomeRefreshConstants.glyphSize * scale,
                              height: HomeRefreshConstants.glyphHeight * scale)
            let width = HomeRefreshConstants.glyphStrokeWidth * scale
            let path = HomeRefreshMonogram(strokeWidth: width).path(in: rect).cgPath
            let ink = path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round,
                                miterLimit: 1).boundingBoxOfPath
            XCTAssertTrue(rect.insetBy(dx: -0.001, dy: -0.001).contains(ink),
                          "Both W tips and both lower joins must remain inside the declared frame")
            XCTAssertGreaterThan(ink.width, rect.width * 0.9)
            XCTAssertGreaterThan(ink.height, rect.height * 0.9)
        }
    }

    func testMonogramHasThreeIntentionalSubpathsWithoutProgressClipping() {
        let rect = CGRect(x: 0, y: 0, width: HomeRefreshConstants.glyphSize,
                          height: HomeRefreshConstants.glyphHeight)
        let path = HomeRefreshMonogram().path(in: rect).cgPath
        var moves = 0
        path.applyWithBlock { element in
            if element.pointee.type == .moveToPoint { moves += 1 }
        }
        XCTAssertEqual(moves, 3, "The negative-space breaks are deliberate, not clipped strokes")
    }

    func testWholeMonogramPrecedesCircularReveal() {
        let letter = HomeRefreshReveal(active: false, pullProgress: 0.31)
        XCTAssertEqual(letter.glyphOpacity, 1)
        XCTAssertEqual(letter.arcFraction, 0)
        let circle = HomeRefreshReveal(active: false, pullProgress: 0.7)
        XCTAssertEqual(circle.glyphOpacity, 1)
        XCTAssertGreaterThan(circle.arcFraction, 0)
        XCTAssertLessThan(circle.arcFraction, Double(HomeRefreshConstants.arcTrimFraction))
    }

    func testRefreshAtRestIsEmptyAndActiveSyncDoesNotDependOnPullDistance() {
        for progress in [-1.0, 0, Double.nan, Double.infinity] {
            let resting = HomeRefreshReveal(active: false, pullProgress: progress)
            XCTAssertEqual(resting.glyphOpacity, 0)
            XCTAssertEqual(resting.arcFraction, 0)
            let active = HomeRefreshReveal(active: true, pullProgress: progress)
            XCTAssertEqual(active.glyphOpacity, 1)
            XCTAssertEqual(active.arcFraction, Double(HomeRefreshConstants.arcTrimFraction))
        }
    }

    func testBatteryFillUsesActualLevelInsteadOfQuarterBuckets() throws {
        let geometry = BandBatteryGlyphGeometry(size: CGSize(width: 21, height: 10.5))
        for percent in 0...100 {
            let fill = try XCTUnwrap(geometry.fill(for: percent))
            XCTAssertEqual(fill.width / geometry.interior.width, CGFloat(percent) / 100,
                           accuracy: 0.000001)
            XCTAssertGreaterThanOrEqual(fill.minX, geometry.interior.minX)
            XCTAssertLessThanOrEqual(fill.maxX, geometry.interior.maxX)
        }
    }

    func testMissingBatteryIsDistinctFromReportedZeroAndOverrangeDoesNotOverflow() throws {
        let geometry = BandBatteryGlyphGeometry(size: CGSize(width: 21, height: 10.5))
        XCTAssertNil(geometry.fill(for: nil))
        XCTAssertEqual(try XCTUnwrap(geometry.fill(for: 0)).width, 0)
        XCTAssertEqual(try XCTUnwrap(geometry.fill(for: -1)).width, 0)
        XCTAssertEqual(try XCTUnwrap(geometry.fill(for: 101)).width, geometry.interior.width)
    }

    func testBatteryBodyTerminalAndChargingBoltFitAtScaledSizes() {
        for size in [CGSize(width: 21, height: 10.5), CGSize(width: 42, height: 21),
                     CGSize(width: 63, height: 31.5), CGSize(width: 50, height: 30)] {
            let geometry = BandBatteryGlyphGeometry(size: size)
            let frame = CGRect(origin: .zero, size: size).insetBy(dx: -0.001, dy: -0.001)
            XCTAssertTrue(frame.contains(geometry.body))
            XCTAssertTrue(frame.contains(geometry.terminal))
            XCTAssertTrue(geometry.body.contains(geometry.interior))
            let bolt = geometry.chargingBolt.cgPath.copy(
                strokingWithWidth: 1.4 * geometry.scale,
                lineCap: .round, lineJoin: .round, miterLimit: 1
            ).boundingBoxOfPath
            XCTAssertTrue(geometry.body.contains(bolt),
                          "Charging artwork must not clip or cover the battery terminal")
        }
    }
}
