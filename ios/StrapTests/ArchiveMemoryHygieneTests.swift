import XCTest
@testable import Strap

final class ArchiveMemoryHygieneTests: XCTestCase {
    func testMilestonesAreSparseAndResetOnlyAfterDurableSettlement() {
        var monitor = ArchiveBacklogMilestone(minimum: 1024)
        XCTAssertFalse(monitor.note(1023))
        XCTAssertTrue(monitor.note(1024))
        XCTAssertFalse(monitor.note(1024))
        XCTAssertFalse(monitor.note(2047))
        XCTAssertTrue(monitor.note(2048))
        XCTAssertFalse(monitor.note(3000))
        XCTAssertTrue(monitor.note(4096))
        monitor.reset()
        XCTAssertTrue(monitor.note(1024))
    }

    func testDrainPrefixEvictionPreservesAbsoluteOffsetsAndAllUncommittedRows() {
        var buffer = HistoryDrainBuffer<Int>(capacity: 16)
        for value in 0..<16 { XCTAssertTrue(buffer.append(value)) }
        let held = buffer.suffix(from: 0)
        XCTAssertFalse(buffer.append(16))
        XCTAssertTrue(buffer.evictDurablePrefix(through: 8))
        XCTAssertEqual(buffer.base, 8)
        XCTAssertEqual(buffer.count, 16)
        XCTAssertEqual(buffer.suffix(from: 8), Array(8..<16))
        XCTAssertEqual(held, Array(0..<16))
        XCTAssertFalse(buffer.evictDurablePrefix(through: 17))
        for value in 16..<24 { XCTAssertTrue(buffer.append(value)) }
        XCTAssertTrue(buffer.evictDurablePrefix(through: 24))
        XCTAssertEqual(buffer.base, 24)
        XCTAssertEqual(buffer.retainedCount, 0)
        XCTAssertTrue(buffer.append(24))
        XCTAssertEqual(buffer.suffix(from: 24), [24])
    }
}


extension ArchiveMemoryHygieneTests {
    func testOptionalWorkYieldsToEveryRequiredLaneAndMemoryPressure() {
        func allowed(foreground: Bool = true, drain: Bool = false, pressure: Bool = false,
                     canonical: Bool = false, morning: Bool = false, recovery: Bool = false,
                     saving: Bool = false) -> Bool {
            HistoryResearchAdmission.allowsOptional(foregroundOrForegroundOnly: foreground,
                drainActive: drain, pressureActive: pressure, canonicalActive: canonical,
                morningActive: morning, recoveryActive: recovery, savingActive: saving)
        }
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(foreground: false))
        XCTAssertFalse(allowed(drain: true))
        XCTAssertFalse(allowed(pressure: true))
        XCTAssertFalse(allowed(canonical: true))
        XCTAssertFalse(allowed(morning: true))
        XCTAssertFalse(allowed(recovery: true))
        XCTAssertFalse(allowed(saving: true))
    }

    func testOptionalSnapshotAndReportLanesDoNotStartOverlappingWork() {
        for allowed in [false, true] {
            for hydration in [false, true] {
                for report in [false, true] {
                    for backfill in [false, true] {
                        XCTAssertEqual(HistoryResearchAdmission.mayStartOptionalLane(
                            allowed: allowed, hydrationRunning: hydration, reportRunning: report,
                            backfillRunning: backfill), allowed && !hydration && !report && !backfill)
                    }
                }
            }
        }
    }

    func testCanonicalPassYieldsToMorningAndPressureButResumesWhenClear() {
        XCTAssertTrue(HistoryResearchAdmission.deferCanonical(morningActive: true, pressureActive: false))
        XCTAssertTrue(HistoryResearchAdmission.deferCanonical(morningActive: false, pressureActive: true))
        XCTAssertTrue(HistoryResearchAdmission.deferCanonical(morningActive: true, pressureActive: true))
        XCTAssertFalse(HistoryResearchAdmission.deferCanonical(morningActive: false, pressureActive: false))
    }
}
