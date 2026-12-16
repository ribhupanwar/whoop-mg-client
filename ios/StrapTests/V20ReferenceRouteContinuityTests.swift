import Foundation
import XCTest
@testable import Strap

final class V20ReferenceRouteContinuityTests: XCTestCase {
    private func fixture(_ second: UInt32, flags: Int, blocks: Set<Int> = [0, 3],
                         fourthBlockFlags: UInt8 = 0, respiration: Bool = false) -> Gen5V20Record {
        let header = BandRecordHeader(version: 20, flags: flags, recordIndex: second,
            unix: 1_800_000_000 + second, subsecQ15: 0)
        let slots = (0..<5).map { index -> Gen5V20Record.Block in
            var samples: [Int32?] = []
            if blocks.contains(index) {
                for i in 0..<25 {
                    let value: Double
                    if respiration {
                        let envelope = sin(2 * Double.pi * Double(second) * 8 / 40)
                        let phase = 2 * Double.pi * Double(i) / 25
                        let baseline = 10_000 + 1_000 * envelope
                        let amplitude = 1_000 + 300 * envelope
                        value = baseline + amplitude * sin(phase)
                    } else {
                        let phase = Double(Int(second) * 25 + i) * 2 * Double.pi / 20
                        value = 1000 * sin(phase)
                    }
                    samples.append(Int32(value.rounded()))
                }
            }
            let detector = Gen5V20Record.Detector(selector: 1, range: 32, offset: 0, samples: samples)
            return Gen5V20Record.Block(sourceA: 1, driveA: 100, sourceB: 0, driveB: 0,
                detectorA: detector, detectorB: detector, flags: index == 3 ? fourthBlockFlags : 0)
        }
        return Gen5V20Record(header: header, rawBody: [], sampleRateHz: 25,
            blocks: slots, afePeripheral: 4, collectionConfiguration: 0, padding: 0)
    }

    func testReferenceRouteIsHeaderBitOnlyAndFourthBlockOnly() {
        for flags in 0...255 {
            let record = fixture(0, flags: flags, fourthBlockFlags: UInt8(1 - (flags & 1)))
            for index in -1...5 {
                XCTAssertEqual(record.referenceWriterFallbackRouteRaw(blockIndex: index),
                    index == 3 ? (flags & 1 != 0) : nil)
            }
        }
    }

    func testPulseRouteChangeDropsOnlyFourthBlockAndAllowsFreshWindow() throws {
        var two = V20MultiChannelPulseEvidence()
        var three = V20MultiChannelPulseEvidence()
        var unaffected = V20MultiChannelPulseEvidence()
        for i in UInt32(0)..<12 {
            let flags = i < 6 ? 0x80 : 0x81
            two.ingest(fixture(i, flags: flags))
            three.ingest(fixture(i, flags: flags, blocks: [0, 3, 4]))
            unaffected.ingest(fixture(i, flags: flags, blocks: [0, 4]))
        }
        XCTAssertEqual(two.attemptedWindows, 1)
        XCTAssertNil(two.lastAccepted)
        XCTAssertEqual(three.lastAccepted?.agreeingBlocks, 2)
        XCTAssertEqual(three.lastAccepted?.agreeingSlots, 4)
        XCTAssertEqual(three.lastAccepted, unaffected.lastAccepted)
        for i in UInt32(12)..<24 { two.ingest(fixture(i, flags: 0x81)) }
        XCTAssertEqual(two.lastAccepted?.agreeingBlocks, 2)
        XCTAssertEqual(two.lastAccepted?.endUnix, 1_800_000_023)
    }

    func testRespiratoryRouteChangeRetainsUnaffectedBlockEvidence() throws {
        var switched = V20OpticalRespiratoryEvidence()
        var stable = V20OpticalRespiratoryEvidence()
        var unaffected = V20OpticalRespiratoryEvidence()
        for i in UInt32(0)..<40 {
            switched.ingest(fixture(i, flags: i < 20 ? 0x80 : 0x81, respiration: true))
            stable.ingest(fixture(i, flags: i < 20 ? 0x81 : 0xC1, respiration: true))
            unaffected.ingest(fixture(i, flags: i < 20 ? 0x80 : 0x81,
                                       blocks: [0], respiration: true))
        }
        XCTAssertEqual(switched.attemptedWindows, 1)
        XCTAssertEqual(switched.resetCounters.channelOrConfigChangeResets, 1)
        XCTAssertEqual(switched.lastAccepted, unaffected.lastAccepted)
        let remaining = try XCTUnwrap(switched.lastAccepted)
        XCTAssertEqual(remaining.agreeingBlocks, 1)
        XCTAssertEqual(remaining.agreeingSlots, 2)
        XCTAssertEqual(remaining.breathsPerMinute, 12, accuracy: 0.001)
        XCTAssertEqual(stable.lastAccepted?.agreeingBlocks, 2)
        XCTAssertEqual(stable.resetCounters.channelOrConfigChangeResets, 0)
    }
}
