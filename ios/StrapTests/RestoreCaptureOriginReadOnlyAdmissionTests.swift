import XCTest
import CryptoKit
@testable import Strap

final class RestoreCaptureOriginReadOnlyAdmissionTests: XCTestCase {
    private typealias A = RestoreCaptureOriginReadOnlyAdmission
    private typealias P = RestoreCaptureOriginPlanner
    private let capturePath = "captures/fixture.jsonl"
    private let owner = "SYNTHETIC-PRIVATE-ORIGIN"
    private let raw = Data("abc".utf8)

    private struct Fixture {
        let root: URL
        let stage: URL
        let expected: A.ExpectedStage
        let capturedAt: Date
        let originalHistory: Data
    }

    private func identity(_ data: Data) -> A.Identity {
        .init(bytes: Int64(data.count), sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    private func identity(_ url: URL) throws -> A.Identity {
        let record = try PersistenceDiagnostics.fileRecord(url, relativePath: url.lastPathComponent)
        return .init(bytes: Int64(record.bytes), sha256: record.sha256)
    }

    /// Only synthetic temporary files. The marker and preflight schemas are
    /// exactly the currently deployed StrapBackup.stage v1 schemas. This does
    /// not call or simulate activatePending, or mint a DailyLocalBackup receipt.
    private func fixture(prefixless: Bool = false, extra: [PersistenceDiagnostics.FileRecord] = [],
                         includeDefaultObservation: Bool = true) throws -> Fixture {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stage = root.appendingPathComponent("private-stage", isDirectory: true)
        do {
            try fm.createDirectory(at: stage.appendingPathComponent("captures"), withIntermediateDirectories: true)
            let file = stage.appendingPathComponent(capturePath)
            try raw.write(to: file)
            let plist = try PropertyListSerialization.data(fromPropertyList: [String: Any](), format: .xml, options: 0)
            try plist.write(to: stage.appendingPathComponent("persisted-records.plist"))
            let history = stage.appendingPathComponent("history.sqlite")
            do {
                let db = try HistoryDatabase(url: history)
                if prefixless {
                    try db.registerCaptureSource(filename: "fixture.jsonl", source: owner)
                } else {
                    let snap = try HistoryDatabase.verifiedPrefixSnapshot(
                        of: file, expectedPriorBytes: 0, expectedPriorSha256: nil, targetPrefixBytes: Int64(raw.count)
                    )
                    try db.checkpointCaptureFileMetadata(filename: "fixture.jsonl", source: owner,
                        fileSize: snap.fileSize, modifiedUnix: 1_797_600_000, prefixBytes: snap.prefixBytes,
                        prefixSha256: snap.prefixSha256, status: "closed", priorPrefixVerified: true)
                }
            }
            try PersistenceDiagnostics.finalizePrivateSQLiteSnapshot(history)
            let historyID = try identity(history)
            let paths = ["persisted-records.plist", "history.sqlite", capturePath]
            var records = try paths.map { try PersistenceDiagnostics.fileRecord(stage.appendingPathComponent($0), relativePath: $0) }
            if includeDefaultObservation {
                records.append(.init(path: "source-inventory/strap-history-v18.sqlite-wal", bytes: 42,
                                     sha256: PersistenceDiagnostics.unreadLiveFileDigest))
            }
            records.append(contentsOf: extra)
            let capturedAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-25T00:00:00Z"))
            let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1, purpose: "strap-backup",
                createdAt: capturedAt, bundleIdentifier: "synthetic", build: "fixture", algorithmVersion: 1,
                database: nil, files: records, persistedRecords: [], missing: [], note: "synthetic",
                deviceIdentity: nil, scopedDiagnostic: nil, diagnosticBuild: nil)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let manifestBytes = try encoder.encode(manifest)
            try manifestBytes.write(to: stage.appendingPathComponent("manifest.json"))
            let stageID = UUID()
            let marker = try JSONSerialization.data(withJSONObject: ["version": 1, "stageID": stageID.uuidString], options: [.sortedKeys])
            let receipt = try JSONSerialization.data(withJSONObject: [
                "version": 1, "stageID": stageID.uuidString, "manifestSHA256": identity(manifestBytes).sha256,
                "history": ["bytes": historyID.bytes, "sha256": historyID.sha256]
            ], options: [.sortedKeys])
            try marker.write(to: stage.appendingPathComponent("restore-stage.json"))
            try receipt.write(to: stage.appendingPathComponent("restore-preflight.json"))
            let expected = A.ExpectedStage(stageID: stageID, root: try A.observeRoot(stage),
                manifest: identity(manifestBytes), stageMarker: identity(marker),
                preflightMarker: identity(receipt), history: historyID)
            return .init(root: root, stage: stage, expected: expected, capturedAt: capturedAt,
                         originalHistory: try Data(contentsOf: history))
        } catch {
            try? fm.removeItem(at: root); throw error
        }
    }

    private var localAbsent: P.Local {
        .init(file: .absent, owner: .absent, registry: .absent, aliases: .clear)
    }
    private func proof(_ f: Fixture, expected: A.ExpectedStage? = nil,
                       budget: Int64 = A.maximumReadBytes,
                       cancelled: @escaping () -> Bool = { false }) throws -> A.Advisory {
        try A.provePrivateStage(root: f.stage, expected: expected ?? f.expected,
            locals: [capturePath: localAbsent], existingInert: [:], readBudget: budget, cancelled: cancelled)
    }

    private func assertUnchanged(_ f: Fixture, rawExpected: Data? = nil,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try Data(contentsOf: f.stage.appendingPathComponent("history.sqlite")), f.originalHistory, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: f.stage.appendingPathComponent(capturePath)), rawExpected ?? raw, file: file, line: line)
        XCTAssertEqual(try identity(f.stage.appendingPathComponent("manifest.json")), f.expected.manifest, file: file, line: line)
        XCTAssertEqual(try identity(f.stage.appendingPathComponent("restore-stage.json")), f.expected.stageMarker, file: file, line: line)
        XCTAssertEqual(try identity(f.stage.appendingPathComponent("restore-preflight.json")), f.expected.preflightMarker, file: file, line: line)
        for suffix in ["-wal", "-shm", "-journal"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.stage.appendingPathComponent("history.sqlite" + suffix).path), file: file, line: line)
        }
    }

    func testActualDescriptorCheckedHistoryCensusAndVersionedMappingAreReadOnly() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let advisory = try proof(f)
        XCTAssertEqual(advisory.capturedAt, f.capturedAt, "Captured date, not verification date")
        XCTAssertEqual(advisory.census.schema, .current)
        XCTAssertTrue(advisory.census.authorityJournalClear)
        let row = try XCTUnwrap(advisory.census.rows.first)
        XCTAssertEqual(row.source, owner)
        XCTAssertEqual(row.prefixBytes, Int64(raw.count))
        XCTAssertEqual(row.prefixSHA256, identity(raw).sha256)
        XCTAssertEqual(advisory.proposed.first?.disposition, .eligibleNewCanonical)
        XCTAssertEqual(advisory.proposed.first?.sourcePath, capturePath)
        XCTAssertEqual(advisory.proposed.first?.targetPath, capturePath)
        XCTAssertEqual(advisory.sourceStamps["history.sqlite"]?.bytes, f.expected.history?.bytes)
        XCTAssertEqual(advisory.sourceStamps[capturePath]?.bytes, Int64(raw.count))
        let token = UUID()
        let map = try A.versionTwoMappingBytes(for: advisory, restoreToken: token)
        try A.validateVersionTwoMapping(map, against: advisory, restoreToken: token)
        XCTAssertEqual(try A.versionTwoMappingBytes(for: advisory, restoreToken: token), map)
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: map) as? [String: Any])
        XCTAssertEqual(decoded["version"] as? Int, 2)
        XCTAssertNil(decoded["createdFiles"])
        XCTAssertNotNil(decoded["historyStamp"])
        let entries = try XCTUnwrap(decoded["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.first?["sourcePath"] as? String, capturePath)
        XCTAssertEqual(entries.first?["targetPath"] as? String, capturePath)
        XCTAssertFalse(String(decoding: map, as: UTF8.self).contains(owner))
        try assertUnchanged(f)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.root.path), ["private-stage"])
    }

    func testPrefixlessPriorRemainsDescriptiveAndMappingNeverClaimsSource() throws {
        let f = try fixture(prefixless: true)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let advisory = try proof(f)
        XCTAssertEqual(advisory.census.rows.first?.source, owner)
        XCTAssertEqual(advisory.census.rows.first?.prefixBytes, 0)
        XCTAssertNil(advisory.census.rows.first?.prefixSHA256)
        let item = try XCTUnwrap(advisory.proposed.first)
        XCTAssertEqual(item.disposition, .quarantine(.historicalProofMissing))
        let receipt = try XCTUnwrap(item.inertReceipts.first)
        XCTAssertEqual(receipt.originalManifestSHA256, f.expected.manifest.sha256)
        XCTAssertEqual(item.targetPath, P.inertPath(receipt))
        let repeated = try proof(f)
        XCTAssertEqual(repeated.proposed, advisory.proposed)
        let token = UUID()
        let map = try A.versionTwoMappingBytes(for: advisory, restoreToken: token)
        try A.validateVersionTwoMapping(map, against: repeated, restoreToken: token)
        XCTAssertFalse(String(decoding: map, as: UTF8.self).contains(owner))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.stage.appendingPathComponent(item.targetPath).path))
        try assertUnchanged(f)
    }

    func testStageIdentityMismatchCancellationAndReadBudgetFailClosed() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let e = f.expected
        let wrong = A.ExpectedStage(stageID: UUID(), root: e.root, manifest: e.manifest,
                                    stageMarker: e.stageMarker, preflightMarker: e.preflightMarker, history: e.history)
        XCTAssertThrowsError(try proof(f, expected: wrong))
        let wrongHistory = A.ExpectedStage(stageID: e.stageID, root: e.root, manifest: e.manifest,
                                           stageMarker: e.stageMarker, preflightMarker: e.preflightMarker, history: nil)
        XCTAssertThrowsError(try proof(f, expected: wrongHistory))
        let differentRoot = try A.observeRoot(f.root)
        let wrongRoot = A.ExpectedStage(stageID: e.stageID, root: differentRoot, manifest: e.manifest,
                                        stageMarker: e.stageMarker, preflightMarker: e.preflightMarker, history: e.history)
        XCTAssertThrowsError(try proof(f, expected: wrongRoot))
        XCTAssertThrowsError(try proof(f, budget: 1)) { XCTAssertEqual($0 as? A.Failure, .capacity) }
        let markersOnly = e.manifest.bytes + e.stageMarker.bytes + e.preflightMarker.bytes
        XCTAssertThrowsError(try proof(f, budget: markersOnly + (e.history?.bytes ?? 0))) {
            XCTAssertEqual($0 as? A.Failure, .capacity, "Two history reads must be budgeted")
        }
        var checks = 0
        XCTAssertThrowsError(try proof(f, cancelled: { checks += 1; return checks >= 12 })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertGreaterThanOrEqual(checks, 12)
        var censusChecks = 0
        XCTAssertThrowsError(try HistoryDatabase.readRestoreCaptureOriginCensus(
            privateArchive: f.stage.appendingPathComponent("history.sqlite"),
            shouldCancel: { censusChecks += 1; return censusChecks >= 4 })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertGreaterThanOrEqual(censusChecks, 4)
        var plannerChecks = 0
        XCTAssertThrowsError(try P.plan(files: [.init(path: capturePath, manifest: identity(raw).planner,
                    verifiedPrivateCopy: .init(identity: identity(raw).planner, modifiedUnix: 42, closed: true))],
                    census: .init(schema: .absent, authorityJournalClear: false, rows: []), locals: [:],
                    existingInert: [:], manifestSHA256: f.expected.manifest.sha256,
                    cancelled: { plannerChecks += 1; return plannerChecks >= 3 })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertGreaterThanOrEqual(plannerChecks, 3)
        try assertUnchanged(f)
    }

    func testChangedRawAndSymbolicLinkDirectoryNeverSupplyEvidence() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let rawURL = f.stage.appendingPathComponent(capturePath)
        let changed = Data("xyz".utf8)
        try changed.write(to: rawURL)
        XCTAssertThrowsError(try proof(f)) { XCTAssertEqual($0 as? A.Failure, .changed) }
        try assertUnchanged(f, rawExpected: changed)
        try raw.write(to: rawURL)

        let actualCaptures = f.stage.appendingPathComponent("captures")
        let moved = f.root.appendingPathComponent("moved-synthetic-captures")
        try FileManager.default.moveItem(at: actualCaptures, to: moved)
        try FileManager.default.createSymbolicLink(at: actualCaptures, withDestinationURL: moved)
        XCTAssertThrowsError(try proof(f))
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("fixture.jsonl")), raw)
        XCTAssertEqual(try Data(contentsOf: f.stage.appendingPathComponent("history.sqlite")), f.originalHistory)
        // B1 never follows or removes the unknown link or its target.
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: actualCaptures.path)[.type] as? FileAttributeType, .typeSymbolicLink)
    }

    func testPrivateHistoryDigestAndUnexpectedCompanionFailWithoutCleanup() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let history = f.stage.appendingPathComponent("history.sqlite")
        var altered = f.originalHistory
        XCTAssertFalse(altered.isEmpty)
        altered[altered.startIndex] ^= 1
        try altered.write(to: history)
        XCTAssertThrowsError(try proof(f)) { XCTAssertEqual($0 as? A.Failure, .changed) }
        XCTAssertEqual(try Data(contentsOf: history), altered)
        try f.originalHistory.write(to: history)

        let companion = f.stage.appendingPathComponent("history.sqlite-journal")
        let unexpected = Data("synthetic unknown companion".utf8)
        try unexpected.write(to: companion)
        XCTAssertThrowsError(try proof(f))
        XCTAssertEqual(try Data(contentsOf: companion), unexpected)
        XCTAssertEqual(try Data(contentsOf: history), f.originalHistory)
        XCTAssertEqual(try Data(contentsOf: f.stage.appendingPathComponent(capturePath)), raw)
    }

    func testManifestParentFileAndCaseAliasFailBeforeAnyPlacement() throws {
        for badPath in ["captures/fixture.jsonl/child.jsonl", "captures/FIXTURE.JSONL/deeper/child.jsonl"] {
            let extra = PersistenceDiagnostics.FileRecord(path: badPath, bytes: Int(raw.count), sha256: identity(raw).sha256)
            let f = try fixture(extra: [extra])
            defer { try? FileManager.default.removeItem(at: f.root) }
            XCTAssertThrowsError(try proof(f))
            try assertUnchanged(f)
        }
    }

    func testLegacyObservationMetadataAndExactSixProducerMarkersStayNonmaterialized() throws {
        let six = ["strap-history-v18.sqlite", BandMetricsStorage.filename].flatMap { name in
            ["", "-wal", "-shm"].map { "source-inventory/" + name + $0 }
        }
        XCTAssertEqual(Set(six).count, 6)
        var observations = six.map { PersistenceDiagnostics.FileRecord(path: $0, bytes: 42,
            sha256: PersistenceDiagnostics.unreadLiveFileDigest) }
        // The exact e825 prior-reader contract admits 64-byte observation
        // metadata without treating it as a cryptographic digest or a file.
        // Nested legacy paths and distinct case-varied metadata are allowed.
        observations.append(.init(path: "source-inventory/legacy/old-observation.sqlite", bytes: 7,
                                  sha256: String(repeating: "g", count: 64)))
        observations.append(.init(path: "source-inventory/legacy/OLD-OBSERVATION.sqlite", bytes: 8,
                                  sha256: String(repeating: "h", count: 64)))
        let f = try fixture(extra: observations, includeDefaultObservation: false)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let advisory = try proof(f)
        XCTAssertEqual(advisory.proposed.count, 1)
        XCTAssertEqual(advisory.captureRecords.keys.sorted(), [capturePath])
        XCTAssertFalse(advisory.sourceStamps.keys.contains { $0.hasPrefix("source-inventory/") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.stage.appendingPathComponent("source-inventory").path))
        XCTAssertEqual(advisory.proposed.first?.disposition, .eligibleNewCanonical)
        let map = try A.versionTwoMappingBytes(for: advisory, restoreToken: UUID())
        XCTAssertFalse(String(decoding: map, as: UTF8.self).contains("source-inventory"))
        XCTAssertFalse(String(decoding: map, as: UTF8.self).contains(String(repeating: "g", count: 64)))
        try assertUnchanged(f)
    }

    func testUnknownObservationMarkersMalformedMetadataAndActualHashAliasesHold() throws {
        let sentinel = PersistenceDiagnostics.unreadLiveFileDigest
        let legacy = String(repeating: "g", count: 64)
        let malformed: [PersistenceDiagnostics.FileRecord] = [
            .init(path: "source-inventory/foreign.sqlite", bytes: 4, sha256: sentinel),
            .init(path: "source-inventory/legacy/nested.sqlite", bytes: 4, sha256: sentinel),
            .init(path: "source-inventory/STRAP-HISTORY-V18.SQLITE", bytes: 4, sha256: sentinel),
            .init(path: "source-inventory/strap-history-v18.sqlite", bytes: 4, sha256: String(repeating: "a", count: 63)),
            .init(path: "source-inventory/legacy/../bad.sqlite", bytes: 4, sha256: legacy),
            .init(path: "source-inventory/legacy bad.sqlite", bytes: 4, sha256: legacy),
            .init(path: "source-inventory/legacy/negative.sqlite", bytes: -1, sha256: legacy),
            // Exact observation duplicate, including the fixture's default row.
            .init(path: "source-inventory/strap-history-v18.sqlite-wal", bytes: 4, sha256: sentinel),
            // Materialized records still require lowercase full SHA and exact
            // case-folded uniqueness; len64 legacy metadata is not proof here.
            .init(path: "captures/unverified.jsonl", bytes: 3, sha256: legacy),
            .init(path: capturePath, bytes: 3, sha256: identity(raw).sha256),
            .init(path: "captures/FIXTURE.JSONL", bytes: 3, sha256: identity(raw).sha256)
        ]
        for record in malformed {
            let f = try fixture(extra: [record])
            defer { try? FileManager.default.removeItem(at: f.root) }
            XCTAssertThrowsError(try proof(f), record.path)
            try assertUnchanged(f)
        }
    }

    func testPhysicalObservationNamespaceCannotBecomeAnOuterMaterializedFile() throws {
        let fm = FileManager.default
        for name in ["source-inventory", "SOURCE-INVENTORY"] {
            let f = try fixture()
            defer { try? fm.removeItem(at: f.root) }
            let directory = f.stage.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let observation = directory.appendingPathComponent("strap-history-v18.sqlite-wal")
            let bytes = Data("synthetic observation bytes, never a copied record".utf8)
            try bytes.write(to: observation)
            XCTAssertThrowsError(try proof(f)) { XCTAssertEqual($0 as? A.Failure, .receiptMismatch) }
            XCTAssertEqual(try Data(contentsOf: observation), bytes)
            try assertUnchanged(f)
        }
        let f = try fixture(includeDefaultObservation: false)
        defer { try? fm.removeItem(at: f.root) }
        let target = f.root.appendingPathComponent("synthetic-observation-target", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let link = f.stage.appendingPathComponent("source-inventory")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try proof(f))
        XCTAssertEqual(try fm.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType, .typeSymbolicLink)
        try assertUnchanged(f)
    }

    func testVersionTwoMappingRejectsUnknownRebindingMissingEntriesAndWrongToken() throws {
        let f = try fixture(prefixless: true)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let advisory = try proof(f)
        let token = UUID()
        let valid = try A.versionTwoMappingBytes(for: advisory, restoreToken: token)
        try A.validateVersionTwoMapping(valid, against: advisory, restoreToken: token)
        XCTAssertThrowsError(try A.validateVersionTwoMapping(valid, against: advisory, restoreToken: UUID()))
        XCTAssertThrowsError(try A.validateVersionTwoMapping(valid, against: advisory, restoreToken: token, cancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
        let original = try XCTUnwrap(try JSONSerialization.jsonObject(with: valid) as? [String: Any])
        for code in 0..<6 {
            var changed = original
            switch code {
            case 0: changed["version"] = 1
            case 1: changed["createdFiles"] = ["captures/fixture.jsonl"]
            case 2: changed["entries"] = []
            case 3: changed.removeValue(forKey: "historyStamp")
            default:
                var entries = try XCTUnwrap(changed["entries"] as? [[String: Any]])
                if code == 4 { entries[0]["targetPath"] = "captures/unknown.jsonl" }
                else { entries[0]["sourcePath"] = "captures/foreign.jsonl" }
                changed["entries"] = entries
            }
            let malformed = try JSONSerialization.data(withJSONObject: changed, options: [.sortedKeys])
            XCTAssertThrowsError(try A.validateVersionTwoMapping(malformed, against: advisory, restoreToken: token))
        }
        let originalItem = try XCTUnwrap(advisory.proposed.first)
        let rebound = P.Proposed(sourcePath: originalItem.sourcePath, targetPath: "captures/foreign.jsonl",
            disposition: originalItem.disposition, historical: originalItem.historical, inertReceipts: originalItem.inertReceipts)
        let fabricated = A.Advisory(expectation: advisory.expectation, capturedAt: advisory.capturedAt,
            captureRecords: advisory.captureRecords, sourceStamps: advisory.sourceStamps, census: advisory.census, proposed: [rebound])
        XCTAssertThrowsError(try A.versionTwoMappingBytes(for: fabricated, restoreToken: token)) {
            XCTAssertEqual($0 as? A.Failure, .mappingMismatch)
        }
        // A journal is only a map proposal. Validation did not create an
        // inert target or return any removal list for rollback.
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.stage.appendingPathComponent(originalItem.targetPath).path))
        try assertUnchanged(f)
    }

    func testFabricatedAdvisoryCannotIntroduceSourceAliasesOrReservedNamespace() throws {
        let f = try fixture(prefixless: true)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let a = try proof(f)
        let original = try XCTUnwrap(a.proposed.first)
        let rawIdentity = try XCTUnwrap(a.captureRecords[capturePath])
        let rawStamp = try XCTUnwrap(a.sourceStamps[capturePath])
        let token = UUID()

        func fabricated(_ items: [P.Proposed]) -> A.Advisory {
            var records = [String: A.Identity]()
            var stamps = a.sourceStamps
            stamps.removeValue(forKey: capturePath)
            for item in items {
                records[item.sourcePath] = rawIdentity
                stamps[item.sourcePath] = rawStamp
            }
            return .init(expectation: a.expectation, capturedAt: a.capturedAt, captureRecords: records,
                         sourceStamps: stamps, census: a.census, proposed: items)
        }

        // Both source paths get different deterministic inert targets; target
        // uniqueness alone would not reject the malformed source alias.
        let alias = "captures/FIXTURE.JSONL"
        let receipt = try P.inertReceipt(path: alias, identity: rawIdentity.planner,
                                        originalManifestSHA256: a.expectation.manifest.sha256)
        let duplicate = P.Proposed(sourcePath: alias, targetPath: P.inertPath(receipt),
            disposition: .quarantine(.basenameAlias), historical: nil, inertReceipts: [receipt])
        XCTAssertNotEqual(original.targetPath, duplicate.targetPath)
        XCTAssertThrowsError(try A.versionTwoMappingBytes(for: fabricated([original, duplicate]), restoreToken: token)) {
            XCTAssertEqual($0 as? A.Failure, .mappingMismatch)
        }

        // The parent is quarantined, so final targets themselves do not
        // conflict; the independent source parent-file guard must reject.
        let nested = "captures/fixture.jsonl/child.jsonl"
        let child = P.Proposed(sourcePath: nested, targetPath: nested,
            disposition: .unrelated, historical: nil, inertReceipts: [])
        XCTAssertThrowsError(try A.versionTwoMappingBytes(for: fabricated([original, child]), restoreToken: token)) {
            XCTAssertEqual($0 as? P.Failure, .ambiguousPath)
        }

        let reserved = "captures/RESTORE-UNPROVEN-V1/fixture/capture.jsonl"
        let unknownInert = P.Proposed(sourcePath: reserved, targetPath: reserved,
            disposition: .unrelated, historical: nil, inertReceipts: [])
        XCTAssertThrowsError(try A.versionTwoMappingBytes(for: fabricated([unknownInert]), restoreToken: token)) {
            XCTAssertEqual($0 as? A.Failure, .mappingMismatch)
        }
        try assertUnchanged(f)
    }
}
