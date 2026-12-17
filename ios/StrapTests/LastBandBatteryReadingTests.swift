import XCTest
@testable import Strap

final class LastBandBatteryReadingTests: XCTestCase {
    func testCachedReadingSurvivesCodingAndDoesNotBelongToAnotherBand() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let saved = LastBandBatteryReading(deviceID: "band-a", percent: 63,
            observedAt: now.addingTimeInterval(-60), source: .statusPacket)
        let restored = try JSONDecoder().decode(LastBandBatteryReading.self, from: JSONEncoder().encode(saved))
        XCTAssertTrue(restored.belongs(to: "band-a", at: now))
        XCTAssertFalse(restored.belongs(to: "band-b", at: now))
        XCTAssertFalse(restored.belongs(to: nil, at: now))
        XCTAssertFalse(restored.belongs(to: "band-a", at: now.addingTimeInterval(-61)))
        let presentation = BandBatteryPresentation(percent: restored.percent, currentLinkObservedAt: nil,
            cachedObservedAt: restored.observedAt, connected: false, now: now, source: restored.source)
        XCTAssertEqual(presentation.compactText, "63% last")
        XCTAssertEqual(presentation.sourceLabel, "Band status packet")
        XCTAssertFalse(presentation.isCurrent)
    }
}
