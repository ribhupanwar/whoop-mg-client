import Foundation
import XCTest
@testable import Strap

final class RegulatoryLabelsPresentationTests: XCTestCase {
    private let serial = "SYNTH00001"

    private func family(connected: Bool = true, authenticated: Bool = true,
                        current: String?, hello: Gen5HelloInfo? = nil,
                        serial: String? = "SYNTH00001", hardware: String? = nil,
                        model: String? = nil) -> DeviceBandAppearance {
        RegulatoryLabelsPresentation.family(isConnected: connected, authenticated: authenticated,
            currentModel: current, hello: hello, serial: serial, hardware: hardware, model: model)
    }

    private func syntheticHello(discriminator: UInt8) throws -> Gen5HelloInfo {
        // Same local synthetic decoder fixture contract as DeviceControlTests;
        // no BLE transmission, device identity, or production connection.
        var packet = [UInt8](repeating: 0, count: 109)
        packet[0] = 0x24; packet[2] = 0x91; packet[4] = 0x01; packet[5] = 1
        for (index, byte) in serial.utf8.enumerated() { packet[19 + index] = byte }
        packet[92] = discriminator
        return try XCTUnwrap(Gen5HelloInfo.decodeFromCommandResponse(packet))
    }

    func testExactCurrentMGAndFiveFamiliesAreDistinct() {
        XCTAssertEqual(family(current: "WHOOP MG", hardware: "WS50_R00", model: "MG"), .mg)
        XCTAssertEqual(family(current: "WHOOP 5.0", hardware: "WG50_R45", model: "5.0"), .five)
        XCTAssertEqual(RegulatoryLabelsPresentation.title(for: .mg), "MG REGULATORY LABELS")
        XCTAssertEqual(RegulatoryLabelsPresentation.title(for: .five), "5.0 REGULATORY LABELS")
        XCTAssertEqual(RegulatoryLabelsPresentation.familyText(for: .mg), "WHOOP MG")
        XCTAssertEqual(RegulatoryLabelsPresentation.familyText(for: .five), "WHOOP 5.0")
    }

    func testUnknownLegacyAndNumericSubstringNeverBecomeFiveOrFour() {
        for value in ["WS50", "WM50", "WG50", "WS40", "WHOOP 4.0", "garbage5", "goose-unverified", ""] {
            XCTAssertEqual(family(current: value, hardware: value, model: value), .unknown)
        }
        XCTAssertEqual(RegulatoryLabelsPresentation.title(for: .unknown), "REGULATORY LABELS")
        XCTAssertEqual(RegulatoryLabelsPresentation.familyText(for: .unknown), "Unavailable")
    }

    func testDisconnectedUnauthenticatedOrCachedOnlyEvidenceReturnsUnknown() throws {
        let mg = try syntheticHello(discriminator: 10)
        XCTAssertEqual(family(connected: false, current: "WHOOP MG", hello: mg,
                              hardware: "WS50_R00", model: "MG"), .unknown)
        XCTAssertEqual(family(authenticated: false, current: "WHOOP MG", hello: mg,
                              hardware: "WS50_R00", model: "MG"), .unknown)
        XCTAssertEqual(family(current: nil, hello: mg, hardware: "WS50_R00", model: "MG"), .unknown)
        XCTAssertEqual(family(current: "WHOOP MG", hello: mg, serial: nil), .unknown)
        XCTAssertEqual(family(current: "WHOOP MG", hello: mg, serial: ""), .unknown)
    }

    func testContradictoryCurrentDISOrSerialEvidenceReturnsUnknown() throws {
        let mg = try syntheticHello(discriminator: 10)
        let five = try syntheticHello(discriminator: 60)
        XCTAssertEqual(family(current: "WHOOP MG", hello: mg, hardware: "WG50_R45"), .unknown)
        XCTAssertEqual(family(current: "WHOOP MG", hello: mg, model: "WHOOP 5.0"), .unknown)
        XCTAssertEqual(family(current: "WHOOP 5.0", hello: mg), .unknown)
        XCTAssertEqual(family(current: "WHOOP MG", hello: five), .unknown)
        XCTAssertEqual(family(current: "WHOOP MG", hello: mg, serial: "DIFFERENT"), .unknown)
    }

    func testSerialMatchedHelloCanCorroborateCurrentFamily() throws {
        let mg = try syntheticHello(discriminator: 10)
        let five = try syntheticHello(discriminator: 60)
        XCTAssertEqual(family(current: "MG", hello: mg, hardware: "WS50_R00"), .mg)
        XCTAssertEqual(family(current: "5.0", hello: five, hardware: "WG50_R45"), .five)
        XCTAssertEqual(family(current: "WHOOP MG", hello: mg, hardware: "generic"), .mg)
    }

    func testNoFabricatedRegulatoryIdentifierAndManufacturerReference() throws {
        let reference = try XCTUnwrap(RegulatoryLabelsPresentation.manufacturerURL)
        XCTAssertEqual(reference.scheme, "https")
        XCTAssertEqual(reference.host, "www.whoop.com")
        // URL.path may strip a trailing slash; the absolute string preserves the exact reference.
        XCTAssertEqual(reference.absoluteString, "https://www.whoop.com/us/en/product-compliance/")
        let wording = RegulatoryLabelsPresentation.markingText
        XCTAssertTrue(wording.contains("not verified"))
        XCTAssertTrue(wording.contains("own charger"))
        for standaloneID in ["2ADXO-", "21107-", "TA-2021", "WS40", "WS50", "WG50", "WM50"] {
            XCTAssertFalse(wording.contains(standaloneID))
        }
    }
}
