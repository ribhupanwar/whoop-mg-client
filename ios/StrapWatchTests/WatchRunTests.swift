import Foundation
import XCTest

final class WatchRunTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 100)

    private func fix(_ latitude: Double, at seconds: Double, accuracy: Double = 4) -> WatchFix {
        WatchFix(latitude: latitude, longitude: 0, date: start.addingTimeInterval(seconds), accuracy: accuracy)
    }

    func testGPSRejectsJitterBadAccuracyAndSpeedAndBreaksAcrossGap() {
        var run = WatchRun(at: start)
        for (point, accepted) in [(fix(0, at: 0), true), (fix(0.00001, at: 1), false),
                                  (fix(0.001, at: 2), false), (fix(0.0001, at: 4, accuracy: 30), false),
                                  (fix(0.0001, at: 4), true), (fix(0.0002, at: 9), true)] {
            XCTAssertEqual(run.accept(point, now: point.date), accepted)
        }
        XCTAssertEqual(run.distance, 22.24, accuracy: 0.1)
        XCTAssertEqual(run.currentPace ?? 0, 382.2, accuracy: 1)
        let gap = fix(0.003, at: 30)
        XCTAssertTrue(run.accept(gap, now: gap.date))
        XCTAssertNil(run.currentPace)
        XCTAssertEqual(run.segments.count, 2)
        XCTAssertEqual(run.distance, 22.24, accuracy: 0.1)
    }

    func testPauseRestoreResumeAndFinishPreserveIdentityAndMovingTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = WatchRunFiles(root: directory)
        var run = WatchRun(at: start)
        run.pause(at: start.addingTimeInterval(40))
        try files.write(run, to: files.checkpoint)
        var restored = try files.read(WatchRun.self, at: files.checkpoint)
        XCTAssertEqual(restored.id, run.id)
        XCTAssertEqual(restored.phase, .paused)
        restored.resume(at: start.addingTimeInterval(120))
        restored.finish(at: start.addingTimeInterval(140))
        restored.finish(at: start.addingTimeInterval(200))
        XCTAssertEqual(restored.accumulated, 60)
        XCTAssertEqual(restored.endedAt, start.addingTimeInterval(140))
        XCTAssertEqual(restored.segments.count, 2)
    }

    func testGPXSegmentsAndOffRouteHysteresis() throws {
        let gpx = """
        <gpx xmlns="http://www.topografix.com/GPX/1/1"><trk>
        <trkseg><trkpt lat="0" lon="0"/><trkpt lat="0.001" lon="0"/></trkseg>
        <trkseg><trkpt lat="0.006" lon="0"/><trkpt lat="0.007" lon="0"/></trkseg>
        </trk></gpx>
        """
        let route = try WatchRoute(gpx: Data(gpx.utf8))
        XCTAssertEqual(route.segments.count, 2)
        XCTAssertLessThan(route.distanceFromRoute(fix(0.0005, at: 0)) ?? 100, 1)
        XCTAssertGreaterThan(route.distanceFromRoute(fix(0.003, at: 0)) ?? 0, 200)
        var coach = WatchCoaching()
        XCTAssertFalse(coach.navigation(distance: 100, accuracy: 5))
        XCTAssertFalse(coach.navigation(distance: 100, accuracy: 5))
        XCTAssertTrue(coach.navigation(distance: 100, accuracy: 5))
        XCTAssertFalse(coach.navigation(distance: 100, accuracy: 5))
        XCTAssertFalse(coach.navigation(distance: 0, accuracy: 5))
        XCTAssertFalse(coach.offRoute)
    }

    func testExplicitTurnPromptFiresOnce() throws {
        let route = try WatchRoute(gpx: Data("""
        <gpx><rte><rtept lat="0" lon="0"/><rtept lat="0.001" lon="0">
        <name>Turn right</name></rtept></rte></gpx>
        """.utf8))
        var coach = WatchCoaching()
        XCTAssertNil(coach.turn(on: route, near: fix(0, at: 0)))
        XCTAssertEqual(coach.turn(on: route, near: fix(0.0009, at: 20)), .right)
        XCTAssertNil(coach.turn(on: route, near: fix(0.001, at: 25)))
    }

    func testPaceAndZoneAlertsHonorTargetsAndCooldown() {
        var coach = WatchCoaching()
        XCTAssertNil(coach.paceAlert(pace: 365, target: 360, at: start))
        XCTAssertEqual(coach.paceAlert(pace: 420, target: 360, at: start), 1)
        XCTAssertNil(coach.paceAlert(pace: 310, target: 360, at: start.addingTimeInterval(20)))
        XCTAssertEqual(coach.paceAlert(pace: 310, target: 360, at: start.addingTimeInterval(100)), -1)
        XCTAssertEqual(WatchCoaching.zone(bpm: 144, maximum: 180), 4)
        XCTAssertFalse(coach.zoneAlert(zone: 2, at: start))
        XCTAssertTrue(coach.zoneAlert(zone: 3, at: start.addingTimeInterval(20)))
        XCTAssertFalse(coach.zoneAlert(zone: 4, at: start.addingTimeInterval(25)))
    }

    func testTransferRemainsQueuedUntilDurableReceipt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = WatchRunFiles(root: directory)
        var run = WatchRun(at: start)
        run.finish(at: start.addingTimeInterval(10))
        let id = run.id.uuidString
        try files.write(run, to: files.outbox.appendingPathComponent(id + ".json"))
        XCTAssertEqual(files.pendingTransfers(excluding: []).map { $0.id }, [id])
        XCTAssertTrue(files.pendingTransfers(excluding: [id]).isEmpty)
        XCTAssertEqual(WatchRunFiles(root: directory).pendingTransfers(excluding: []).map { $0.id }, [id])
        files.acknowledge(id)
        files.acknowledge(id)
        XCTAssertTrue(files.pendingTransfers(excluding: []).isEmpty)
    }
}
