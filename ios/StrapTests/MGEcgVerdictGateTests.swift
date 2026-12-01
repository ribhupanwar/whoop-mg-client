import XCTest
@testable import Strap

/// Protects the distinction between progress completion and an actual
/// classifier result. Synthetic status frames; not hardware validation.
final class MGEcgVerdictGateTests: XCTestCase {
    private func status(progress: UInt8, classifierState: UInt8,
                        result: UInt8, unreadable: UInt8 = 0) -> NativeECGStatus {
        var inner = [UInt8](repeating: 0, count: 228)
        inner[0] = 43
        inner[1] = 17
        inner[15] = result
        inner[16] = classifierState
        inner[17] = progress
        inner[18] = unreadable
        return NativeECGStatus(inner: inner)
    }

    func testProgress100WithoutVerdictIsNotClassification() {
        let s = status(progress: 100, classifierState: 1, result: 0)
        XCTAssertTrue(s.hasCompletedProgress)
        XCTAssertTrue(s.isTerminal) // Legacy diagnostic semantics remain unchanged.
        XCTAssertFalse(s.hasCandidateRhythmVerdict)
    }

    func testTerminalClassifierWithResultIsCandidateOnly() {
        let s = status(progress: 100, classifierState: 2, result: 1)
        XCTAssertTrue(s.hasCandidateRhythmVerdict)
    }

    func testUnreadableAndInvalidPacketsNeverBecomeVerdicts() {
        XCTAssertFalse(status(progress: 100, classifierState: 2, result: 1,
                              unreadable: 0x02).hasCandidateRhythmVerdict)
        XCTAssertFalse(status(progress: 255, classifierState: 2, result: 1)
                       .hasCandidateRhythmVerdict)
        XCTAssertFalse(status(progress: 100, classifierState: 2, result: 0xFF)
                       .hasCandidateRhythmVerdict)
        XCTAssertFalse(status(progress: 100, classifierState: 2, result: 0)
                       .hasCandidateRhythmVerdict)
    }
}
