import Foundation
import XCTest
@testable import Strap

final class V22LayoutEvidenceTests: XCTestCase {
    private let start = 1_769_800_000

    private func write16(_ value: UInt16, _ bytes: inout [UInt8], _ offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    private func write32(_ value: UInt32, _ bytes: inout [UInt8], _ offset: Int) {
        write16(UInt16(truncatingIfNeeded: value), &bytes, offset)
        write16(UInt16(truncatingIfNeeded: value >> 16), &bytes, offset + 2)
    }

    private func frame(tag: UInt8, index: UInt32, subsec: UInt16 = 0,
                       subversion: UInt8 = 0, unix: Int? = nil) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F
        bytes[1] = 22
        bytes[2] = 0x80
        write32(index, &bytes, 3)
        write32(UInt32(unix ?? start), &bytes, 7)
        write16(subsec, &bytes, 11)
        bytes[13] = tag
        bytes[14] = subversion
        return bytes
    }

    private func motion(index: UInt32, amplitude: Int16, subsec: UInt16 = 0) -> [UInt8] {
        var bytes = frame(tag: 6, index: index, subsec: subsec)
        for i in 0..<24 {
            write16(UInt16(bitPattern: i.isMultiple(of: 2) ? amplitude : -amplitude), &bytes, 18 + i * 2)
        }
        return bytes
    }

    private func build(_ frames: [[UInt8]]) -> PhysiologicalFeatureProvider.Snapshot {
        PhysiologicalFeatureProvider.build(deviceID: "BAND-V22", archiveRevision: 1,
            hydrationGeneration: 1, samples: [], deepFrames: frames,
            now: Date(timeIntervalSince1970: Double(start + 5)))
    }

    func testComplementaryLayoutsAndDistinctMotionBlocksSurviveReplayOrder() throws {
        let strong = motion(index: 1, amplitude: 2048)
        let weak = motion(index: 2, amplitude: 128, subsec: 8192)
        var pip = frame(tag: 5, index: 3, subsec: 16384)
        write32(UInt32(start - 10), &pip, 15)
        let opaque = frame(tag: 6, index: 4, subsec: 24576, subversion: 1)
        let frames = [strong, weak, pip, opaque, strong]
        let a = build(frames)
        let b = build(Array(frames.reversed()))
        XCTAssertEqual(a.v22LayoutEvidenceByUnix, b.v22LayoutEvidenceByUnix)
        XCTAssertEqual(a.v22ByUnix, b.v22ByUnix)
        let layouts = try XCTUnwrap(a.v22LayoutEvidenceByUnix[start])
        XCTAssertEqual(layouts.count, 3)
        let movement = try XCTUnwrap(layouts.values.first { $0.observedIdentities == 2 })
        XCTAssertEqual(movement.conflictingIdentities, 0)
        XCTAssertEqual(movement.latestUnconflicted?.recordIndex, 2)
        XCTAssertEqual(movement.strongestMotion?.recordIndex, 1)
        XCTAssertEqual(a.v22ByUnix[start]?.tag, 6)
        XCTAssertEqual(a.v22ByUnix[start]?.recordIndex, 1)
        XCTAssertEqual(try XCTUnwrap(a.v22ByUnix[start]?.accelCenteredRMSG), sqrt(0.24), accuracy: 1e-9)
        XCTAssertEqual(layouts.values.first { $0.latestUnconflicted?.tag == 5 }?.latestUnconflicted?.embeddedUnixRaw, UInt32(start - 10))
        let query = a.querySleepEpoch(expectedDeviceID: "BAND-V22",
            sleepSessionID: "night", epochStartUnix: start, epochEndUnixExclusive: start + 1)
        XCTAssertEqual(query.v22MovementG.coverageFraction, 1)
        XCTAssertEqual(try XCTUnwrap(query.v22MovementG.value), sqrt(0.24), accuracy: 1e-9)
        let activity = ActivitySession(startUnix: start, endUnix: start + 1, kind: "walk",
            steps: 0, meanHR: nil, walkTicks: 0, runTicks: 0)
        let activityQuery = a.queryActivity(expectedDeviceID: "BAND-V22", session: activity)
        XCTAssertEqual(try XCTUnwrap(activityQuery.v22MovementG.value), sqrt(0.24), accuracy: 1e-9)
    }

    func testExactIdentityConflictDoesNotPoisonDifferentLayoutOrInventMotion() throws {
        let a = motion(index: 1, amplitude: 2048)
        let b = motion(index: 1, amplitude: 128)
        let optical = frame(tag: 5, index: 2)
        let snapshot = build([a, b, optical])
        let layouts = try XCTUnwrap(snapshot.v22LayoutEvidenceByUnix[start])
        XCTAssertEqual(layouts.values.map(\.conflictingIdentities).sorted(), [0, 1])
        XCTAssertEqual(snapshot.v22ByUnix[start]?.tag, 5)
        XCTAssertNil(snapshot.v22ByUnix[start]?.accelCenteredRMSG)
        let query = snapshot.querySleepEpoch(expectedDeviceID: "BAND-V22",
            sleepSessionID: "conflict", epochStartUnix: start, epochEndUnixExclusive: start + 1)
        XCTAssertNil(query.v22MovementG.value)
        XCTAssertEqual(query.v22MovementG.coverageFraction, 0)
        let onlyConflict = build([a, b])
        XCTAssertEqual(onlyConflict.v22ByUnix[start]?.hasConflictingFrames, true)
        XCTAssertNil(onlyConflict.v22ByUnix[start]?.accelCenteredRMSG)
        let crossLayout = build([a, frame(tag: 5, index: 1)])
        XCTAssertEqual(crossLayout.v22LayoutEvidenceByUnix[start]?.values.map(\.conflictingIdentities).sorted(), [1, 1])
        XCTAssertNil(crossLayout.v22ByUnix[start]?.accelCenteredRMSG)
    }

    func testQueuedChannelsAndAmbiguousRailRemainSeparateRawEvidence() throws {
        var channel0 = frame(tag: 9, index: 1)
        channel0[133] = 0
        var channel2 = frame(tag: 9, index: 2)
        channel2[133] = 2
        write16(0x8000, &channel2, 27)
        let snapshot = build([channel0, channel2])
        let layouts = try XCTUnwrap(snapshot.v22LayoutEvidenceByUnix[start])
        XCTAssertEqual(layouts.count, 2)
        let retained = try XCTUnwrap(layouts.values.first { $0.latestUnconflicted?.queuedChannelRaw == 2 }?.latestUnconflicted)
        XCTAssertEqual(retained.queuedRetainedChannelRaw, true)
        XCTAssertEqual(retained.ambiguousOpticalWindows, 1)
        XCTAssertNil(retained.accelCenteredRMSG)
        let zero = try XCTUnwrap(layouts.values.first { $0.latestUnconflicted?.queuedChannelRaw == 0 }?.latestUnconflicted)
        XCTAssertEqual(zero.queuedRetainedChannelRaw, false)
        XCTAssertEqual(zero.ambiguousOpticalWindows, 0)
    }
}
