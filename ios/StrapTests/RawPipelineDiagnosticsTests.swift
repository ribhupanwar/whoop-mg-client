import Foundation
import XCTest
@testable import Strap

final class RawPipelineDiagnosticsTests: XCTestCase {
    private func makeHistInner(version: UInt8, length: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        bytes[0] = BandPacket.historicalData
        bytes[1] = version
        bytes[2] = 0x80
        // recordIndex=1, unix=1795480000
        bytes[3] = 1
        let unix: UInt32 = 1_795_480_000
        bytes[7] = UInt8(truncatingIfNeeded: unix)
        bytes[8] = UInt8(truncatingIfNeeded: unix >> 8)
        bytes[9] = UInt8(truncatingIfNeeded: unix >> 16)
        bytes[10] = UInt8(truncatingIfNeeded: unix >> 24)
        return bytes
    }

    func testVerifiedWhoop5RawIMUCommandSequenceAndOpcodes() {
        XCTAssertEqual(BandCommand.startRawData.rawValue, 0x51)
        XCTAssertEqual(BandCommand.stopRawData.rawValue, 0x52)
        XCTAssertEqual(BandCommand.setIMUStream.rawValue, 0x6A)

        XCTAssertEqual(RawIMUCommandSequence.startIMU.map(\.opcode), [0x51, 0x6A])
        XCTAssertEqual(RawIMUCommandSequence.startIMU.map(\.body), [[0x01], [0x01, 0x01]])

        XCTAssertEqual(RawIMUCommandSequence.stopIMU.map(\.opcode), [0x52, 0x6A])
        XCTAssertEqual(RawIMUCommandSequence.stopIMU.map(\.body), [[0x01], [0x01, 0x00]])

        XCTAssertEqual(RawIMUCommandSequence.clampDuration(1), 15)
        XCTAssertEqual(RawIMUCommandSequence.clampDuration(9999), 300)
        XCTAssertEqual(RawIMUCommandSequence.clampDuration(.nan), 60)

        let r81 = BandCommandResult.decode([0x24, 1, 0x51, 2, 1])
        let r82 = BandCommandResult.decode([0x24, 2, 0x52, 3, 1])
        let r106 = BandCommandResult.decode([0x26, 3, 0x6A, 4, 1])
        XCTAssertEqual(r81?.commandName, "START_RAW_DATA")
        XCTAssertEqual(r82?.commandName, "STOP_RAW_DATA")
        XCTAssertEqual(r106?.commandName, "SET_IMU_STREAM")
    }

    func testRemainingNativeRoutesTracksType51Alongside43And52() {
        var routes = RemainingNativeRoutes()
        routes.recordDataType(0x2B)
        routes.recordDataType(0x33)
        routes.recordDataType(0x34)
        XCTAssertEqual(routes.type43Frames, 1)
        XCTAssertEqual(routes.type51Frames, 1)
        XCTAssertEqual(routes.type52Frames, 1)
    }

    func testPassivePipelineDiagnosticsCoversAllLayersAndMissingStages() {
        let dataUUID = BandUUID.data.uuidString.lowercased()

        // 1. ACKed but nothing arrived from band -> notTransmittedAfterAck
        var diag = RawPipelineDiagnostics(sessionTag: "s1", firmwareRevision: "50.40.1.0")
        diag.recordIMUStartRequested()
        diag.recordIMUCommandResult(success: true)
        XCTAssertEqual(diag.diagnoseRawIMUPipeline(), .notTransmittedAfterAck)

        // 2. Notification chunks with reassembler drops -> transportReassemblyOrCRCDrop
        var dropDiag = RawPipelineDiagnostics(sessionTag: "s2", firmwareRevision: "50.40.1.0")
        dropDiag.recordNotificationChunk(characteristicUUID: dataUUID, byteCount: 64, wroteJSONL: true)
        dropDiag.recordReassemblyResult(characteristicUUID: dataUUID, framesProduced: 0, droppedBytesDelta: 12, badFramesDelta: 1)
        XCTAssertEqual(dropDiag.diagnoseRawIMUPipeline(), .transportReassemblyOrCRCDrop)

        // 3. Parsed 0x33 with inactive JSONL writer -> rawJSONLInactiveOrWriteSkipped
        var skippedDiag = RawPipelineDiagnostics(sessionTag: "s3", firmwareRevision: "50.40.1.0")
        var inner51 = [UInt8](repeating: 0, count: 32)
        inner51[0] = 0x33; inner51[16] = 1; inner51[18] = 1
        skippedDiag.recordNotificationChunk(characteristicUUID: dataUUID, byteCount: 44, wroteJSONL: false)
        skippedDiag.recordParsedInner(characteristicUUID: dataUUID, inner: inner51, wroteJSONL: false)
        XCTAssertEqual(skippedDiag.diagnoseRawIMUPipeline(), .rawJSONLInactiveOrWriteSkipped)

        // 4. Parsed 0x2F v18/v20/v21/v22/v26 + 0x2B/0x33/0x34 counts grouped accurately
        var fullDiag = RawPipelineDiagnostics(sessionTag: "s4", firmwareRevision: "50.40.1.0")
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 18, length: 112), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 20, length: 2128), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 21, length: 1232), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 22, length: 176), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 26, length: 76), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: inner51, wroteJSONL: true)
        fullDiag.recordDecoded("type51_raw", rawIMUUnix: 1_795_480_000)

        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[18], 1)
        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[20], 1)
        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[21], 1)
        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[22], 1)
        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[26], 1)
        XCTAssertEqual(fullDiag.parsedPacketTypeCounts["0x33"], 1)
        XCTAssertEqual(fullDiag.diagnoseRawIMUPipeline(), .observed)
        XCTAssertEqual(RawPipelineDiagnostics.shortCharacteristicName("A1B2C3D4-0000-0000-0000-111122223333"), "a1b2c3d4")
    }

    func testProducerAttemptRequiresMatchingStartAndEnableResponses() {
        var diag = RawPipelineDiagnostics()
        XCTAssertEqual(diag.producerDiagnosis, "not_requested")
        diag.recordDecoded("v21_hist")
        diag.recordIMUStartRequested()
        diag.recordDataSubscription(true)
        diag.recordProducerSend(opcode: 0x51, sequence: 10)
        diag.recordProducerSend(opcode: 0x6a, sequence: 11)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x6a, 12, 1])!)
        XCTAssertFalse(diag.rawIMUStartAcknowledged)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x51, 10, 1])!)
        XCTAssertEqual(diag.producerDiagnosis, "awaiting_producer_responses")
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x6a, 11, 1])!)
        XCTAssertEqual(diag.producerDiagnosis, "both_commands_acked_no_live_imu")
        diag.recordDecoded("type43_imu")
        XCTAssertEqual(diag.producerDiagnosis, "live_imu_observed")
        diag.recordIMUStartRequested()
        diag.recordProducerSend(opcode: 0x51, sequence: 13)
        diag.recordProducerSend(opcode: 0x6a, sequence: 14)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x51, 13, 3])!)
        XCTAssertEqual(diag.producerDiagnosis, "producer_command_rejected")
        diag.recordDataSubscription(false)
        XCTAssertEqual(diag.producerDiagnosis, "data_not_subscribed")
    }

    func testHistoricalAndUnrelatedPacketsCannotConfirmLiveProducer() {
        let dataUUID = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        let commandUUID = "fd4b0003-cce1-4033-93ce-002d5875f58a"
        var diag = RawPipelineDiagnostics()
        diag.recordDataSubscription(true)
        diag.recordDecoded("type51_raw") // Before the new attempt.
        diag.recordIMUStartRequested()
        diag.recordProducerSend(opcode: 0x51, sequence: 20)
        diag.recordProducerSend(opcode: 0x6a, sequence: 21)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x51, 20, 1])!)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x6a, 21, 1])!)
        XCTAssertEqual(diag.producerDiagnosis, "both_commands_acked_no_live_imu")

        // A CRC-accepted historical route does not establish realtime production.
        var historical = [UInt8](repeating: 0, count: 32)
        historical[0] = 0x34
        diag.recordParsedInner(characteristicUUID: dataUUID, inner: historical, wroteJSONL: true)
        diag.recordDecoded("type52_raw")
        diag.recordDecoded("v21_hist")
        diag.recordRejected("type43_unrecognized")
        XCTAssertEqual(diag.producerDiagnosis, "both_commands_acked_no_live_imu")
        XCTAssertEqual(diag.diagnoseRawIMUPipeline(), .observed)

        // A type byte on another characteristic is not a live data route.
        var realtime = historical
        realtime[0] = 0x33
        diag.recordParsedInner(characteristicUUID: commandUUID, inner: realtime, wroteJSONL: true)
        XCTAssertEqual(diag.producerDiagnosis, "both_commands_acked_no_live_imu")

        // The dedicated data route has arrived, but decoding has not succeeded.
        diag.recordParsedInner(characteristicUUID: dataUUID, inner: realtime, wroteJSONL: true)
        XCTAssertEqual(diag.producerDiagnosis, "raw_route_received_check_layout")
        diag.recordDecoded("type51_raw")
        XCTAssertEqual(diag.producerDiagnosis, "live_imu_observed")
    }

    func testBoundedRawIMUCaptureIsOffByDefaultAndStopsCleanly() throws {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "strap.raw_imu.feature_enabled.v1")
        let link = BandLink(restoreIdentifier: nil)
        XCTAssertFalse(link.rawIMUCaptureFeatureEnabled)
        XCTAssertFalse(link.rawIMUCaptureActive)

        // Cannot start when feature flag is off or disconnected
        XCTAssertFalse(link.startBoundedRawIMUCapture(durationSeconds: 30, label: "rest"))
        link.setRawIMUCaptureFeatureEnabled(true)
        XCTAssertFalse(link.startBoundedRawIMUCapture(durationSeconds: 30, label: "rest"))
        link.setRawIMUCaptureFeatureEnabled(false)
        XCTAssertFalse(link.rawIMUCaptureFeatureEnabled)

        // Verify CaptureWriter marker + acceptsWrites boundary
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = try XCTUnwrap(CaptureWriter(directory: dir, prefix: "raw-imu"))
        XCTAssertTrue(writer.url.lastPathComponent.hasPrefix("raw-imu-"))
        XCTAssertTrue(writer.acceptsWrites)
        writer.marker("raw_imu_start", metadata: ["label": "walk"])
        writer.close()
        XCTAssertFalse(writer.acceptsWrites)
    }
}
