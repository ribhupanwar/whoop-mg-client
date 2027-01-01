import Foundation
import XCTest
@testable import Strap

final class QuickDiagnosticReportTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private let secret = "private-peer-token-not-for-diagnostics"

    private func snapshot(firmware: String? = "50.44.1.0",
                          rejection: String = "history_range_uncorrelated",
                          duplicateVitals: Bool = false) -> QuickDiagnosticReport.Snapshot {
        let sync = QuickDiagnosticReport.SyncEvidence(
            connection: .init(.failed(secret)), phase: .init(.awaitingSleepEvidence),
            handshakeConfirmed: false, canonicalMetricsPending: true, incompleteHistory: false,
            pendingReasons: [.recoveryPending, .canonicalSnapshot],
            reportedPagesBehind: nil, pendingArchiveWrites: 0, pendingHistoryFlushes: 0,
            secondsSinceLastDurableCompletion: 120, progress: nil,
            lastRetainedIncident: nil)
        let pipeline = QuickDiagnosticReport.PipelineEvidence(
            notificationChunks: 10, reassembledFrames: nil, droppedBytes: -1, badFrames: 0,
            imuStage: nil, rejectedByRoute: [rejection: 3, secret: 2],
            passiveWireRejectedChunks: nil, passiveWireFlushFailures: nil)
        let memory = QuickDiagnosticReport.MemoryEvidence(currentFootprintBytes: 0,
            availableAppMemoryBytes: 0, latestTransferPeakSampledFootprintBytes: nil)
        let band = QuickDiagnosticReport.BandEvidence(firmwareVersion: firmware, sync: sync, transfer: nil,
            pipeline: pipeline, stress: .init(storedGates: nil, rrStreamReason: .historyOwnership), memory: memory)
        let oxygen = HealthReading(vital: .oxygen, value: nil, status: .candidate, baselineDays: 3,
            reference: nil, nightlyOxygenCandidate: 96.54321, unavailableReason: secret)
        let respiration = HealthReading(vital: .respiration, value: 17.654321,
            status: .withinRange, baselineDays: 7, reference: 15...19, unavailableReason: secret)
        let contradictoryRHR = HealthReading(vital: .rhr, value: nil, status: .withinRange,
            baselineDays: 7, reference: 50...70)
        var readings = [oxygen, respiration, contradictoryRHR]
        if duplicateVitals { readings.append(respiration) }
        let metrics = QuickDiagnosticReport.MetricsEvidence(
            HealthMonitorSnapshot(readings: readings, freshness: .recalculating))
        return .init(sampledAt: date,
            build: .init(embeddedRevision: String(repeating: "ab", count: 20), appVersion: "0.1.0",
                appBuild: "1", algorithmVersion: 18),
            band: band, metrics: metrics)
    }

    func testExactBuildEvidenceRejectsUnverifiedOrIdentifyingStrings() {
        let full = String(repeating: "AB", count: 20)
        let exact = QuickDiagnosticReport.BuildEvidence(
            embeddedRevision: full, appVersion: "0.1.0", appBuild: "1", algorithmVersion: 18)
        XCTAssertEqual(exact.revisionState, .exactEmbedded)
        XCTAssertEqual(exact.exactEmbeddedRevision, full.lowercased())
        XCTAssertNil(exact.abbreviatedRevision)
        let short = QuickDiagnosticReport.BuildEvidence(
            embeddedRevision: "aabbccddee", appVersion: secret, appBuild: "-1", algorithmVersion: -1)
        XCTAssertEqual(short.revisionState, .abbreviatedEmbedded)
        XCTAssertNil(short.exactEmbeddedRevision)
        XCTAssertEqual(short.abbreviatedRevision, "aabbccd")
        XCTAssertNil(short.appVersion)
        XCTAssertNil(short.appBuild)
        XCTAssertNil(short.algorithmVersion)
        for invalid: String? in [nil, "local", secret, String(repeating: "f", count: 41),
                                String(repeating: "Ｆ", count: 40), String(repeating: "a", count: 65)] {
            let unavailable = QuickDiagnosticReport.BuildEvidence(
                embeddedRevision: invalid, appVersion: nil, appBuild: nil, algorithmVersion: nil)
            XCTAssertEqual(unavailable.revisionState, .unavailable)
            XCTAssertNil(unavailable.exactEmbeddedRevision)
            XCTAssertNil(unavailable.abbreviatedRevision)
        }
        XCTAssertEqual(QuickDiagnosticReport.firmwareVersion("50.44.1.0"), "50.44.1.0")
        XCTAssertNil(QuickDiagnosticReport.firmwareVersion(secret))
        XCTAssertNil(QuickDiagnosticReport.firmwareVersion("1234567890123456"))
        XCTAssertNil(QuickDiagnosticReport.firmwareVersion("999.44.1.0"))
        XCTAssertNil(QuickDiagnosticReport.firmwareVersion("50.44.1.4294967296"))
    }

    func testQuickReceiptIsSmallTypedLocalOnlyAndDoesNotReadPrivateFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let history = root.appendingPathComponent("strap-history-v18.sqlite")
        let wal = URL(fileURLWithPath: history.path + "-wal")
        let marker = HistoryCorruptionRecovery.markerURL(for: history)
        let bytes = Data(secret.utf8)
        try bytes.write(to: history)
        try bytes.write(to: wal)
        try bytes.write(to: marker)
        for filename in ["ble-diagnostics.log", "food-diary.json", "gps-runs-v2.json", "credentials.json"] {
            try bytes.write(to: root.appendingPathComponent(filename))
        }
        let before = try fm.contentsOfDirectory(atPath: root.path)
        let report = try QuickDiagnosticReport.write(snapshot: snapshot(firmware: secret),
            support: root, destinationDirectory: root)
        let data = try Data(contentsOf: report)
        XCTAssertLessThan(data.count, QuickDiagnosticReport.maximumBytes)
        let json = String(decoding: data, as: UTF8.self)
        for forbidden in [secret, "17.654321", "96.54321", "food-diary.json", "gps-runs-v2.json",
                          "ble-diagnostics.log", "strap-history-v18.sqlite"] {
            XCTAssertFalse(json.contains(forbidden), forbidden)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(QuickDiagnosticReport.Report.self, from: data)
        XCTAssertEqual(decoded.purpose, "strap-quick-diagnostics")
        XCTAssertEqual(decoded.snapshot.band.sync.connection, .failed)
        XCTAssertEqual(decoded.snapshot.band.sync.phase, .awaitingSleepEvidence)
        XCTAssertNil(decoded.snapshot.band.firmwareVersion)
        XCTAssertNil(decoded.snapshot.band.transfer)
        XCTAssertNil(decoded.snapshot.band.sync.reportedPagesBehind)
        XCTAssertEqual(decoded.snapshot.band.pipeline.knownRejections.map(\.reason), [.rangeUncorrelated])
        XCTAssertEqual(decoded.snapshot.band.pipeline.otherRejections, 2)
        XCTAssertNil(decoded.snapshot.band.pipeline.droppedBytes)
        XCTAssertNil(decoded.snapshot.band.pipeline.reassembledFrames)
        XCTAssertEqual(decoded.snapshot.band.pipeline.badFrames, 0)
        XCTAssertNil(decoded.snapshot.band.memory.currentFootprintBytes)
        XCTAssertEqual(decoded.snapshot.band.memory.availableAppMemoryBytes, 0)
        XCTAssertEqual(decoded.archive.historyDatabase.presence, .present)
        XCTAssertEqual(decoded.archive.historyDatabase.bytes, Int64(bytes.count))
        XCTAssertEqual(decoded.archive.historyWAL.presence, .present)
        XCTAssertEqual(decoded.archive.recoveryMarker.presence, .present)
        XCTAssertEqual(decoded.archive.integrityCheck, .notPerformed)
        let states = Dictionary(uniqueKeysWithValues: decoded.snapshot.metrics.readings.map { ($0.vital, $0.state) })
        XCTAssertEqual(states[.respiration], .withinPersonalRange)
        XCTAssertEqual(states[.oxygen], .candidate)
        XCTAssertEqual(states[.rhr], .notObserved)
        XCTAssertEqual(states[.hrv], .notObserved)
        XCTAssertEqual(states[.temperature], .notObserved)
        for filename in before { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(filename)), bytes) }
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: root.path)).subtracting(before), [report.lastPathComponent])
        // Existing ZIP preferences also remain an explicit allowlist, never a
        // broad nutrition/credential export.
        for key in ["strap.food.diary.v1", "strap.nutrition.diary.v1", "strap.strava.oauthToken"] {
            XCTAssertFalse(PersistenceDiagnostics.permittedKey(key))
        }
    }

    func testUnknownFileStatesAndPreCancelledReportNeverPublishes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let archive = QuickDiagnosticReport.observeArchive(support: root)
        XCTAssertEqual(archive.historyDatabase.presence, .missing)
        XCTAssertNil(archive.historyDatabase.bytes)
        XCTAssertEqual(archive.historyWAL.presence, .missing)
        XCTAssertEqual(archive.integrityCheck, .notPerformed)
        let history = root.appendingPathComponent("strap-history-v18.sqlite")
        try fm.createDirectory(at: history, withIntermediateDirectories: false)
        XCTAssertEqual(QuickDiagnosticReport.observeArchive(support: root).historyDatabase.presence, .unavailable)
        let progress = Progress(totalUnitCount: 0)
        progress.cancel()
        let before = Set(try fm.contentsOfDirectory(atPath: root.path))
        XCTAssertThrowsError(try QuickDiagnosticReport.write(snapshot: snapshot(), support: root,
            cancellation: progress, destinationDirectory: root)) {
                XCTAssertTrue($0 is CancellationError)
            }
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: root.path)), before)
    }

    func testReasonDictionaryIsBoundedAndInvalidObservationRemainsUnknown() {
        var unknown: [String: Int] = [secret: Int.max, "another-private-name": Int.max]
        for i in 0..<2000 { unknown["private-route-\(i)"] = 1 }
        unknown["history_range_uncorrelated"] = 7
        let p = QuickDiagnosticReport.PipelineEvidence(notificationChunks: -1, reassembledFrames: 0,
            droppedBytes: nil, badFrames: nil, imuStage: nil, rejectedByRoute: unknown,
            passiveWireRejectedChunks: nil, passiveWireFlushFailures: nil)
        XCTAssertNil(p.notificationChunks)
        XCTAssertEqual(p.reassembledFrames, 0)
        XCTAssertEqual(p.otherRejections, Int.max)
        XCTAssertEqual(p.knownRejections.count, 1)
        XCTAssertEqual(p.knownRejections.first?.count, 7)
        let duplicate = snapshot(duplicateVitals: true)
        XCTAssertEqual(duplicate.metrics.readings.first { $0.vital == .respiration }?.state, .notObserved)
        XCTAssertNil(QuickDiagnosticReport.ageSeconds(since: date.addingTimeInterval(1), now: date))
        XCTAssertNil(QuickDiagnosticReport.ageSeconds(since: Date(timeIntervalSince1970: .infinity), now: date))
        XCTAssertEqual(QuickDiagnosticReport.ageSeconds(since: date.addingTimeInterval(-3.9), now: date), 3)
    }

    func testProgressCodesAndUnknownTotalsDoNotInventPercent() {
        let p = HistoryProgress(stage: .preparing, completed: 0, total: 0, reused: 0,
            startedAt: date, lastStepAt: date.addingTimeInterval(1), preparation: .restingHRV)
        let observed = QuickDiagnosticReport.ProgressObservation(p, now: date)
        XCTAssertEqual(observed.stage, .preparing)
        XCTAssertEqual(observed.preparation, .restingHRV)
        XCTAssertNil(observed.total)
        XCTAssertNil(observed.secondsSinceLastProgress)
    }

    func testDiagnosticMetricCategoriesFollowExistingPresentationEvidence() {
        func observations(_ readings: [HealthReading]) -> [QuickDiagnosticReport.Vital: QuickDiagnosticReport.VitalObservation] {
            Dictionary(uniqueKeysWithValues: QuickDiagnosticReport.MetricsEvidence(
                HealthMonitorSnapshot(readings: readings)).readings.map { ($0.vital, $0) })
        }
        let malformed = observations([
            .init(vital: .hrv, value: 45, status: .withinRange, baselineDays: 1, reference: 30...60),
            .init(vital: .oxygen, value: 98, status: .withinRange, baselineDays: 7, reference: 90...100),
            .init(vital: .temperature, value: 36, status: .withinRange, baselineDays: 7, reference: 35...37),
            .init(vital: .rhr, value: 75, status: .outsideRange, baselineDays: 7, reference: 60...70),
            .init(vital: .respiration, value: nil, status: .calibrating, baselineDays: 1, reference: nil)
        ])
        for vital: QuickDiagnosticReport.Vital in [.hrv, .oxygen, .temperature, .respiration] {
            XCTAssertEqual(malformed[vital]?.state, .notObserved)
        }
        XCTAssertNil(malformed[.oxygen]?.baselineDays)
        XCTAssertEqual(malformed[.rhr]?.state, .outsidePersonalRange)
        let qualified = observations([
            .init(vital: .hrv, value: 75, status: .outsideRange, baselineDays: 7, reference: 30...60),
            .init(vital: .oxygen, value: nil, status: .candidate, baselineDays: 8, reference: nil, nightlyOxygenCandidate: 97.1),
            .init(vital: .temperature, value: 0.2, status: .candidate, baselineDays: 7, reference: -0.4...0.4, nightlyTemperatureCandidate: 35),
            .init(vital: .rhr, value: 62, status: .withinRange, baselineDays: 7, reference: 60...70),
            .init(vital: .respiration, value: 18, status: .calibrating, baselineDays: 1, reference: nil)
        ])
        XCTAssertEqual(qualified[.hrv]?.state, .outsidePersonalRange)
        XCTAssertEqual(qualified[.oxygen]?.state, .candidate)
        XCTAssertNil(qualified[.oxygen]?.baselineDays)
        XCTAssertEqual(qualified[.temperature]?.state, .candidate)
        XCTAssertEqual(qualified[.temperature]?.baselineDays, 7)
        XCTAssertEqual(qualified[.rhr]?.state, .withinPersonalRange)
        XCTAssertEqual(qualified[.respiration]?.state, .calibrating)
        let unavailable = observations([
            .init(vital: .temperature, value: nil, status: .calibrating, baselineDays: 1, reference: nil, nightlyTemperatureCandidate: 35),
            .init(vital: .oxygen, value: nil, status: .candidate, baselineDays: 1, reference: nil, nightlyOxygenCandidate: 10),
            .init(vital: .hrv, value: nil, status: .unavailable, baselineDays: 8, reference: 30...60),
            .init(vital: .respiration, value: .infinity, status: .calibrating, baselineDays: 2, reference: nil)
        ])
        XCTAssertEqual(unavailable[.temperature]?.state, .candidate)
        XCTAssertEqual(unavailable[.oxygen]?.state, .notObserved)
        XCTAssertEqual(unavailable[.hrv]?.state, .unavailable)
        XCTAssertEqual(unavailable[.respiration]?.state, .notObserved)
    }

    func testDecodedInternalSnapshotCannotBypassTechnicalMetadataOrCategoryChecks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let original = try JSONEncoder().encode(snapshot())
        let valid = try JSONDecoder().decode(QuickDiagnosticReport.Snapshot.self, from: original)
        let validURL = try QuickDiagnosticReport.write(snapshot: valid, support: root, destinationDirectory: root)
        XCTAssertTrue(fm.fileExists(atPath: validURL.path))
        let before = try fm.contentsOfDirectory(atPath: root.path)
        let invalidMetadata: [(String, String, Any)] = [
            ("build", "exactEmbeddedRevision", secret), ("build", "appVersion", secret),
            ("build", "appBuild", secret), ("build", "abbreviatedRevision", "aabbccd"),
            ("build", "revisionState", "abbreviatedEmbedded"), ("build", "algorithmVersion", -10),
            ("band", "firmwareVersion", secret), ("band", "firmwareVersion", "1234567890")
        ]
        for (group, key, value) in invalidMetadata {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            var nested = try XCTUnwrap(json[group] as? [String: Any])
            nested[key] = value
            json[group] = nested
            let tampered = try JSONDecoder().decode(QuickDiagnosticReport.Snapshot.self,
                from: JSONSerialization.data(withJSONObject: json))
            XCTAssertThrowsError(try QuickDiagnosticReport.write(snapshot: tampered, support: root, destinationDirectory: root), key)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), before)
        }
        let invalidCategories: [(String, String, Int)] = [
            ("oxygen", "withinPersonalRange", 7), ("temperature", "outsidePersonalRange", 7),
            ("hrv", "withinPersonalRange", 1), ("respiration", "calibrating", -1)
        ]
        for (vital, state, days) in invalidCategories {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            var metrics = try XCTUnwrap(json["metrics"] as? [String: Any])
            var readings = try XCTUnwrap(metrics["readings"] as? [[String: Any]])
            let index = try XCTUnwrap(readings.firstIndex { ($0["vital"] as? String) == vital })
            readings[index]["state"] = state
            readings[index]["baselineDays"] = days
            metrics["readings"] = readings
            json["metrics"] = metrics
            let tampered = try JSONDecoder().decode(QuickDiagnosticReport.Snapshot.self,
                from: JSONSerialization.data(withJSONObject: json))
            XCTAssertThrowsError(try QuickDiagnosticReport.write(snapshot: tampered, support: root, destinationDirectory: root), vital)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), before)
        }
    }

    func testIMUObservationUsesOnlyExplicitQualifiedOrCandidateRoutes() {
        XCTAssertNil(QuickDiagnosticReport.IMUStage(decodedByRoute: [:]))
        XCTAssertNil(QuickDiagnosticReport.IMUStage(decodedByRoute: ["type40_live": 100, "type43_v20": 4]))
        XCTAssertNil(QuickDiagnosticReport.IMUStage(decodedByRoute: ["type43_imu": 0, "v21_hist": -1]))
        XCTAssertEqual(QuickDiagnosticReport.IMUStage(decodedByRoute: ["type43_imu": 1]), .observed)
        XCTAssertEqual(QuickDiagnosticReport.IMUStage(decodedByRoute: ["v21_hist": 1]), .observed)
        XCTAssertEqual(QuickDiagnosticReport.IMUStage(decodedByRoute: ["type51_raw": 4]), .dedicatedCandidateObserved)
        XCTAssertEqual(QuickDiagnosticReport.IMUStage(decodedByRoute: ["type52_raw": 1]), .dedicatedCandidateObserved)
        XCTAssertEqual(QuickDiagnosticReport.IMUStage(decodedByRoute: ["type52_raw": 1, "v21_hist": 1]), .observed)
    }

    @MainActor
    func testBandQuickStateObservesExistingPresentationWithoutStartingTransfer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let band = BandLink(restoreIdentifier: nil, captureDirectory: root.appendingPathComponent("captures"),
            archiveURL: root.appendingPathComponent("history.json"))
        let before = band.historySyncPresentation
        let metricsPending = band.isCanonicalMetricsPending
        let stats = band.drainStats
        let observation = band.quickDiagnosticState(at: date)
        XCTAssertEqual(observation.sync.phase, .init(before))
        XCTAssertEqual(observation.sync.canonicalMetricsPending, metricsPending)
        XCTAssertNil(observation.transfer, "A cold process cannot manufacture current-pass counters")
        XCTAssertEqual(band.historySyncPresentation, before)
        XCTAssertEqual(band.drainStats, stats)
    }

}
