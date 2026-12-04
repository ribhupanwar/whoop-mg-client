import XCTest
@testable import Strap

final class BandDevicePresentationTests: XCTestCase {
    func testConnectedTransportOnlyShowsObservedSetupPhase() {
        let cases: [(BandDeviceSetupPhase, BandConnectionPresentation)] = [
            (.discoveringServices, .discoveringServices),
            (.preparingNotifications, .preparingNotifications),
            (.authenticating, .authenticating),
            (.awaitingSystemPairing, .awaitingSystemPairing)
        ]
        for (setup, expected) in cases {
            let presentation = BandConnectionPresentation(
                status: .authenticating, bluetooth: .available, setup: setup,
                linkConnected: true, handshakeConfirmed: false, syncActive: false, hasSavedBand: true
            )
            XCTAssertEqual(presentation, expected)
            XCTAssertFalse(presentation.isReady)
        }
    }

    func testConfirmedLinkDistinguishesReadyFromSyncAndMissingTransport() {
        let ready = BandConnectionPresentation(
            status: .connected("Test band"), bluetooth: .available, setup: nil,
            linkConnected: true, handshakeConfirmed: true, syncActive: false, hasSavedBand: true
        )
        let syncing = BandConnectionPresentation(
            status: .draining, bluetooth: .available, setup: nil,
            linkConnected: true, handshakeConfirmed: true, syncActive: true, hasSavedBand: true
        )
        let lookingForSavedBand = BandConnectionPresentation(
            status: .reconnecting(attempt: 2), bluetooth: .available, setup: nil,
            linkConnected: false, handshakeConfirmed: false, syncActive: true, hasSavedBand: true
        )
        XCTAssertEqual(ready, .ready)
        XCTAssertEqual(syncing, .synchronizing)
        XCTAssertEqual(lookingForSavedBand, .reconnecting)
    }

    func testRadioAvailabilityTakesPrecedenceOverSavedLink() {
        let cases: [(BandBluetoothAvailability, BandConnectionPresentation)] = [
            (.poweredOff, .bluetoothOff),
            (.permissionDenied, .permissionDenied),
            (.unsupported, .unavailable),
            (.initializing, .bluetoothStarting)
        ]
        for (availability, expected) in cases {
            let presentation = BandConnectionPresentation(
                status: .ready, bluetooth: availability, setup: nil,
                linkConnected: true, handshakeConfirmed: true, syncActive: false, hasSavedBand: true
            )
            XCTAssertEqual(presentation, expected)
            XCTAssertFalse(presentation.isReady)
        }
    }

    func testConnectionFailurePreservesObservedDetail() {
        let presentation = BandConnectionPresentation(
            status: .failed("Service discovery failed"), bluetooth: .available, setup: .discoveringServices,
            linkConnected: true, handshakeConfirmed: false, syncActive: false, hasSavedBand: true
        )
        XCTAssertEqual(presentation, .failed("Service discovery failed"))
        XCTAssertEqual(presentation.detail, "Service discovery failed")
        XCTAssertFalse(presentation.isReady)
    }

    func testBatteryAgesWithoutChangingReportedLevel() {
        let observed = Date(timeIntervalSince1970: 2000)
        let fresh = BandBatteryPresentation(
            percent: 12, currentLinkObservedAt: observed, cachedObservedAt: nil, connected: true,
            now: observed.addingTimeInterval(60)
        )
        let stale = BandBatteryPresentation(
            percent: 12, currentLinkObservedAt: observed, cachedObservedAt: nil, connected: true,
            now: observed.addingTimeInterval(BandBatteryPresentation.currentInterval)
        )
        XCTAssertTrue(fresh.isCurrent)
        XCTAssertTrue(fresh.isLow)
        XCTAssertFalse(stale.isCurrent)
        XCTAssertFalse(stale.isLow)
        XCTAssertEqual(stale.observedAt, observed)
        XCTAssertEqual(stale.percent, fresh.percent)
    }

    func testCachedAndMissingBatteryRemainDistinct() {
        let observed = Date(timeIntervalSince1970: 2000)
        let cached = BandBatteryPresentation(
            percent: 0, currentLinkObservedAt: nil, cachedObservedAt: observed, connected: false, now: observed
        )
        let missing = BandBatteryPresentation(
            percent: nil, currentLinkObservedAt: nil, cachedObservedAt: observed, connected: false, now: observed
        )
        XCTAssertEqual(cached.compactText, "0% last")
        XCTAssertEqual(cached.observedAt, observed)
        XCTAssertFalse(cached.isCurrent)
        XCTAssertNil(missing.percent)
        XCTAssertNil(missing.observedAt)
        XCTAssertEqual(missing.accessibilityText, "Battery level unavailable")
    }
}
