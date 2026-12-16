import XCTest
@testable import Strap

final class FirmwareStepSelectorReferenceTests: XCTestCase {
    func testSelectorSmoothingAndHold() throws {
        XCTAssertEqual(FirmwareStepSelectorReference.modelShape, [51, 32, 32, 1])
        let first = try XCTUnwrap(FirmwareStepSelectorReference.select(
            previousCounter: 100, firstCount: 4, secondCount: 2,
            previousSmoothed: 0.5, rawScore: 0))
        XCTAssertEqual(first.smoothedScore, 0.35, accuracy: 0.00001)
        XCTAssertTrue(first.firstBranch)
        XCTAssertEqual(first.counter, 104)
        let held = try XCTUnwrap(FirmwareStepSelectorReference.select(
            previousCounter: 65535, firstCount: 4, secondCount: 2,
            previousSmoothed: 0.8, heldScore: 0.24))
        XCTAssertEqual(held.smoothedScore, 0.8)
        XCTAssertFalse(held.firstBranch)
        XCTAssertEqual(held.counter, 1)
        XCTAssertNil(FirmwareStepSelectorReference.select(
            previousCounter: 0, firstCount: 1, secondCount: 2, previousSmoothed: 0.5))
        XCTAssertNil(FirmwareStepSelectorReference.select(
            previousCounter: 0, firstCount: 1, secondCount: 2, previousSmoothed: 0.5,
            rawScore: .nan))
    }

    func testWireAndNativeSnapshotRetainSourceEvidence() throws {
        var b = [UInt8](repeating: 0, count: 112)
        b[0] = 47; b[1] = 18; b[14] = 70
        b[49] = 42; b[51] = 120; b[53] = 17; b[55] = 255; b[56] = 16
        let route = try XCTUnwrap(FirmwareStepWireReference.readVerifiedInner(b))
        XCTAssertEqual(route.modelCounter, 42)
        XCTAssertEqual(route.contextCounter, 17)
        XCTAssertEqual(route.layoutMatches, true)
        let sample = try XCTUnwrap(V18Decoder.decode(b))
        let snapshot = try XCTUnwrap(NativeSensorSnapshot.build(
            latestSample: sample, statusPacket: nil, statusObservedAt: nil,
            fallbackWristState: .unknown))
        XCTAssertEqual(snapshot.stepWireReference?.modelCounter, 42)
        XCTAssertEqual(snapshot.stepWireReference?.contextCounter, 17)
        XCTAssertNil(snapshot.stepWireReference?.cadenceWord)
        XCTAssertNil(snapshot.stepWireReference?.layoutMatches)
        b[56] = 0
        XCTAssertEqual(FirmwareStepWireReference.readVerifiedInner(b)?.layoutMatches, false)
        XCTAssertNil(FirmwareStepWireReference.readVerifiedInner(b)?.contextCounter)
        b[53] = 0; b[52] = 1
        XCTAssertEqual(FirmwareStepWireReference.readVerifiedInner(b)?.layoutMatches, false)
        XCTAssertNil(FirmwareStepWireReference.readVerifiedInner(Array(b.dropLast())))
    }
}
