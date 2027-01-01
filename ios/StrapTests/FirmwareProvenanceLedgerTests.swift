import XCTest
@testable import Strap

final class FirmwareProvenanceLedgerTests: XCTestCase {
    func testNeverRetroactivelyAttributesEarlierTimestamps() {
        var ledger = FirmwareProvenanceLedger()
        XCTAssertNotNil(ledger.observe(observedUnix: 1000.0, firmwareVersion: "50.44.1.0", sigprocVersion: "50.42.1.0"))
        XCTAssertNil(ledger.resolve(unix: 999.9))
        let hit = ledger.resolve(unix: 1000.0)
        XCTAssertEqual(hit?.firmwareVersion, "50.44.1.0")
        XCTAssertEqual(hit?.sigprocVersion, "50.42.1.0")
    }

    func testUnknownGapBlocksCarryForwardAndCodableRoundTrip() throws {
        var ledger = FirmwareProvenanceLedger()
        ledger.observe(observedUnix: 100.0, firmwareVersion: "50.43.1.0", source: .clientHello)
        ledger.observe(observedUnix: 120.0, firmwareVersion: "50.43.1.0", source: .clientHello)
        XCTAssertEqual(ledger.entries.count, 1)
        ledger.markUnknownGap(observedUnix: 200.0)
        ledger.observe(observedUnix: 300.0, firmwareVersion: "50.44.1.0", source: .bootDeviceInfo)

        XCTAssertEqual(ledger.resolve(unix: 150.0)?.firmwareVersion, "50.43.1.0")
        XCTAssertNil(ledger.resolve(unix: 250.0))
        XCTAssertEqual(ledger.resolve(unix: 300.0)?.firmwareVersion, "50.44.1.0")

        let data = try JSONEncoder().encode(ledger)
        let decoded = try JSONDecoder().decode(FirmwareProvenanceLedger.self, from: data)
        XCTAssertFalse(decoded.retroactiveGuessing)
        XCTAssertEqual(decoded, ledger)
    }

    func testValidationRejectsEmptyOrNegativeInputs() {
        var ledger = FirmwareProvenanceLedger()
        XCTAssertNil(ledger.observe(observedUnix: -1.0, firmwareVersion: "50.44.1.0"))
        XCTAssertNil(ledger.observe(observedUnix: 10.0, firmwareVersion: "   "))
        XCTAssertNil(ledger.observe(observedUnix: 10.0, firmwareVersion: "50.44.1.0", source: .unknownGap))
        XCTAssertTrue(ledger.entries.isEmpty)
    }
}
