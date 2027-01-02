import XCTest
@testable import Strap

final class FirmwareProvenanceLedgerTests: XCTestCase {
    func testLateArrivalGapPreservesT300Observation() {
        var ledger = FirmwareProvenanceLedger()
        ledger.observe(deviceScope: "band_a", sessionID: "s1", observedUnix: 100.0, firmwareVersion: "50.43.1.0")
        ledger.observe(deviceScope: "band_a", sessionID: "s1", observedUnix: 300.0, firmwareVersion: "50.43.1.0")
        ledger.markUnknownGap(deviceScope: "band_a", sessionID: "s1", observedUnix: 200.0)

        XCTAssertNil(ledger.resolve(acquisitionUnix: 99.0, deviceScope: "band_a"))
        XCTAssertEqual(ledger.resolve(acquisitionUnix: 150.0, deviceScope: "band_a")?.firmwareVersion, "50.43.1.0")
        XCTAssertNil(ledger.resolve(acquisitionUnix: 250.0, deviceScope: "band_a"))
        XCTAssertEqual(ledger.resolve(acquisitionUnix: 300.0, deviceScope: "band_a")?.firmwareVersion, "50.43.1.0")
        XCTAssertEqual(ledger.entries.count, 3)
    }

    func testSameTimestampConflictAndDeviceIsolation() {
        var ledger = FirmwareProvenanceLedger()
        ledger.observe(deviceScope: "band_a", sessionID: "s1", observedUnix: 100.0, firmwareVersion: "50.43.1.0")
        ledger.observe(deviceScope: "band_a", sessionID: "s1", observedUnix: 100.0, firmwareVersion: "50.44.1.0")
        XCTAssertNil(ledger.resolve(acquisitionUnix: 100.0, deviceScope: "band_a"))

        ledger.observe(deviceScope: "band_b", sessionID: "s2", observedUnix: 150.0, firmwareVersion: "50.44.1.0")
        XCTAssertNil(ledger.resolve(acquisitionUnix: 120.0, deviceScope: "band_b"))
        XCTAssertEqual(ledger.resolve(acquisitionUnix: 200.0, deviceScope: "band_b")?.firmwareVersion, "50.44.1.0")
    }

    func testClockRollbackLateImportAndSessionExpiry() {
        var ledger = FirmwareProvenanceLedger()
        ledger.observe(
            deviceScope: "band_a", sessionID: "s1", observedUnix: 1000.0,
            firmwareVersion: "50.44.1.0", acquisitionUnix: 50.0, sessionExpiresUnix: 1500.0
        )
        XCTAssertNil(ledger.resolve(acquisitionUnix: 50.0, deviceScope: "band_a"))
        XCTAssertNil(ledger.resolve(acquisitionUnix: 900.0, deviceScope: "band_a"))
        XCTAssertEqual(ledger.resolve(acquisitionUnix: 1200.0, deviceScope: "band_a")?.firmwareVersion, "50.44.1.0")
        XCTAssertNil(ledger.resolve(acquisitionUnix: 1501.0, deviceScope: "band_a"))
    }

    func testCanonicalSnakeCaseGoldenSchemaRoundTrip() throws {
        let json = """
        {
          "schema": "firmware_provenance_ledger/v2",
          "retroactive_guessing": false,
          "entries": [
            {
              "acquisition_unix": null,
              "device_scope": "band_a",
              "firmware_version": "50.43.1.0",
              "observed_unix": 100.0,
              "session_expires_unix": 250.0,
              "session_id": "sess_1",
              "sigproc_version": "50.42.1.0",
              "source": "client_hello"
            },
            {
              "acquisition_unix": null,
              "device_scope": "band_a",
              "firmware_version": null,
              "observed_unix": 200.0,
              "session_expires_unix": null,
              "session_id": "sess_1",
              "sigproc_version": null,
              "source": "unknown_gap"
            },
            {
              "acquisition_unix": 295.0,
              "device_scope": "band_a",
              "firmware_version": "50.43.1.0",
              "observed_unix": 300.0,
              "session_expires_unix": null,
              "session_id": "sess_2",
              "sigproc_version": "50.42.1.0",
              "source": "client_hello"
            }
          ]
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(FirmwareProvenanceLedger.self, from: json)
        XCTAssertEqual(decoded.resolve(acquisitionUnix: 150.0, deviceScope: "band_a")?.firmwareVersion, "50.43.1.0")
        XCTAssertNil(decoded.resolve(acquisitionUnix: 250.0, deviceScope: "band_a"))
        XCTAssertEqual(decoded.resolve(acquisitionUnix: 300.0, deviceScope: "band_a")?.acquisitionUnix, 295.0)

        let reencoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(FirmwareProvenanceLedger.self, from: reencoded)
        XCTAssertEqual(roundTripped, decoded)

        let obj = try JSONSerialization.jsonObject(with: reencoded) as! [String: Any]
        XCTAssertNotNil(obj["retroactive_guessing"])
        XCTAssertNil(obj["retroactiveGuessing"])
    }

    func testDurableStoreSurvivesRelaunch() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fw-prov-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            let s1 = FirmwareProvenanceStore(fileURL: tmp)
            s1.observe(deviceScope: "band_a", sessionID: "s1", observedUnix: 100.0, firmwareVersion: "50.44.1.0")
            s1.markUnknownGap(deviceScope: "band_a", sessionID: "s1", observedUnix: 200.0)
        }
        let s2 = FirmwareProvenanceStore(fileURL: tmp)
        XCTAssertEqual(s2.ledger.entries.count, 2)
        XCTAssertEqual(s2.ledger.resolve(acquisitionUnix: 150.0, deviceScope: "band_a")?.firmwareVersion, "50.44.1.0")
        XCTAssertNil(s2.ledger.resolve(acquisitionUnix: 250.0, deviceScope: "band_a"))
    }
}
