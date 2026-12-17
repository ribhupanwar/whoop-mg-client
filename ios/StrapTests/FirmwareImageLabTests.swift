import XCTest
@testable import Strap

final class FirmwareImageLabTests: XCTestCase {
    func testFingerprintAndBounds() throws {
        let image = try FirmwareImageInspection(name: "sample", data: Data("abc".utf8))
        XCTAssertEqual(image.sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(image.chunkCount, 1)
        XCTAssertThrowsError(try FirmwareImageInspection(name: "empty", data: Data()))
        XCTAssertThrowsError(try FirmwareImageInspection(name: "oversize",
            data: Data(count: FirmwareImageInspection.maximumBytes + 1)))
    }

    func testLocalFileInspection() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abc".utf8).write(to: url)
        XCTAssertEqual(try FirmwareImageInspection.inspect(url).byteCount, 3)
    }

    func testExpectedSHA256RequiresAnExactWellFormedDigest() throws {
        let image = try FirmwareImageInspection(name: "sample", data: Data("abc".utf8))
        XCTAssertEqual(image.compareSHA256("  " + image.sha256.uppercased() + "\n"), .matching)
        XCTAssertEqual(image.compareSHA256(String(repeating: "0", count: 64)), .different)
        XCTAssertEqual(image.compareSHA256(String(repeating: "g", count: 64)), .invalid)
        XCTAssertEqual(image.compareSHA256(String(image.sha256.dropLast())), .invalid)
        XCTAssertEqual(image.compareSHA256("SHA-256: " + image.sha256), .invalid)
    }

    func testKnownGen5ContainerRequiresBothCRCsAndExactLength() throws {
        func fixture(type: UInt8, headerCRC: [UInt8]) -> Data {
            var data = Data(count: 512)
            // CRC values were generated independently with Python zlib.
            data.replaceSubrange(0..<4, with: [0xC2, 0x41, 0x24, 0x35])
            data[4] = 3
            data[12] = type
            data.replaceSubrange(504..<508, with: headerCRC)
            data.append(contentsOf: "abc".utf8)
            return data
        }
        var raw = fixture(type: 1, headerCRC: [0xC6, 0x0C, 0x6E, 0xB5])
        let compressedEnvelope = fixture(type: 5, headerCRC: [0xF5, 0x7F, 0x67, 0xA2])
        XCTAssertEqual(try FirmwareImageInspection(name: "sample", data: raw).container, .checksumsMatch(imageType: 1))
        XCTAssertEqual(try FirmwareImageInspection(name: "sample", data: compressedEnvelope).container, .checksumsMatch(imageType: 5))
        XCTAssertEqual(try FirmwareImageInspection(name: "sample", data: raw.dropLast()).container, .unrecognized)
        raw[503] = 1
        XCTAssertEqual(try FirmwareImageInspection(name: "sample", data: raw).container, .checksumMismatch)
        raw[503] = 0
        raw[512] = 0
        XCTAssertEqual(try FirmwareImageInspection(name: "sample", data: raw).container, .checksumMismatch)
        raw[12] = 99
        XCTAssertEqual(try FirmwareImageInspection(name: "sample", data: raw).container, .unrecognized)
    }

    func testSyntheticTransferAndUnknownCommitCannotRetry() throws {
        let image = try FirmwareImageInspection(name: "dummy", data: Data(count: 129))
        var run = FirmwareDryRun(image: image)
        XCTAssertFalse(run.start(simulatedBattery: nil, simulatedReady: true))
        XCTAssertFalse(run.start(simulatedBattery: 49, simulatedReady: true))
        XCTAssertFalse(run.start(simulatedBattery: 100, simulatedReady: false))
        XCTAssertTrue(run.start(simulatedBattery: 50, simulatedReady: true))
        run.commit(confirmed: true, reply: .accepted)
        XCTAssertEqual(run.phase, .staging)
        XCTAssertTrue(run.acknowledgeChunk(offset: 0, count: 128, accepted: true))
        XCTAssertTrue(run.acknowledgeChunk(offset: 128, count: 1, accepted: true))
        XCTAssertEqual(run.phase, .awaitingVerification)
        run.verify(simulatedAcceptance: true)
        run.commit(confirmed: false, reply: .accepted)
        XCTAssertEqual(run.phase, .verified)
        run.commit(confirmed: true, reply: .unknown)
        run.commit(confirmed: true, reply: .accepted)
        XCTAssertEqual(run.phase, .commitUnknown)
        XCTAssertFalse(run.start(simulatedBattery: 100, simulatedReady: true))
    }

    func testOutOfOrderAndCancelledTransferAreTerminal() throws {
        let image = try FirmwareImageInspection(name: "dummy", data: Data(count: 129))
        var run = FirmwareDryRun(image: image)
        XCTAssertTrue(run.start(simulatedBattery: 80, simulatedReady: true))
        XCTAssertFalse(run.acknowledgeChunk(offset: 1, count: 128, accepted: true))
        XCTAssertEqual(run.phase, .failed)
        var cancelled = FirmwareDryRun(image: image)
        XCTAssertTrue(cancelled.start(simulatedBattery: 80, simulatedReady: true))
        cancelled.cancel()
        XCTAssertEqual(cancelled.phase, .failed)
        XCTAssertFalse(cancelled.acknowledgeChunk(offset: 0, count: 128, accepted: true))
    }

    func testPostUpdateSimulationRequiresMatchingVersionLinkAndNewDurableHistory() throws {
        let image = try FirmwareImageInspection(name: "dummy", data: Data(count: 1))
        var run = FirmwareDryRun(image: image)
        XCTAssertTrue(run.start(simulatedBattery: 80, simulatedReady: true))
        XCTAssertTrue(run.acknowledgeChunk(offset: 0, count: 1, accepted: true))
        run.verify(simulatedAcceptance: true)
        XCTAssertFalse(run.verifyAfterRestart(expectedFirmware: "50.1.2.3", observedFirmware: "50.1.2.3",
            sameBand: true, authenticatedLink: true, newDurableHistoryRecords: 1))
        run.commit(confirmed: true, reply: .unknown)
        XCTAssertFalse(run.verifyAfterRestart(expectedFirmware: "50.1.2.3", observedFirmware: "50.1.2.2",
            sameBand: true, authenticatedLink: true, newDurableHistoryRecords: 1))
        XCTAssertFalse(run.verifyAfterRestart(expectedFirmware: "50.1.2.3", observedFirmware: "50.1.2.3",
            sameBand: false, authenticatedLink: true, newDurableHistoryRecords: 1))
        XCTAssertFalse(run.verifyAfterRestart(expectedFirmware: "50.1.2.3", observedFirmware: "50.1.2.3",
            sameBand: true, authenticatedLink: false, newDurableHistoryRecords: 1))
        XCTAssertFalse(run.verifyAfterRestart(expectedFirmware: "50.1.2.3", observedFirmware: "50.1.2.3",
            sameBand: true, authenticatedLink: true, newDurableHistoryRecords: 0))
        XCTAssertEqual(run.phase, .commitUnknown)
        XCTAssertTrue(run.verifyAfterRestart(expectedFirmware: "50.1.2.3", observedFirmware: "50.1.2.3",
            sameBand: true, authenticatedLink: true, newDurableHistoryRecords: 1))
        XCTAssertEqual(run.phase, .postUpdateVerified)
    }
}
