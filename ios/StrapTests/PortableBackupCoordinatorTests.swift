import Foundation
import XCTest
@testable import Strap

@MainActor
final class PortableBackupCoordinatorTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "strap.coordinator.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testReconcileOnLaunchConvertsOrphanedInFlightStateToPaused() throws {
        let defaults = freshDefaults()
        let orphaned = PortableBackupCoordinator.PersistedState(
            jobID: UUID(),
            phase: .archiving,
            message: "Archiving…",
            bytesProcessed: 1_024,
            totalBytes: 4_096,
            updatedAt: Date()
        )
        defaults.set(try JSONEncoder().encode(orphaned), forKey: PortableBackupCoordinator.stateDefaultsKey)

        let coordinator = PortableBackupCoordinator(defaults: defaults)
        XCTAssertEqual(coordinator.state.phase, .paused)
        XCTAssertEqual(coordinator.state.jobID, orphaned.jobID)
        XCTAssertEqual(coordinator.state.bytesProcessed, 1_024)
        XCTAssertTrue(coordinator.state.message.contains("interrupted"))
    }

    func testSingleFlightPreventsDuplicateJobsAndRecordsCompletion() async throws {
        let defaults = freshDefaults()
        let coordinator = PortableBackupCoordinator(defaults: defaults)
        let started = coordinator.start(totalBytes: 100) { _, report in
            await report(.verifying, "Verifying…", 50)
            try await Task.sleep(nanoseconds: 30_000_000)
            return "Verified backup complete."
        }
        XCTAssertTrue(started)
        // Duplicate start while active must be rejected
        XCTAssertFalse(coordinator.start(totalBytes: 100) { _, _ in "dup" })

        for _ in 0..<40 where coordinator.isRunning {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(coordinator.state.phase, .completed)
        XCTAssertEqual(coordinator.state.message, "Verified backup complete.")
    }

    func testFailurePersistsActionableMessage() async throws {
        let defaults = freshDefaults()
        let coordinator = PortableBackupCoordinator(defaults: defaults)
        _ = coordinator.start { _, _ in
            throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Disk full"])
        }
        for _ in 0..<40 where coordinator.isRunning {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(coordinator.state.phase, .failed)
        XCTAssertTrue(coordinator.state.message.contains("Disk full"))
    }
}
