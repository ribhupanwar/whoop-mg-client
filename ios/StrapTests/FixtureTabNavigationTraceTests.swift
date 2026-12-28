#if DEBUG
import Foundation
import XCTest
@testable import Strap

final class FixtureTabNavigationTraceTests: XCTestCase {
    private let fixtureArgs = ["--visual-capture", "--design-preview"]
    private let root = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private func withDirectory(_ test: (URL) throws -> Void) rethrows {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("STRAP-TabTrace-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try test(directory)
    }

    private func snapshot(_ tab: FixtureTabNavigationTrace.TabName = .home,
                          requested: FixtureTabNavigationTrace.TabName? = nil,
                          previous: FixtureTabNavigationTrace.TabName? = nil,
                          homeDepth: Int = 0, homeTop: FixtureTabNavigationTrace.PathTop = .empty,
                          barTop: Double? = 815, viewport: Double? = 420) -> FixtureTabNavigationTrace.Snapshot {
        .init(rootID: root, tab: tab, requested: requested, previous: previous,
              homeDepth: homeDepth, homeTop: homeTop, healthDepth: 0, moreDepth: 0,
              barTop: barTop, viewportWidth: viewport)
    }

    private func records(_ trace: FixtureTabNavigationTrace) throws -> [FixtureTabNavigationTrace.Record] {
        try Data(contentsOf: trace.fileURL).split(separator: 10).map {
            try JSONDecoder().decode(FixtureTabNavigationTrace.Record.self, from: Data($0))
        }
    }

    func testTraceRequiresExplicitSyntheticFixtureAndOneKnownScenario() throws {
        let trace = FixtureTabNavigationTrace.self
        for scenario in trace.Scenario.allCases {
            XCTAssertEqual(trace.scenario(arguments: fixtureArgs + [scenario.argument]), scenario)
        }
        for arguments in [[], ["--visual-capture"], ["--design-preview", "--trace-tab-navigation-fresh"],
                          fixtureArgs, fixtureArgs + ["--trace-tab-navigation-other"],
                          fixtureArgs + ["--trace-tab-navigation-fresh", "--trace-tab-navigation-fresh"],
                          fixtureArgs + ["--trace-tab-navigation-fresh", "--trace-tab-navigation-pair-first"],
                          fixtureArgs + ["--trace-tab-navigation-fresh", "--no-design-preview"]] {
            XCTAssertNil(trace.scenario(arguments: arguments))
        }
        withDirectory { directory in
            XCTAssertNil(trace.init(arguments: fixtureArgs, directory: directory))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        }
    }

    func testActualTraceRecordsImmutableOrderedSnapshotsAndCoarseRoutes() throws {
        try withDirectory { directory in
            let trace = try XCTUnwrap(FixtureTabNavigationTrace(arguments: fixtureArgs + ["--trace-tab-navigation-pair-relaunch"],
                                                               directory: directory))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
            XCTAssertTrue(trace.fileURL.lastPathComponent.hasPrefix("tab-navigation-pair-relaunch-"))
            trace.record(.rootAppeared, snapshot: snapshot(barTop: .infinity, viewport: .nan))
            trace.record(.barGeometry, snapshot: snapshot())
            trace.record(.homePathChanged, snapshot: snapshot(homeDepth: 1, homeTop: .settings))
            trace.record(.actionEntry, snapshot: snapshot(requested: .more))
            trace.record(.feedbackReturned, snapshot: snapshot(requested: .more))
            trace.record(.actionAssigned, snapshot: snapshot(.more, requested: .more))
            trace.record(.tabChanged, snapshot: snapshot(.more, previous: .home))
            trace.drainForTesting()
            let rows = try records(trace)
            XCTAssertEqual(rows.map(\.ordinal), Array(0..<7))
            XCTAssertEqual(rows.map(\.event), [.rootAppeared, .barGeometry, .homePathChanged,
                                               .actionEntry, .feedbackReturned, .actionAssigned, .tabChanged])
            XCTAssertTrue(rows.allSatisfy { $0.snapshot.rootID == root && $0.uptime.isFinite })
            XCTAssertNil(rows[0].snapshot.barTop)
            XCTAssertNil(rows[0].snapshot.viewportWidth)
            XCTAssertEqual(rows[1].snapshot.barTop, 815)
            XCTAssertEqual(rows[2].snapshot.homeTop, .settings)
            XCTAssertEqual(rows[2].snapshot.homeDepth, 1)
            XCTAssertEqual(rows[3].snapshot.tab, .home)
            XCTAssertEqual(rows[3].snapshot.requested, .more)
            XCTAssertEqual(rows[5].snapshot.tab, .more)
            XCTAssertEqual(rows[6].snapshot.previous, .home)
            let raw = try String(contentsOf: trace.fileURL, encoding: .utf8)
            XCTAssertFalse(raw.contains("NaN") || raw.contains("infinity"))
        }
    }

    func testTraceAdmissionAndWrittenBytesRemainBoundedWithoutFurtherWrites() throws {
        try withDirectory { directory in
            let trace = try XCTUnwrap(FixtureTabNavigationTrace(arguments: fixtureArgs + ["--trace-tab-navigation-fresh"],
                                                               directory: directory))
            for _ in 0..<2_000 { trace.record(.barGeometry, snapshot: snapshot()) }
            trace.drainForTesting()
            let before = try Data(contentsOf: trace.fileURL)
            let rows = try records(trace)
            XCTAssertGreaterThan(rows.count, 0)
            XCTAssertLessThanOrEqual(rows.count, FixtureTabNavigationTrace.maximumEvents)
            XCTAssertLessThanOrEqual(before.count, FixtureTabNavigationTrace.maximumBytes)
            XCTAssertEqual(rows.map(\.ordinal), Array(0..<rows.count))
            for _ in 0..<200 { trace.record(.actionEntry, snapshot: snapshot(requested: .more)) }
            trace.drainForTesting()
            XCTAssertEqual(try Data(contentsOf: trace.fileURL), before)
        }
    }

    func testSeparateTraceInstancesAndWriteFailureDoNotReplacePriorEvidence() throws {
        try withDirectory { directory in
            let a = try XCTUnwrap(FixtureTabNavigationTrace(arguments: fixtureArgs + ["--trace-tab-navigation-pair-first"],
                                                           directory: directory))
            let b = try XCTUnwrap(FixtureTabNavigationTrace(arguments: fixtureArgs + ["--trace-tab-navigation-pair-relaunch"],
                                                           directory: directory))
            XCTAssertNotEqual(a.fileURL, b.fileURL)
            a.record(.rootConfigured, snapshot: snapshot())
            b.record(.actionEntry, snapshot: snapshot(requested: .more))
            a.drainForTesting()
            b.drainForTesting()
            XCTAssertEqual(try records(a).map(\.event), [.rootConfigured])
            XCTAssertEqual(try records(b).map(\.event), [.actionEntry])
            let obstruction = directory.appendingPathComponent("file")
            let data = Data([1, 2, 3])
            try data.write(to: obstruction)
            let failed = try XCTUnwrap(FixtureTabNavigationTrace(arguments: fixtureArgs + ["--trace-tab-navigation-fresh"],
                                                                directory: obstruction))
            failed.record(.rootAppeared, snapshot: snapshot())
            failed.record(.actionEntry, snapshot: snapshot(requested: .more))
            failed.drainForTesting()
            XCTAssertFalse(FileManager.default.fileExists(atPath: failed.fileURL.path))
            XCTAssertEqual(try Data(contentsOf: obstruction), data)
        }
    }
}
#endif
