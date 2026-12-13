import CoreBluetooth
import XCTest
@testable import Strap

final class NotificationAuthenticationRetryTests: XCTestCase {
    func testRetriesKeepRequiredRegistrationPendingAndBounded() {
        var planner = BandInitialNotificationRegistration()
        let available: Set<CBUUID> = [BandUUID.commandFrom, BandUUID.data]
        let start = Date(timeIntervalSince1970: 100)
        _ = planner.next(available: available, active: [], now: start)
        XCTAssertEqual(planner.next(available: available, active: [], now: start.addingTimeInterval(1)), .subscribe(BandUUID.commandFrom))
        XCTAssertNil(planner.retryAuthentication(BandUUID.data, transient: true))
        XCTAssertNil(planner.retryAuthentication(BandUUID.commandFrom, transient: false))
        XCTAssertEqual(planner.retryAuthentication(BandUUID.commandFrom, transient: true), 1.5)
        XCTAssertEqual(planner.next(available: available, active: [], now: start.addingTimeInterval(3)), .idle)
        XCTAssertEqual(planner.retryAuthentication(BandUUID.commandFrom, transient: true), 1.5)
        XCTAssertNil(planner.retryAuthentication(BandUUID.commandFrom, transient: true))
        XCTAssertTrue(planner.complete(BandUUID.commandFrom, notifying: true))
        XCTAssertEqual(planner.next(available: available, active: [BandUUID.commandFrom], now: start.addingTimeInterval(5)), .subscribe(BandUUID.data))
        XCTAssertEqual(planner.retryAuthentication(BandUUID.data, transient: true), 1.5)
    }

    func testOnlyTypedTransientATTFailuresQualify() {
        for code in [CBATTError.insufficientEncryption.rawValue, CBATTError.insufficientAuthentication.rawValue] {
            XCTAssertTrue(BandLink.isTransientRegistrationAuthentication(NSError(domain: CBATTErrorDomain, code: code)))
        }
        XCTAssertFalse(BandLink.isTransientRegistrationAuthentication(NSError(domain: CBATTErrorDomain, code: CBATTError.writeNotPermitted.rawValue)))
        XCTAssertFalse(BandLink.isTransientRegistrationAuthentication(NSError(domain: "Other", code: CBATTError.insufficientEncryption.rawValue)))
    }

    func testOptionalMemfaultNeverConsumesRetry() {
        var planner = BandInitialNotificationRegistration()
        let available: Set<CBUUID> = [BandUUID.commandFrom, BandUUID.memfault, BandUUID.data]
        let start = Date(timeIntervalSince1970: 100)
        _ = planner.next(available: available, active: [BandUUID.commandFrom], now: start)
        XCTAssertEqual(planner.next(available: available, active: [BandUUID.commandFrom], now: start.addingTimeInterval(1)), .subscribe(BandUUID.memfault))
        XCTAssertNil(planner.retryAuthentication(BandUUID.memfault, transient: true))
        XCTAssertTrue(planner.complete(BandUUID.memfault, notifying: false))
        XCTAssertTrue(planner.optionalMemfaultFailed)
    }
}
