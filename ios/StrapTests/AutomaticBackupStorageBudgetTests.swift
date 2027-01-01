import Foundation
import XCTest
@testable import Strap

final class AutomaticBackupStorageBudgetTests: XCTestCase {
    private let fm = FileManager.default
    private let now = Date(timeIntervalSince1970: 1_795_600_000)

    private func root() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("backup-budget-" + UUID().uuidString)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func repository(_ root: URL) -> ChunkedBackupRepository {
        var repo = ChunkedBackupRepository(root: root.appendingPathComponent("repository"))
        repo.reserveBytes = 0
        repo.availableBytes = { _ in 100_000_000 }
        return repo
    }

    private func source(_ root: URL, data: Data) throws -> (URL, [ChunkedBackupRepository.SourceFile]) {
        let folder = root.appendingPathComponent("source-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try data.write(to: folder.appendingPathComponent("history.sqlite"))
        return (folder, [.init(path: "history.sqlite", expectedSHA256: PersistenceDiagnostics.digest(data))])
    }

    private func random(_ count: Int, seed: UInt64) -> Data {
        var state = seed
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            bytes[index] = UInt8(truncatingIfNeeded: state)
        }
        return Data(bytes)
    }

    private func inventory(_ root: URL) throws -> [String: String] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        let enumerator = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: Array(keys)))
        var actual: [String: String] = [:]
        for case let url as URL in enumerator {
            if try url.resourceValues(forKeys: keys).isRegularFile == true {
                actual[url.path] = try PersistenceDiagnostics.fileRecord(url, relativePath: url.lastPathComponent).sha256
            }
        }
        return actual
    }

    func testOverBudgetRejectedBeforeWritingAnyNewChunkOrManifest() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let repo = repository(base)
        let previousData = random(800_000, seed: 1)
        let (first, firstFiles) = try source(base, data: previousData)
        let previous = try repo.commit(folder: first, files: firstFiles, now: now).snapshot
        // A capped route counts and preserves unrelated old interrupted bytes.
        let oldPartial = repo.root.appendingPathComponent("old-evidence.partial")
        try Data([5, 8, 2]).write(to: oldPartial)
        let before = try inventory(repo.root)
        let used = try ChunkedBackupRepository.storedLogicalBytes(at: repo.root)
        let (second, secondFiles) = try source(base, data: random(900_000, seed: 2))
        XCTAssertThrowsError(try repo.commitCapped(folder: second, files: secondFiles,
            now: now.addingTimeInterval(86_400), storageLimitBytes: used + 200)) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.StorageBudgetFailure, .limitReached(limit: used + 200))
        }
        XCTAssertEqual(try inventory(repo.root), before)
        XCTAssertEqual(try repo.snapshots().map(\.id), [previous.id])
        try repo.verify(previous.id)
        let restoration = base.appendingPathComponent("old-restored")
        try repo.materialize(previous.id, to: restoration)
        XCTAssertEqual(try Data(contentsOf: restoration.appendingPathComponent("history.sqlite")), previousData)
    }

    func testActualCompressionAndDedupFitSmallLimitButManifestStillRequiresSpace() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let repo = repository(base)
        let data = Data(count: ChunkedBackupRepository.chunkSize * 4)
        let (folder, files) = try source(base, data: data)
        // Raw source is 1 MiB but a single compressible stored chunk and a
        // real manifest fit. A raw logical size guess would incorrectly deny.
        let cap: Int64 = 10_000
        let first = try repo.commitCapped(folder: folder, files: files, now: now, storageLimitBytes: cap)
        XCTAssertEqual(first.statistics.newChunks, 1)
        XCTAssertEqual(first.statistics.reusedChunks, 3)
        XCTAssertLessThanOrEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), cap)
        let second = try repo.commitCapped(folder: folder, files: files,
            now: now.addingTimeInterval(86_400), storageLimitBytes: cap)
        XCTAssertEqual(second.statistics.newChunks, 0)
        XCTAssertEqual(second.statistics.reusedChunks, 4)
        XCTAssertLessThanOrEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), cap)
        try repo.verify(first.snapshot.id); try repo.verify(second.snapshot.id)
        let restored = base.appendingPathComponent("restored")
        try repo.materialize(second.snapshot.id, to: restored)
        XCTAssertEqual(try Data(contentsOf: restored.appendingPathComponent("history.sqlite")), data)
        let used = try ChunkedBackupRepository.storedLogicalBytes(at: repo.root)
        let before = try inventory(repo.root)
        // Even a completely deduplicated generation consumes a new manifest.
        XCTAssertThrowsError(try repo.commitCapped(folder: folder, files: files,
            now: now.addingTimeInterval(2 * 86_400), storageLimitBytes: used + 1))
        XCTAssertEqual(try inventory(repo.root), before)
    }

    func testUnverifiedOccupiedMemberIsNotReplacedInCappedRoute() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let repo = repository(base)
        let (folder, files) = try source(base, data: random(300_000, seed: 8))
        let first = try repo.commit(folder: folder, files: files, now: now).snapshot
        let name = try XCTUnwrap(first.files.first?.chunks.first)
        let chunk = repo.root.appendingPathComponent("chunks/\(name.prefix(2))/\(name)")
        try Data([0, 5, 3]).write(to: chunk)
        let before = try inventory(repo.root)
        // Preserve the damaged member, not a new falsely verified generation.
        // The unchanged uncapped repair route has its own existing regression.
        XCTAssertThrowsError(try repo.commitCapped(folder: folder, files: files,
            now: now.addingTimeInterval(86_400), storageLimitBytes: 10_000_000)) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.StorageBudgetFailure, .occupiedUnverified)
        }
        XCTAssertEqual(try inventory(repo.root), before)
        XCTAssertEqual(try repo.snapshots().map(\.id), [first.id])
        XCTAssertEqual(try Data(contentsOf: chunk), Data([0, 5, 3]))
    }

    func testPrivateSourceAndPreferenceRecheckedAfterPlanningBeforeFirstWrite() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        var repo = repository(base)
        let original = random(10_000, seed: 3)
        let (folder, files) = try source(base, data: original)
        var unchanged = true
        repo.availableBytes = { _ in
            // This real existing free-space guard runs after a complete plan
            // and before execution. Simulate a changed opt-in preference.
            unchanged = false
            return 100_000_000
        }
        XCTAssertThrowsError(try repo.commitCapped(folder: folder, files: files,
            now: now, storageLimitBytes: 1_000_000, budgetStillSelected: { unchanged })) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.StorageBudgetFailure, .selectionChanged)
        }
        XCTAssertTrue(try repo.snapshots().isEmpty)
        XCTAssertEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), 0)
        repo.availableBytes = { _ in
            // A private source unexpectedly changes between the two passes.
            try? Data(repeating: 7, count: original.count).write(to: folder.appendingPathComponent("history.sqlite"))
            return 100_000_000
        }
        XCTAssertThrowsError(try repo.commitCapped(folder: folder, files: files,
            now: now, storageLimitBytes: 1_000_000))
        XCTAssertTrue(try repo.snapshots().isEmpty)
        XCTAssertEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), 0)
    }

    func testFinalPrewriteCensusAndOccupiedPartialRejectWithoutClobbering() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        var repo = repository(base)
        let data = random(20_000, seed: 29)
        let (folder, files) = try source(base, data: data)
        let unknown = repo.root.appendingPathComponent("new-unknown")
        // Insert unrelated bytes at the real free-space probe boundary;
        // the cap census after the probe must refuse before any payload.
        let cap: Int64 = 50_000
        let sentinel = Data(repeating: 4, count: 40_000)
        repo.availableBytes = { _ in
            try? sentinel.write(to: unknown)
            return 100_000_000
        }
        XCTAssertThrowsError(try repo.commitCapped(folder: folder, files: files, now: now, storageLimitBytes: cap)) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.StorageBudgetFailure, .limitReached(limit: cap))
        }
        XCTAssertTrue(try repo.snapshots().isEmpty)
        XCTAssertEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), Int64(sentinel.count))
        XCTAssertEqual(try Data(contentsOf: unknown), sentinel)
        // An exact occupied partial name appearing after the plan must not
        // be overwritten or swept, even with sufficient headroom.
        let name = PersistenceDiagnostics.digest(data)
        let partial = repo.root.appendingPathComponent("chunks/\(name.prefix(2))/\(name).partial")
        let protected = Data([9, 8, 7])
        repo.availableBytes = { _ in
            try? self.fm.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? protected.write(to: partial)
            return 100_000_000
        }
        XCTAssertThrowsError(try repo.commitCapped(folder: folder, files: files, now: now,
            storageLimitBytes: 1_000_000)) {
            XCTAssertEqual($0 as? ChunkedBackupRepository.StorageBudgetFailure, .occupiedUnverified)
        }
        XCTAssertTrue(try repo.snapshots().isEmpty)
        XCTAssertEqual(try Data(contentsOf: partial), protected)
        XCTAssertEqual(try Data(contentsOf: unknown), sentinel)
        XCTAssertEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root),
                       Int64(sentinel.count + protected.count))
    }

    func testStrictLogicalCensusRejectsAliasesAndEntryBudget() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let repo = repository(base)
        XCTAssertEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), 0)
        try fm.createDirectory(at: repo.root, withIntermediateDirectories: true)
        let payload = repo.root.appendingPathComponent("unknown-existing")
        try Data([1, 2, 3]).write(to: payload)
        XCTAssertEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), 3)
        XCTAssertThrowsError(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root, maximumEntries: 0))
        let elsewhere = base.appendingPathComponent("protected")
        try Data([9, 8]).write(to: elsewhere)
        let alias = repo.root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root))
        XCTAssertEqual(try Data(contentsOf: elsewhere), Data([9, 8]))
    }

    func testRepositoryLimitPreferenceDefaultsAndMalformedValues() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(try DailyLocalBackup.repositoryLimitBytes(defaults))
        defaults.set(0, forKey: DailyLocalBackup.repositoryLimitKey)
        XCTAssertNil(try DailyLocalBackup.repositoryLimitBytes(defaults))
        for gib in [1, 2, 4, 8, 16] {
            defaults.set(gib, forKey: DailyLocalBackup.repositoryLimitKey)
            XCTAssertEqual(try DailyLocalBackup.repositoryLimitBytes(defaults), Int64(gib) * 1_073_741_824)
        }
        for malformed: Any in [true, false, -1, 3, 1.5, "1", "bad"] {
            defaults.set(malformed, forKey: DailyLocalBackup.repositoryLimitKey)
            XCTAssertThrowsError(try DailyLocalBackup.repositoryLimitBytes(defaults))
        }
    }

    private func verifiedPrior(root: URL, repository: ChunkedBackupRepository,
                               date: Date) throws -> DailyLocalBackup.VerifiedSnapshot {
        let folder = root.appendingPathComponent("prior-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let plist = folder.appendingPathComponent("persisted-records.plist")
        try PropertyListSerialization.data(fromPropertyList: ["strap.days.v1": Data("[]".utf8)],
            format: .xml, options: 0).write(to: plist)
        let file = try PersistenceDiagnostics.fileRecord(plist, relativePath: "persisted-records.plist")
        let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1, purpose: "strap-backup", createdAt: date,
            bundleIdentifier: "synthetic", build: "fixture", algorithmVersion: 18,
            database: nil, files: [file], persistedRecords: [], missing: [], note: "fixture", deviceIdentity: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: folder.appendingPathComponent("manifest.json"))
        return try DailyLocalBackup.publishVerifiedSnapshot(folder: folder, manifest: manifest, repository: repository, now: date)
    }

    func testDueActorOverCapPausesBeforeStagingAndPreservesReceiptAndOldFiles() async throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let support = base.appendingPathComponent("support"), documents = base.appendingPathComponent("documents")
        for folder in [support, documents] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let daily = support.appendingPathComponent("daily-backups")
        let repo = DailyLocalBackup.repository(in: daily)
        let date = Date().addingTimeInterval(-40 * 86_400)
        let older = try verifiedPrior(root: base, repository: repo, date: date)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try DailyLocalBackup.recordVerified(older, defaults: defaults)
        let receipt = try XCTUnwrap(DailyLocalBackup.recordedReceipt(defaults))
        defaults.set(true, forKey: DailyLocalBackup.enabledKey)
        defaults.set(1, forKey: DailyLocalBackup.repositoryLimitKey)
        let unknown = repo.root.appendingPathComponent("existing-sparse")
        try Data([7]).write(to: unknown)
        let file = try FileHandle(forWritingTo: unknown)
        try file.truncate(atOffset: 1_073_741_824); try file.close()
        let interrupted = daily.appendingPathComponent(".pending-preserve")
        try fm.createDirectory(at: interrupted, withIntermediateDirectories: false)
        let sentinel = interrupted.appendingPathComponent("evidence")
        try Data([6]).write(to: sentinel)
        let scheduler = DailyLocalBackup()
        let attempted = await scheduler.runIfDueDeferred(now: Date(), defaults: defaults,
            supportDirectory: support, documentsDirectory: documents)
        XCTAssertTrue(attempted)
        XCTAssertEqual(DailyLocalBackup.recordedReceipt(defaults), receipt)
        XCTAssertEqual(defaults.string(forKey: DailyLocalBackup.verificationStateKey),
                       DailyLocalBackup.VerificationState.manifestMatched.rawValue)
        XCTAssertNotNil(defaults.string(forKey: DailyLocalBackup.repositoryBudgetPauseKey))
        XCTAssertEqual(try repo.snapshots().map(\.id), [receipt.identity.id])
        try repo.verify(receipt.identity.id)
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([6]))
        XCTAssertEqual((try fm.attributesOfItem(atPath: unknown.path)[.size] as? NSNumber)?.int64Value,
                       1_073_741_824)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: daily.path).filter { $0.hasPrefix(".pending-") },
                       [".pending-preserve"])
    }

    func testSuccessfulCappedActorDoesNotRunExistingRetentionOrStagingSweep() async throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let support = base.appendingPathComponent("support"), documents = base.appendingPathComponent("documents")
        for folder in [support, documents] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let daily = support.appendingPathComponent("daily-backups")
        let repo = DailyLocalBackup.repository(in: daily)
        let older = try verifiedPrior(root: base, repository: repo, date: Date().addingTimeInterval(-40 * 86_400))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try DailyLocalBackup.recordVerified(older, defaults: defaults)
        defaults.set(true, forKey: DailyLocalBackup.enabledKey)
        defaults.set(1, forKey: DailyLocalBackup.repositoryLimitKey)
        defaults.set(7, forKey: DailyLocalBackup.retentionKey)
        let interrupted = daily.appendingPathComponent(".pending-preserve")
        try fm.createDirectory(at: interrupted, withIntermediateDirectories: false)
        let sentinel = interrupted.appendingPathComponent("evidence")
        try Data([6]).write(to: sentinel)
        let scheduler = DailyLocalBackup()
        let attempted = await scheduler.runIfDueDeferred(now: Date(), defaults: defaults,
            supportDirectory: support, documentsDirectory: documents)
        XCTAssertTrue(attempted)
        let latest = try XCTUnwrap(DailyLocalBackup.recordedReceipt(defaults))
        XCTAssertNotEqual(latest.identity.id, older.identity.id)
        XCTAssertEqual(try repo.snapshots().count, 2)
        try repo.verify(older.identity.id); try repo.verify(latest.identity.id)
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([6]))
        XCTAssertNil(defaults.string(forKey: DailyLocalBackup.repositoryBudgetPauseKey))
    }

    func testAtCapacityRecoversAlreadyPublishedRecentGenerationWithoutNewWrites() async throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        let support = base.appendingPathComponent("support"), documents = base.appendingPathComponent("documents")
        for folder in [support, documents] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let daily = support.appendingPathComponent("daily-backups")
        let repo = DailyLocalBackup.repository(in: daily)
        let existing = try verifiedPrior(root: base, repository: repo, date: Date().addingTimeInterval(-3600))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: DailyLocalBackup.enabledKey)
        defaults.set(1, forKey: DailyLocalBackup.repositoryLimitKey)
        // Already past the selected cap, and publication completed before the
        // previous process could write its receipt. Adoption adds no member.
        let unknown = repo.root.appendingPathComponent("existing-sparse")
        try Data([7]).write(to: unknown)
        let file = try FileHandle(forWritingTo: unknown)
        try file.truncate(atOffset: 1_073_741_824); try file.close()
        let used = try ChunkedBackupRepository.storedLogicalBytes(at: repo.root)
        XCTAssertNil(DailyLocalBackup.recordedReceipt(defaults))
        let scheduler = DailyLocalBackup()
        let attempted = await scheduler.runIfDueDeferred(now: Date(), defaults: defaults,
            supportDirectory: support, documentsDirectory: documents)
        XCTAssertTrue(attempted)
        XCTAssertEqual(DailyLocalBackup.recordedReceipt(defaults)?.identity, existing.identity)
        XCTAssertEqual(DailyLocalBackup.recordedReceipt(defaults)?.capturedAt, existing.capturedAt)
        XCTAssertNil(defaults.string(forKey: DailyLocalBackup.repositoryBudgetPauseKey))
        XCTAssertEqual(try repo.snapshots().map(\.id), [existing.identity.id])
        XCTAssertEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), used)
        try repo.verify(existing.identity.id)
    }

    // The production receipt write happens after verified publication and
    // immediately before the retention decision. This exact preference
    // callback models a user changing the limit at that point, without a
    // new production seam or racing a timer in the test.
    private final class ReceiptSwitchDefaults: UserDefaults {
        var switchOnReceipt: Any?
        override func set(_ value: Any?, forKey defaultName: String) {
            super.set(value, forKey: defaultName)
            if defaultName == DailyLocalBackup.verifiedReceiptKey, let selection = switchOnReceipt {
                super.set(selection, forKey: DailyLocalBackup.repositoryLimitKey)
                switchOnReceipt = nil
            }
        }
    }

    func testRetentionRechecksLimitAfterPreviouslyUncappedVerifiedPublication() async throws {
        for selection: Any in [1, "invalid", 0] {
            let base = try root(); defer { try? fm.removeItem(at: base) }
            let support = base.appendingPathComponent("support"), documents = base.appendingPathComponent("documents")
            for folder in [support, documents] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
            let daily = support.appendingPathComponent("daily-backups")
            let repo = DailyLocalBackup.repository(in: daily)
            let older = try verifiedPrior(root: base, repository: repo, date: Date().addingTimeInterval(-40 * 86_400))
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(ReceiptSwitchDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            try DailyLocalBackup.recordVerified(older, defaults: defaults)
            defaults.set(true, forKey: DailyLocalBackup.enabledKey)
            defaults.set(7, forKey: DailyLocalBackup.retentionKey)
            XCTAssertNil(try DailyLocalBackup.repositoryLimitBytes(defaults))
            defaults.switchOnReceipt = selection
            let scheduler = DailyLocalBackup()
            let attempted = await scheduler.runIfDueDeferred(now: Date(), defaults: defaults,
                supportDirectory: support, documentsDirectory: documents)
            XCTAssertTrue(attempted)
            XCTAssertNil(defaults.switchOnReceipt)
            let latest = try XCTUnwrap(DailyLocalBackup.recordedReceipt(defaults))
            XCTAssertNotEqual(latest.identity.id, older.identity.id)
            try repo.verify(latest.identity.id)
            if selection as? Int == 0 {
                // Unchanged explicit unlimited policy still performs its
                // existing retention operation on these synthetic fixtures.
                XCTAssertEqual(try repo.snapshots().map(\.id), [latest.identity.id])
            } else {
                XCTAssertEqual(try repo.snapshots().count, 2)
                try repo.verify(older.identity.id)
            }
        }
    }

    #if canImport(CryptoKit)
    func testNativeEncryptedBudgetAccountsForSealedBytesAndDedup() throws {
        let base = try root(); defer { try? fm.removeItem(at: base) }
        var repo = repository(base)
        repo.keys = try BackupKeys(master: Data(repeating: 0xA3, count: 32))
        let data = Data(count: ChunkedBackupRepository.chunkSize * 4)
        let (folder, files) = try source(base, data: data)
        let limit: Int64 = 10_000
        let first = try repo.commitCapped(folder: folder, files: files, now: now, storageLimitBytes: limit)
        XCTAssertEqual(first.snapshot.version, 2)
        XCTAssertEqual(first.statistics.newChunks, 1)
        XCTAssertLessThanOrEqual(try ChunkedBackupRepository.storedLogicalBytes(at: repo.root), limit)
        let second = try repo.commitCapped(folder: folder, files: files, now: now.addingTimeInterval(86_400),
            storageLimitBytes: limit)
        XCTAssertEqual(second.statistics.newChunks, 0)
        try repo.verify(first.snapshot.id); try repo.verify(second.snapshot.id)
        let used = try ChunkedBackupRepository.storedLogicalBytes(at: repo.root)
        let before = try inventory(repo.root)
        XCTAssertThrowsError(try repo.commitCapped(folder: folder, files: files, now: now.addingTimeInterval(172_800),
            storageLimitBytes: used + 1))
        XCTAssertEqual(try inventory(repo.root), before)
        let restored = base.appendingPathComponent("restored-encrypted")
        try repo.materialize(second.snapshot.id, to: restored)
        XCTAssertEqual(try Data(contentsOf: restored.appendingPathComponent("history.sqlite")), data)
    }
    #endif
}
