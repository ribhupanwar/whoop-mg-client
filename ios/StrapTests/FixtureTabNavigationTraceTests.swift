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

    func testSleepBackTraceRecordsRouteChangesWithoutInferringADismissal() throws {
        try withDirectory { directory in
            let trace = try XCTUnwrap(FixtureTabNavigationTrace(arguments: fixtureArgs + ["--trace-tab-navigation-sleep-back"],
                                                               directory: directory))
            XCTAssertTrue(trace.fileURL.lastPathComponent.hasPrefix("tab-navigation-sleep-back-"))
            trace.record(.rootConfigured, snapshot: snapshot())
            trace.record(.homePathChanged, snapshot: snapshot(homeDepth: 1, homeTop: .sleepAnalysis))
            trace.record(.barGeometry, snapshot: snapshot(homeDepth: 1, homeTop: .sleepAnalysis))
            trace.drainForTesting()
            let before = try records(trace)
            XCTAssertEqual(before.map(\.ordinal), Array(0..<3))
            XCTAssertEqual(before.map(\.snapshot.homeDepth), [0, 1, 1])
            XCTAssertEqual(before.map(\.snapshot.homeTop), [.empty, .sleepAnalysis, .sleepAnalysis])
            // A trace without an observed pop is still useful evidence.
            // The writer must not invent a route transition on its own.
            trace.record(.homePathChanged, snapshot: snapshot())
            trace.drainForTesting()
            let after = try records(trace)
            XCTAssertEqual(after.map(\.ordinal), Array(0..<4))
            XCTAssertEqual(after.map(\.snapshot.homeDepth), [0, 1, 1, 0])
            XCTAssertEqual(after.map(\.snapshot.homeTop), [.empty, .sleepAnalysis, .sleepAnalysis, .empty])
            XCTAssertTrue(after.allSatisfy { $0.snapshot.rootID == root && $0.snapshot.tab == .home })
            XCTAssertEqual(after.last?.event, .homePathChanged)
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

#if targetEnvironment(simulator)
final class FixtureActivitySheetTraceTests: XCTestCase {
    private let arguments = ["--visual-capture", "--design-preview", "--preview-activity",
                             "--trace-activity-sheet"]
    private let screen = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private func withDirectory(_ test: (URL) throws -> Void) rethrows {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("STRAP-ActivityTrace-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try test(directory)
    }

    private func snapshot(_ selection: FixtureActivitySheetTrace.Selection,
                          picker: Bool = false, active: Bool = true) -> FixtureActivitySheetTrace.Snapshot {
        .init(screenID: screen, selection: selection, pickerOpen: picker,
              sceneActive: active, showsPrestart: true)
    }

    func testActivityTraceRequiresExplicitIsolatedSimulatorHistoryFixture() throws {
        let trace = FixtureActivitySheetTrace.self
        XCTAssertEqual(trace.scenario(arguments: arguments), .prestart)
        XCTAssertEqual(trace.scenario(arguments: arguments + ["--activity-history-fixture"]), .populated)
        XCTAssertEqual(trace.scenario(arguments: arguments + ["--activity-live-fixture"]), .live)
        let noVisualCapture: [String] = arguments.filter { $0 != "--visual-capture" }
        let noDesignPreview: [String] = arguments.filter { $0 != "--design-preview" }
        let noPreviewActivity: [String] = arguments.filter { $0 != "--preview-activity" }
        let noTraceFlag: [String] = arguments.filter { $0 != "--trace-activity-sheet" }
        let duplicateTraceFlag: [String] = arguments + ["--trace-activity-sheet"]
        let conflictingPreview: [String] = arguments + ["--no-design-preview"]
        let liveWithoutTrace: [String] = noTraceFlag + ["--activity-live-fixture"]
        let liveWithoutCapture: [String] = noVisualCapture + ["--activity-live-fixture"]
        let liveWithoutPreview: [String] = noDesignPreview + ["--activity-live-fixture"]
        let liveWithoutActivity: [String] = noPreviewActivity + ["--activity-live-fixture"]
        let liveWithConflictingPreview: [String] = conflictingPreview + ["--activity-live-fixture"]
        let liveWithDuplicateTrace: [String] = duplicateTraceFlag + ["--activity-live-fixture"]
        let countdownFixture: [String] = arguments + ["--activity-countdown-fixture"]
        let duplicateLive: [String] = arguments + ["--activity-live-fixture", "--activity-live-fixture"]
        let conflictingLiveHistory: [String] = arguments + ["--activity-live-fixture", "--activity-history-fixture"]
        let conflictingLiveCountdown: [String] = arguments + ["--activity-live-fixture", "--activity-countdown-fixture"]
        let rejected: [[String]] = [
            noVisualCapture, noDesignPreview, noPreviewActivity, noTraceFlag,
            duplicateTraceFlag, conflictingPreview, liveWithoutTrace, countdownFixture,
            liveWithoutCapture, liveWithoutPreview, liveWithoutActivity,
            liveWithConflictingPreview, liveWithDuplicateTrace,
            duplicateLive, conflictingLiveHistory, conflictingLiveCountdown
        ]
        withDirectory { directory in
            for invalid in rejected {
                XCTAssertNil(trace.scenario(arguments: invalid))
                XCTAssertNil(trace.init(arguments: invalid, directory: directory))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        }
    }

    func testActualActivityTraceDistinguishesHandlerAssignmentAndPresentation() throws {
        try withDirectory { directory in
            let trace = try XCTUnwrap(FixtureActivitySheetTrace(arguments: arguments, directory: directory))
            XCTAssertTrue(trace.fileURL.lastPathComponent.hasPrefix("activity-sheet-prestart-"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: trace.fileURL.path))
            let events: [FixtureActivitySheetTrace.EventKind] = [
                .screenAppeared, .historyTapBefore, .historyTapAfter, .selectionChanged,
                .historyAppeared, .selectionChanged, .historyDisappeared, .screenDisappeared
            ]
            let snapshots = [snapshot(.none), snapshot(.none), snapshot(.history), snapshot(.history),
                             snapshot(.history), snapshot(.none), snapshot(.none), snapshot(.none, active: false)]
            for (event, state) in zip(events, snapshots) { trace.record(event, snapshot: state) }
            trace.drainForTesting()
            let data = try Data(contentsOf: trace.fileURL)
            let rows = try data.split(separator: 10).map {
                try JSONDecoder().decode(FixtureActivitySheetTrace.Record.self, from: Data($0))
            }
            XCTAssertEqual(rows.map(\.ordinal), Array(0..<events.count))
            XCTAssertEqual(rows.map(\.event), events)
            XCTAssertEqual(rows.map(\.snapshot), snapshots)
            XCTAssertTrue(rows.allSatisfy { $0.uptime.isFinite && $0.uptime >= 0 })
        }
    }

    func testLiveStrainTargetTraceDistinguishesDoneHandlerAssignmentAndPresentation() throws {
        try withDirectory { directory in
            let liveArguments: [String] = arguments + ["--activity-live-fixture"]
            let trace = try XCTUnwrap(FixtureActivitySheetTrace(arguments: liveArguments, directory: directory))
            XCTAssertTrue(trace.fileURL.lastPathComponent.hasPrefix("activity-sheet-live-"))
            let events: [FixtureActivitySheetTrace.EventKind] = [
                .screenAppeared, .selectionChanged, .strainTargetAppeared,
                .strainTargetDoneBefore, .strainTargetDoneAfter, .selectionChanged, .strainTargetDisappeared
            ]
            let initial: FixtureActivitySheetTrace.Snapshot = snapshot(.none)
            let presented: FixtureActivitySheetTrace.Snapshot = snapshot(.strainTarget)
            let snapshots: [FixtureActivitySheetTrace.Snapshot] = [
                initial, presented, presented, presented, initial, initial, initial
            ]
            for (event, state) in zip(events, snapshots) { trace.record(event, snapshot: state) }
            trace.drainForTesting()
            let data = try Data(contentsOf: trace.fileURL)
            let rows = try data.split(separator: 10).map {
                try JSONDecoder().decode(FixtureActivitySheetTrace.Record.self, from: Data($0))
            }
            XCTAssertEqual(rows.map(\.ordinal), Array(0..<events.count))
            XCTAssertEqual(rows.map(\.event), events)
            XCTAssertEqual(rows.map(\.snapshot), snapshots)
            XCTAssertTrue(rows.allSatisfy { $0.uptime.isFinite && $0.uptime >= 0 })
        }
    }

    func testActivityTraceUsesSeparateBoundedEvidenceWithoutReplacingTabTrace() throws {
        try withDirectory { directory in
            let tab = try XCTUnwrap(FixtureTabNavigationTrace(arguments: ["--visual-capture", "--design-preview",
                "--trace-tab-navigation-fresh"], directory: directory))
            tab.record(.rootAppeared, snapshot: .init(rootID: screen, tab: .home,
                homeDepth: 0, homeTop: .other, healthDepth: 0, moreDepth: 0, barTop: nil, viewportWidth: nil))
            tab.drainForTesting()
            let tabBytes = try Data(contentsOf: tab.fileURL)
            let activity = try XCTUnwrap(FixtureActivitySheetTrace(arguments: arguments + ["--activity-history-fixture"],
                                                                   directory: directory))
            XCTAssertTrue(activity.fileURL.lastPathComponent.hasPrefix("activity-sheet-populated-"))
            XCTAssertNotEqual(activity.fileURL, tab.fileURL)
            for _ in 0..<2_000 { activity.record(.selectionChanged, snapshot: snapshot(.history, picker: true)) }
            activity.drainForTesting()
            let before = try Data(contentsOf: activity.fileURL)
            let rows = try before.split(separator: 10).map {
                try JSONDecoder().decode(FixtureActivitySheetTrace.Record.self, from: Data($0))
            }
            XCTAssertGreaterThan(rows.count, 0)
            XCTAssertLessThanOrEqual(rows.count, FixtureActivitySheetTrace.maximumEvents)
            XCTAssertLessThanOrEqual(before.count, FixtureActivitySheetTrace.maximumBytes)
            XCTAssertEqual(rows.map(\.ordinal), Array(0..<rows.count))
            activity.record(.historyAppeared, snapshot: snapshot(.history))
            activity.drainForTesting()
            XCTAssertEqual(try Data(contentsOf: activity.fileURL), before)
            XCTAssertEqual(try Data(contentsOf: tab.fileURL), tabBytes)
        }
    }
}
#endif
#endif
