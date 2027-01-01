import Foundation
import XCTest
@testable import Strap

final class FirmwareBLETransportTests: XCTestCase {
    func testNoUnapprovedDeviceOrImageCanClaimProductionTransport() {
        let device = FirmwarePackageDelivery.Device(model: "WHOOP MG", hardware: "test", firmware: "50.44.1.0")
        XCTAssertFalse(FirmwareBLEReleaseApproval.permits(device: device, targetVersion: "50.45.1.0",
            imageSHA256: String(repeating: "a", count: 64)))
    }

    func testReplyRequiresBothCallbacksAndCorrectRouteSequenceOpcode() {
        var exchange = FirmwareBLEReplyExchange(operation: .verify, sequence: 37)
        XCTAssertFalse(exchange.receive([0x24, 1, 0x53, 37, 1, 1], onCommandRoute: false))
        XCTAssertFalse(exchange.receive([0x24, 1, 0x53, 36, 1, 1], onCommandRoute: true))
        XCTAssertFalse(exchange.receive([0x24, 1, 0x90, 37, 1, 1], onCommandRoute: true))
        XCTAssertFalse(exchange.receive([0x24, 1, 0x53, 37, 2, 1], onCommandRoute: true))
        XCTAssertTrue(exchange.receive([0x24, 1, 0x53, 37, 1, 1], onCommandRoute: true))
        XCTAssertNil(exchange.completedReply)
        exchange.noteWrite()
        XCTAssertEqual(exchange.completedReply?.status, 1)
        XCTAssertEqual(exchange.completedReply?.body, Data([1]))
        XCTAssertFalse(exchange.receive([0x24, 2, 0x53, 37, 0, 1], onCommandRoute: true))
    }

    func testATTFirstDoesNotConfirmCommitWithoutFirmwareReply() {
        var exchange = FirmwareBLEReplyExchange(operation: .commit, sequence: 255)
        exchange.noteWrite()
        XCTAssertNil(exchange.completedReply)
        XCTAssertFalse(exchange.receive([0x26, 1, 0x90, 0, 1, 1, 1], onCommandRoute: true))
        XCTAssertTrue(exchange.receive([0x26, 1, 0x90, 255, 1, 1, 1], onCommandRoute: true))
        XCTAssertEqual(exchange.completedReply?.body, Data([1, 1]))
    }
}
