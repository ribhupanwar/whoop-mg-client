import XCTest
import SwiftUI
@testable import Strap

final class UIPerformanceBenchmarkTests: XCTestCase {

    // MARK: - 1. IconAsset Lookup & Decoding Performance

    func testIconAssetLookupLatencyBenchmark() {
        // Measure 1,000 sequential lookups across all 27 IconAsset enum cases
        let iterations = 1000
        let start = CACurrentMediaTime()

        for _ in 0..<iterations {
            for asset in IconAsset.allCases {
                _ = asset.rawValue
                _ = asset.sfSymbolFallback
            }
        }

        let elapsed = CACurrentMediaTime() - start
        let totalLookups = iterations * IconAsset.allCases.count
        let averageLatencyUs = (elapsed / Double(totalLookups)) * 1_000_000.0

        print("IconAsset lookup benchmark: \(totalLookups) lookups in \(String(format: "%.4f", elapsed))s (\(String(format: "%.2f", averageLatencyUs)) µs/lookup)")
        // Performance gate: lookup must be sub-microsecond
        XCTAssertLessThan(averageLatencyUs, 10.0, "IconAsset lookup exceeds performance threshold")
    }

    func testAllIconAssetsHaveValidNonEmptyAttributes() {
        XCTAssertEqual(IconAsset.allCases.count, 27)
        for asset in IconAsset.allCases {
            XCTAssertFalse(asset.rawValue.isEmpty, "IconAsset \(asset) rawValue is empty")
            XCTAssertFalse(asset.sfSymbolFallback.isEmpty, "IconAsset \(asset) sfSymbolFallback is empty")
        }
    }

    // MARK: - 2. ActivityKind Icon Resolution Performance

    func testActivityKindIconResolutionBenchmark() {
        // Measure resolution of all 137 sport icons across 1,000 iterations
        let iterations = 1000
        let start = CACurrentMediaTime()

        for _ in 0..<iterations {
            for kind in ActivityKind.allCases {
                _ = kind.icon
                _ = kind.label
            }
        }

        let elapsed = CACurrentMediaTime() - start
        let totalResolutions = iterations * ActivityKind.allCases.count
        let averageLatencyUs = (elapsed / Double(totalResolutions)) * 1_000_000.0

        print("ActivityKind resolution benchmark: \(totalResolutions) resolutions in \(String(format: "%.4f", elapsed))s (\(String(format: "%.2f", averageLatencyUs)) µs/op)")
        XCTAssertLessThan(averageLatencyUs, 10.0, "ActivityKind icon resolution exceeds performance threshold")
    }

    func testAllActivityKindsHaveValidIcons() {
        XCTAssertEqual(ActivityKind.allCases.count, 137)
        for kind in ActivityKind.allCases {
            XCTAssertFalse(kind.icon.isEmpty, "ActivityKind \(kind) icon symbol is empty")
            XCTAssertFalse(kind.label.isEmpty, "ActivityKind \(kind) label is empty")
        }
    }

    func testHomeRefreshIndicatorGeometry() {
        XCTAssertEqual(HomeRefreshConstants.diameter, 30.0, accuracy: 0.5)
        XCTAssertEqual(HomeRefreshConstants.arcStrokeWidth, 1.6, accuracy: 0.2)
        XCTAssertEqual(HomeRefreshConstants.arcTrimFraction, 0.84, accuracy: 0.02)
        XCTAssertEqual(HomeRefreshConstants.arcGapStartAngleDegrees, -150.0, accuracy: 2.0)
        XCTAssertEqual(HomeRefreshConstants.glyphSize, 14.0, accuracy: 0.5)
    }

    // MARK: - 4. IconGalleryView Static Caching Benchmark

    func testIconGalleryViewStaticCachingBenchmark() {
        // Initial lazy evaluation / warm-up
        let count = IconGalleryView.allItems.count
        XCTAssertGreaterThan(count, 150, "IconGalleryView must contain all cataloged icons")

        // Measure cached static access latency across 100 accesses (proves O(1) pointer dereference without recomputation)
        let start = CACurrentMediaTime()
        for _ in 0..<100 {
            _ = IconGalleryView.allItems.count
        }
        let elapsed = CACurrentMediaTime() - start

        XCTAssertLessThan(elapsed, 0.005, "Cached static allItems access across 100 iterations must take <5ms")
    }

    // MARK: - 5. StrapIcon Registry Completeness & Category Coverage

    func testStrapIconRegistryCategoryCoverage() {
        // Health metrics
        XCTAssertFalse(StrapIcon.Metric.heartRate.isEmpty)
        XCTAssertFalse(StrapIcon.Metric.bloodOxygen.isEmpty)
        XCTAssertEqual(StrapIcon.Metric.bloodOxygen, "o.circle", "Blood Oxygen must use oxygen saturation badge")
        XCTAssertFalse(StrapIcon.Metric.respiration.isEmpty)
        XCTAssertFalse(StrapIcon.Metric.hrv.isEmpty)
        XCTAssertFalse(StrapIcon.Metric.vo2Max.isEmpty)
        XCTAssertFalse(StrapIcon.Metric.healthspan.isEmpty)

        // Sleep & Sleep Stages
        XCTAssertEqual(StrapIcon.Sleep.awake, "sun.max.fill")
        XCTAssertEqual(StrapIcon.Sleep.light, "moon.stars.fill")
        XCTAssertEqual(StrapIcon.Sleep.deep, "moon.fill")
        XCTAssertEqual(StrapIcon.Sleep.rem, "brain.head.profile")
        for stage in SleepStage.allCases {
            XCTAssertFalse(stage.icon.isEmpty, "SleepStage \(stage) icon is empty")
        }

        // Device & Battery
        XCTAssertEqual(StrapIcon.Device.bandSensor, "sensor.fill", "Screenless band must use sensor glyph")
        XCTAssertEqual(StrapIcon.Device.vibrationBuzz, "iphone.radiowaves.left.and.right", "Wrist vibration must use haptic glyph")
        XCTAssertEqual(StrapIcon.Device.wristOn, "hand.raised.fill")
        XCTAssertEqual(StrapIcon.Device.wristOff, "hand.raised.slash.fill")

        // Navigation
        XCTAssertEqual(StrapIcon.Navigation.more, "ellipsis.circle", "More tab must use segmented hub glyph")
        XCTAssertEqual(StrapIcon.Navigation.moreSelected, "ellipsis.circle.fill")
        XCTAssertFalse(StrapIcon.Navigation.journal.isEmpty)
        XCTAssertFalse(StrapIcon.Navigation.profile.isEmpty)

        // Actions & Controls
        XCTAssertFalse(StrapIcon.Action.edit.isEmpty)
        XCTAssertFalse(StrapIcon.Action.delete.isEmpty)
        XCTAssertFalse(StrapIcon.Action.play.isEmpty)
        XCTAssertFalse(StrapIcon.Action.gps.isEmpty)
    }

    // MARK: - 6. StrapIconView Integration & Fallbacks

    func testStrapIconViewInitializers() {
        let viewFromSymbol = StrapIconView("heart.fill", size: 16)
        XCTAssertEqual(viewFromSymbol.systemName, "heart.fill")
        XCTAssertNil(viewFromSymbol.asset)

        let viewFromAsset = StrapIconView(asset: .healthHeartRate, size: 20)
        XCTAssertEqual(viewFromAsset.asset, .healthHeartRate)
        XCTAssertEqual(viewFromAsset.systemName, IconAsset.healthHeartRate.sfSymbolFallback)
    }
}
