import Foundation
import XCTest
import CryptoKit
@testable import Strap

final class InMemoryBackupKeyStore: BackupKeyStoring {
    var key: Data?
    var failSave = false
    func masterKey() throws -> Data? { key }
    func save(_ key: Data) throws {
        if failSave { throw ChunkedBackupRepository.Failure(message: "save failed") }
        self.key = key
    }
    func delete() throws { key = nil }
}

final class BackupEncryptionTests: XCTestCase {
    private var base: URL!
    private var source: URL!
    private var repository: ChunkedBackupRepository!
    private var keys: BackupKeys!
    private let day: TimeInterval = 86_400
    private let size = ChunkedBackupRepository.chunkSize

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("enc-" + UUID().uuidString)
        source = base.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        repository = ChunkedBackupRepository(root: base.appendingPathComponent("repository"))
        repository.reserveBytes = 0
        keys = try BackupKeys(master: BackupCrypto.random(32))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    // MARK: Helpers

    private func bytes(_ count: Int, seed: UInt64) -> Data {
        var state = seed &* 0x9E3779B97F4A7C15 &+ 1
        var output = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            output[i] = UInt8(truncatingIfNeeded: state)
        }
        return Data(output)
    }
    private func put(_ name: String, _ data: Data) throws {
        try data.write(to: source.appendingPathComponent(name))
    }
    @discardableResult
    private func commit(_ names: [String], _ repo: ChunkedBackupRepository? = nil, at time: TimeInterval = 0,
                        cancelled: () -> Bool = { false }) throws
        -> (snapshot: ChunkedBackupRepository.Snapshot, statistics: ChunkedBackupRepository.Statistics) {
        try (repo ?? repository).commit(folder: source, files: names.map { .init(path: $0, expectedSHA256: nil) },
                                        now: Date(timeIntervalSince1970: 1_000_000 + time), cancelled: cancelled)
    }
    private func restored(_ repo: ChunkedBackupRepository, _ id: String, _ name: String) throws -> Data {
        let out = base.appendingPathComponent("out-" + UUID().uuidString)
        try repo.materialize(id, to: out)
        return try Data(contentsOf: out.appendingPathComponent(name))
    }
    private func chunkFiles(_ repo: ChunkedBackupRepository? = nil) -> [URL] {
        let all = FileManager.default.enumerator(at: (repo ?? repository).root.appendingPathComponent("chunks"),
                                                 includingPropertiesForKeys: nil)
        return ((all?.allObjects as? [URL]) ?? []).filter { $0.lastPathComponent.count == 64 }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    private func manifest(_ id: String, _ repo: ChunkedBackupRepository? = nil) -> URL {
        (repo ?? repository).root.appendingPathComponent("snapshots/" + id + ".json")
    }
    private func encrypted() -> ChunkedBackupRepository {
        var copy = repository!
        copy.keys = keys
        return copy
    }
    private func allRepositoryBytes(_ repo: ChunkedBackupRepository) throws -> Data {
        var all = Data()
        for case let url as URL in FileManager.default.enumerator(at: repo.root, includingPropertiesForKeys: [.isRegularFileKey])! {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { all.append(try Data(contentsOf: url)) }
        }
        return all
    }
    private func assertThrowsKeyRequired(_ expression: @autoclosure () throws -> Any,
                                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) {
            XCTAssertTrue($0 is BackupKeyRequired, "\($0)", file: file, line: line)
        }
    }

    // MARK: Round trip, confidentiality, dedup, nonces

    func testEncryptedRoundTripIncludingEmptyAndBoundarySizes() throws {
        let repo = encrypted()
        let cases = ["empty": Data(), "exact": bytes(size, seed: 1), "over": bytes(size * 2 + 7, seed: 2),
                     "zeros": Data(count: size * 3)]
        for (name, data) in cases { try put(name, data) }
        let snapshot = try commit(Array(cases.keys), repo).snapshot
        XCTAssertEqual(snapshot.version, 2)
        try repo.verify(snapshot.id)
        for (name, data) in cases { XCTAssertEqual(try restored(repo, snapshot.id, name), data, name) }
    }

    func testNothingReadableIsStoredOnDisk() throws {
        let secret = bytes(4_000, seed: 9)
        try put("private-heart-rate-log.bin", secret)
        let probe = secret[1_000..<1_032]
        // Sanity: the unencrypted format does expose both content and file name.
        _ = try commit(["private-heart-rate-log.bin"], repository)
        let plain = try allRepositoryBytes(repository)
        XCTAssertNotNil(plain.range(of: probe))
        XCTAssertNotNil(plain.range(of: Data("private-heart-rate-log.bin".utf8)))
        try FileManager.default.removeItem(at: repository.root)
        let repo = encrypted()
        _ = try commit(["private-heart-rate-log.bin"], repo)
        let sealed = try allRepositoryBytes(repo)
        XCTAssertNil(sealed.range(of: probe))
        XCTAssertNil(sealed.range(of: Data("private-heart-rate-log.bin".utf8)))
    }

    func testDeduplicationStillWorksWithoutRepeatingNonces() throws {
        let repo = encrypted()
        let shared = bytes(size, seed: 11)
        try put("a", shared + bytes(size, seed: 12))
        try put("b", shared + bytes(size, seed: 13))
        let first = try commit(["a", "b"], repo)
        XCTAssertEqual(first.statistics.newChunks, 3, "identical plaintext chunk is stored once")
        XCTAssertEqual(first.statistics.reusedChunks, 1)
        let before = try chunkFiles(repo).map { try Data(contentsOf: $0) }
        let second = try commit(["a", "b"], repo, at: day)
        XCTAssertEqual(second.statistics.newChunks, 0)
        XCTAssertEqual(second.statistics.writtenBytes, 0)
        // Reuse never rewrites (and so never re-encrypts) an existing record.
        XCTAssertEqual(try chunkFiles(repo).map { try Data(contentsOf: $0) }, before)
        // Every record carries its own random nonce.
        let nonces = try chunkFiles(repo).map { try Data(contentsOf: $0)[1..<13] }
        XCTAssertEqual(Set(nonces).count, nonces.count)
    }

    func testSamePlaintextUnderSameKeyGetsFreshNonceInAnotherRepository() throws {
        try put("a", bytes(1_000, seed: 14))
        let one = encrypted()
        _ = try commit(["a"], one)
        var two = ChunkedBackupRepository(root: base.appendingPathComponent("repository-two"))
        two.reserveBytes = 0
        two.keys = keys
        _ = try commit(["a"], two)
        let a = try Data(contentsOf: XCTUnwrap(chunkFiles(one).first))
        let b = try Data(contentsOf: XCTUnwrap(chunkFiles(two).first))
        XCTAssertEqual(chunkFiles(one).first?.lastPathComponent, chunkFiles(two).first?.lastPathComponent)
        XCTAssertNotEqual(a[1..<13], b[1..<13], "nonce differs")
        XCTAssertNotEqual(a, b)
    }

    func testChunkNamesAreKeyedSoPlainSHA256DoesNotConfirmContent() throws {
        let repo = encrypted()
        let data = bytes(2_000, seed: 15)
        try put("a", data)
        _ = try commit(["a"], repo)
        let plainName = BackupCrypto.hex(Array(SHA256Probe.digest(data)))
        XCTAssertFalse(chunkFiles(repo).contains { $0.lastPathComponent == plainName })
        XCTAssertEqual(chunkFiles(repo).first?.lastPathComponent, BackupCrypto.chunkName(data, keys: keys))
    }

    // MARK: Wrong keys, missing keys, corruption, tampering

    func testWrongKeyCannotOpenSnapshotOrChunks() throws {
        let repo = encrypted()
        try put("a", bytes(5_000, seed: 16))
        let id = try commit(["a"], repo).snapshot.id
        var wrong = repo
        wrong.keys = try BackupKeys(master: BackupCrypto.random(32))
        XCTAssertThrowsError(try wrong.verify(id))
        XCTAssertThrowsError(try restored(wrong, id, "a"))
        XCTAssertThrowsError(try wrong.snapshots())
        XCTAssertEqual(try restored(repo, id, "a"), try Data(contentsOf: source.appendingPathComponent("a")))
    }

    func testMissingKeyReportsKeyRequiredAndNeverFallsBackToPlaintext() throws {
        let repo = encrypted()
        try put("a", bytes(5_000, seed: 17))
        let id = try commit(["a"], repo).snapshot.id
        var none = repo
        none.keys = nil
        assertThrowsKeyRequired(try none.verify(id))
        assertThrowsKeyRequired(try none.snapshots())
    }

    func testCorruptedAndTruncatedChunksAreDetectedAndRepairedByNextBackup() throws {
        let repo = encrypted()
        try put("a", bytes(size + 100, seed: 18))
        let id = try commit(["a"], repo).snapshot.id
        for victim in chunkFiles(repo) {
            let original = try Data(contentsOf: victim)
            for index in [0, 5, original.count / 2, original.count - 1] {   // codec, nonce, body, tag
                var damaged = original; damaged[index] ^= 0x01
                try damaged.write(to: victim)
                XCTAssertThrowsError(try repo.verify(id), "byte \(index)")
            }
            try original.prefix(original.count - 3).write(to: victim)
            XCTAssertThrowsError(try repo.verify(id), "truncated")
            try Data().write(to: victim)
            XCTAssertThrowsError(try repo.verify(id), "empty")
            try original.write(to: victim)
        }
        XCTAssertNoThrow(try repo.verify(id))
        // A damaged chunk is rewritten from the source by the next backup.
        let victim = try XCTUnwrap(chunkFiles(repo).first)
        try Data([2, 0, 0]).write(to: victim)
        let next = try commit(["a"], repo, at: day)
        XCTAssertEqual(next.statistics.newChunks, 1)
        XCTAssertNoThrow(try repo.verify(next.snapshot.id))
    }

    func testChunkSwappedUnderAnotherNameIsRejected() throws {
        let repo = encrypted()
        try put("a", bytes(size * 2, seed: 19))
        let id = try commit(["a"], repo).snapshot.id
        let files = chunkFiles(repo)
        XCTAssertEqual(files.count, 2)
        let first = try Data(contentsOf: files[0]), second = try Data(contentsOf: files[1])
        try second.write(to: files[0]); try first.write(to: files[1])
        XCTAssertThrowsError(try repo.verify(id))
    }

    func testPlainRecordCannotBeSubstitutedForEncryptedChunk() throws {
        let repo = encrypted()
        let data = bytes(3_000, seed: 20)
        try put("a", data)
        let id = try commit(["a"], repo).snapshot.id
        try (Data([0]) + data).write(to: XCTUnwrap(chunkFiles(repo).first))
        XCTAssertThrowsError(try repo.verify(id))
    }

    func testTamperedManifestIsRejected() throws {
        let repo = encrypted()
        try put("a", bytes(3_000, seed: 21))
        try put("b", bytes(3_000, seed: 22))
        let a = try commit(["a"], repo).snapshot.id
        let b = try commit(["a", "b"], repo, at: day).snapshot.id
        let url = manifest(a, repo)
        let original = try Data(contentsOf: url)
        let envelope = try JSONDecoder().decode(BackupCrypto.SealedManifest.self, from: original)

        // Flipped ciphertext, nonce and tag bytes.
        for index in [0, 20, envelope.sealed.count - 1] {
            var sealed = envelope.sealed; sealed[index] ^= 0x01
            try JSONEncoder().encode(BackupCrypto.SealedManifest(version: 2, id: envelope.id, keyID: envelope.keyID, sealed: sealed))
                .write(to: url)
            XCTAssertThrowsError(try repo.verify(a), "byte \(index)")
        }
        // A different key id is reported as a key mismatch, not accepted.
        try JSONEncoder().encode(BackupCrypto.SealedManifest(version: 2, id: envelope.id, keyID: "0000000000000000", sealed: envelope.sealed))
            .write(to: url)
        XCTAssertThrowsError(try repo.verify(a))
        // Relabelling the id breaks authentication (id is associated data).
        try JSONEncoder().encode(BackupCrypto.SealedManifest(version: 2, id: b, keyID: envelope.keyID, sealed: envelope.sealed))
            .write(to: url)
        XCTAssertThrowsError(try repo.verify(a))
        // Replaying one snapshot's manifest as another is rejected.
        try Data(contentsOf: manifest(b, repo)).write(to: url)
        XCTAssertThrowsError(try repo.verify(a))
        // Truncated and garbage manifests.
        try original.prefix(original.count / 2).write(to: url)
        XCTAssertThrowsError(try repo.verify(a))
        try original.write(to: url)
        XCTAssertNoThrow(try repo.verify(a))
        XCTAssertNoThrow(try repo.verify(b))
    }

    func testUnauthenticatedManifestsCanBeRefusedOnceEncryptionIsAdopted() throws {
        try put("a", bytes(3_000, seed: 23))
        let legacy = try commit(["a"], repository).snapshot.id
        var strict = encrypted()
        XCTAssertNoThrow(try strict.verify(legacy), "legacy stays readable by default")
        strict.requireAuthenticatedManifests = true
        XCTAssertThrowsError(try strict.verify(legacy))
    }

    // MARK: Backward compatibility

    func testLegacyBackupsStayReadableAndCoexistWithEncryptedOnes() throws {
        let data = bytes(size + 500, seed: 24)
        try put("a", data)
        let legacy = try commit(["a"], repository).snapshot.id            // unencrypted, version 1
        let repo = encrypted()
        let sealed = try commit(["a"], repo, at: day)                      // encrypted, version 2
        XCTAssertEqual(sealed.snapshot.version, 2)
        XCTAssertEqual(sealed.statistics.reusedChunks, 0, "plain and keyed chunk names never collide")
        XCTAssertEqual(try restored(repo, legacy, "a"), data)
        XCTAssertEqual(try restored(repo, sealed.snapshot.id, "a"), data)
        // Without a key the legacy snapshot still restores; the encrypted one asks for the key.
        XCTAssertEqual(try restored(repository, legacy, "a"), data)
        assertThrowsKeyRequired(try repository.verify(sealed.snapshot.id))
        XCTAssertEqual(try repo.snapshots().map(\.version), [2, 1])
    }

    /// A snapshot laid out by hand exactly as the pre-encryption store wrote it
    /// (version 1 manifest, SHA-256 chunk name, codec byte 0), independent of the
    /// current writer, so a change to the writer cannot silently change the contract.
    func testHandWrittenLegacySnapshotRestoresAndSurvivesRetentionOfAnEncryptedRepository() throws {
        let data = bytes(1_234, seed: 50)
        let digest = BackupCrypto.hex(SHA256Probe.digest(data))
        let chunkDirectory = repository.root.appendingPathComponent("chunks/" + String(digest.prefix(2)))
        let snapshotDirectory = repository.root.appendingPathComponent("snapshots")
        try FileManager.default.createDirectory(at: chunkDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        try (Data([0]) + data).write(to: chunkDirectory.appendingPathComponent(digest))
        let id = "0000000001000-" + UUID().uuidString
        let manifestJSON = """
        {"version":1,"id":"\(id)","createdAt":0,"files":[{"path":"legacy.bin","bytes":\(data.count),"sha256":"\(digest)","chunks":["\(digest)"]}]}
        """
        try Data(manifestJSON.utf8).write(to: snapshotDirectory.appendingPathComponent(id + ".json"))

        XCTAssertNoThrow(try repository.verify(id))
        XCTAssertEqual(try restored(repository, id, "legacy.bin"), data)
        let repo = encrypted()
        XCTAssertEqual(try restored(repo, id, "legacy.bin"), data)
        // It is the only snapshot, so retention keeps it, and a newer encrypted one
        // beside it never makes its chunk look orphaned.
        try repo.prune(olderThan: .distantFuture)
        try put("a", bytes(2_000, seed: 51))
        _ = try commit(["a"], repo, at: day)
        try repo.cleanup()
        XCTAssertEqual(try restored(repo, id, "legacy.bin"), data)
    }

    func testEnabledEncryptionFailsClosedInsteadOfWritingPlaintext() throws {
        try put("a", bytes(3_000, seed: 25))
        let store = InMemoryBackupKeyStore()
        _ = try BackupEncryptionManager(store: store, recoveryWorkflowAvailable: true).enable(repository: repository)
        assertThrowsKeyRequired(try commit(["a"], repository))   // keys not attached
        XCTAssertTrue(chunkFiles().isEmpty)
    }

    // MARK: Key management and recovery

    func testRecoveryKeyRestoresAfterReinstallOnAFreshKeychain() throws {
        let store = InMemoryBackupKeyStore()
        let manager = BackupEncryptionManager(store: store, recoveryWorkflowAvailable: true)
        let recovery = try manager.enable(repository: repository)
        var repo = repository!
        repo.keys = try XCTUnwrap(manager.keys(repositoryRoot: repo.root))
        let data = bytes(size * 2 + 3, seed: 26)
        try put("a", data)
        let id = try commit(["a"], repo).snapshot.id

        // Reinstall / new iPhone: empty Keychain, repository folder and recovery key survive.
        let fresh = InMemoryBackupKeyStore()
        let freshManager = BackupEncryptionManager(store: fresh, recoveryWorkflowAvailable: true)
        XCTAssertNil(try freshManager.keys(repositoryRoot: repo.root))
        let sloppy = recovery.lowercased().replacingOccurrences(of: "-", with: " ")
        let recovered = try freshManager.recover(repositoryRoot: repo.root, recoveryKey: sloppy)
        XCTAssertEqual(recovered.keyID, repo.keys?.keyID)
        XCTAssertNotNil(fresh.key, "recovered key is stored for unattended backups")
        var restoredRepo = repository!
        restoredRepo.keys = recovered
        XCTAssertEqual(try restored(restoredRepo, id, "a"), data)
        // And backups continue with the same key.
        XCTAssertNoThrow(try commit(["a"], restoredRepo, at: day))
    }

    func testWrongOrMistypedRecoveryKeyIsRejectedWithoutTouchingKeychain() throws {
        let manager = BackupEncryptionManager(store: InMemoryBackupKeyStore(), recoveryWorkflowAvailable: true)
        let recovery = try manager.enable(repository: repository)
        let fresh = InMemoryBackupKeyStore()
        let other = BackupEncryptionManager(store: fresh, recoveryWorkflowAvailable: true)
        // A well-formed key for some other repository.
        XCTAssertThrowsError(try other.recover(repositoryRoot: repository.root,
                                               recoveryKey: BackupRecoveryKey.generate().displayString))
        // A single mistyped character fails the built-in check.
        var chars = Array(recovery)
        let index = chars.firstIndex { $0 != "-" }!
        chars[index] = chars[index] == "A" ? "B" : "A"
        XCTAssertThrowsError(try other.recover(repositoryRoot: repository.root, recoveryKey: String(chars)))
        XCTAssertThrowsError(try other.recover(repositoryRoot: repository.root, recoveryKey: "ABCD-EFGH"))
        XCTAssertThrowsError(try other.recover(repositoryRoot: repository.root, recoveryKey: ""))
        XCTAssertNil(fresh.key)
    }

    func testRecoveryKeyFormatRoundTripAndKnownAnswer() throws {
        for _ in 0..<20 {
            let key = BackupRecoveryKey.generate()
            XCTAssertEqual(key.displayString.count, 58 + 14)
            XCTAssertEqual(try BackupRecoveryKey(parsing: key.displayString), key)
            XCTAssertEqual(try BackupRecoveryKey(parsing: key.displayString.lowercased()), key)
        }
        let known = BackupRecoveryKey(bytes: Data((0..<32).map(UInt8.init)))
        XCTAssertEqual(known.displayString, "000G-40R4-0M30-E209-185G-R38E-1W81-24GK-2GAH-C5RR-34D1-P70X-3RFK-61QF-XG")
    }

    func testEnableNeverReplacesAKeyThatBackupsDependOn() throws {
        let store = InMemoryBackupKeyStore()
        let manager = BackupEncryptionManager(store: store, recoveryWorkflowAvailable: true)
        _ = try manager.enable(repository: repository)
        XCTAssertThrowsError(try manager.enable(repository: repository), "already enabled")
        var repo = repository!
        repo.keys = try manager.keys(repositoryRoot: repo.root)
        try put("a", bytes(1_000, seed: 27))
        _ = try commit(["a"], repo)
        // Even if the Keychain entry is lost, encrypted snapshots forbid re-keying.
        store.key = nil
        XCTAssertThrowsError(try manager.enable(repository: repository))
    }

    func testEncryptionCannotBeActivatedUntilTheRecoveryWorkflowShips() throws {
        XCTAssertFalse(BackupEncryptionManager.recoveryWorkflowShipped)
        let store = InMemoryBackupKeyStore()
        let manager = BackupEncryptionManager(store: store)
        XCTAssertFalse(manager.recoveryWorkflowAvailable)
        XCTAssertThrowsError(try manager.enable(repository: repository))
        XCTAssertNil(store.key)
        XCTAssertFalse(manager.isEnabled(repositoryRoot: repository.root))
        // Backups stay in the unencrypted, backward-compatible format.
        try put("a", bytes(1_000, seed: 40))
        XCTAssertEqual(try commit(["a"]).snapshot.version, 1)
        // The daily backup path never creates keys or an envelope on its own.
        _ = DailyLocalBackup.repository(in: base.appendingPathComponent("daily"), keyStore: store)
        XCTAssertNil(store.key)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: BackupEncryptionManager.envelopeURL(base.appendingPathComponent("daily/repository")).path))
    }

    func testEnableRollsBackWhenKeychainCannotSave() throws {
        let store = InMemoryBackupKeyStore()
        store.failSave = true
        XCTAssertThrowsError(try BackupEncryptionManager(store: store, recoveryWorkflowAvailable: true).enable(repository: repository))
        XCTAssertFalse(BackupEncryptionManager(store: store, recoveryWorkflowAvailable: true).isEnabled(repositoryRoot: repository.root))
        XCTAssertNil(store.key)
    }

    func testStaleEnableWithNoEncryptedSnapshotsMayBeRepeated() throws {
        let store = InMemoryBackupKeyStore()
        let manager = BackupEncryptionManager(store: store, recoveryWorkflowAvailable: true)
        _ = try manager.enable(repository: repository)
        store.key = nil   // e.g. interrupted before the person recorded the recovery key
        XCTAssertNoThrow(try manager.enable(repository: repository))
        XCTAssertNotNil(try manager.keys(repositoryRoot: repository.root))
    }

    func testKeychainKeyBelongingToAnotherRepositoryIsIgnored() throws {
        let store = InMemoryBackupKeyStore()
        let manager = BackupEncryptionManager(store: store, recoveryWorkflowAvailable: true)
        _ = try manager.enable(repository: repository)
        store.key = BackupCrypto.random(32)
        XCTAssertNil(try manager.keys(repositoryRoot: repository.root))
    }

    // MARK: Retention, cleanup, interruption

    func testRetentionKeepsEverythingRetainedSnapshotsNeedAcrossGenerations() throws {
        let repo = encrypted()
        let shared = bytes(size, seed: 28)
        try put("a", shared + bytes(size, seed: 29))
        let legacy = try commit(["a"], repository, at: 0).snapshot.id              // old, plaintext
        let old = try commit(["a"], repo, at: 1).snapshot.id                       // old, encrypted
        try put("a", shared + bytes(size, seed: 30))
        let newest = try commit(["a"], repo, at: 10 * day).snapshot.id              // new, shares one chunk
        try repo.prune(olderThan: Date(timeIntervalSince1970: 1_000_000 + 5 * day))
        XCTAssertEqual(try repo.snapshots().map(\.id), [newest])
        XCTAssertNoThrow(try repo.verify(newest))
        XCTAssertEqual(try restored(repo, newest, "a"), try Data(contentsOf: source.appendingPathComponent("a")))
        XCTAssertThrowsError(try restored(repo, old, "a"))
        XCTAssertThrowsError(try restored(repo, legacy, "a"))
        XCTAssertEqual(chunkFiles(repo).count, 2, "only the newest snapshot's chunks remain")
    }

    func testRetentionAbortsBeforeDeletingAnythingWhenKeyIsUnavailable() throws {
        let repo = encrypted()
        try put("a", bytes(size, seed: 31))
        let old = try commit(["a"], repo, at: 0).snapshot.id
        try put("a", bytes(size, seed: 32))
        let newest = try commit(["a"], repo, at: 10 * day).snapshot.id
        let chunksBefore = chunkFiles(repo).map(\.lastPathComponent)
        var locked = repo
        locked.keys = nil
        assertThrowsKeyRequired(try locked.prune(olderThan: Date(timeIntervalSince1970: 1_000_000 + 5 * day)))
        assertThrowsKeyRequired(try locked.cleanup())
        var wrong = repo
        wrong.keys = try BackupKeys(master: BackupCrypto.random(32))
        XCTAssertThrowsError(try wrong.prune(olderThan: .distantFuture))
        XCTAssertEqual(chunkFiles(repo).map(\.lastPathComponent), chunksBefore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifest(old, repo).path))
        XCTAssertNoThrow(try repo.verify(old))
        XCTAssertNoThrow(try repo.verify(newest))
    }

    func testRetentionAndCleanupAbortWhenAnyManifestIsDamaged() throws {
        let repo = encrypted()
        try put("a", bytes(size, seed: 33))
        let old = try commit(["a"], repo, at: 0).snapshot.id
        try put("a", bytes(size, seed: 34))
        let newest = try commit(["a"], repo, at: 10 * day).snapshot.id
        let chunksBefore = chunkFiles(repo).count
        try Data("{".utf8).write(to: manifest(old, repo))
        XCTAssertThrowsError(try repo.prune(olderThan: .distantFuture))
        XCTAssertThrowsError(try repo.cleanup())
        XCTAssertEqual(chunkFiles(repo).count, chunksBefore)
        XCTAssertNoThrow(try repo.verify(newest))
    }

    func testInterruptedBackupLeavesPriorSnapshotsIntactAndCleanupRemovesOnlyOrphans() throws {
        let repo = encrypted()
        try put("a", bytes(size * 2, seed: 35))
        let first = try commit(["a"], repo).snapshot.id
        let referenced = chunkFiles(repo).map(\.lastPathComponent)
        try put("b", bytes(size * 4, seed: 36))
        var calls = 0
        XCTAssertThrowsError(try commit(["a", "b"], repo, at: day, cancelled: { calls += 1; return calls > 4 })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(try repo.snapshots().map(\.id), [first], "no manifest was published")
        XCTAssertGreaterThan(chunkFiles(repo).count, referenced.count, "interrupted run left orphan chunks")
        // Leftover artifacts of a crash mid-write, and a file that is not ours.
        let fanout = try XCTUnwrap(chunkFiles(repo).first).deletingLastPathComponent()
        try Data([1]).write(to: fanout.appendingPathComponent("0123.partial"))
        try Data([1]).write(to: repo.root.appendingPathComponent("snapshots/x.json.partial"))
        let stranger = repo.root.appendingPathComponent("chunks/README.txt")
        try Data("keep".utf8).write(to: stranger)
        try repo.cleanup()
        XCTAssertEqual(chunkFiles(repo).map(\.lastPathComponent).sorted(), referenced.sorted())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fanout.appendingPathComponent("0123.partial").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.root.appendingPathComponent("snapshots/x.json.partial").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stranger.path))
        XCTAssertNoThrow(try repo.verify(first))
        // The next backup succeeds and reuses what survived.
        XCTAssertEqual(try commit(["a"], repo, at: 2 * day).statistics.newChunks, 0)
    }

    func testInterruptedBackupArtifactsAreRemovedBeforeTheNextRun() throws {
        let directory = base.appendingPathComponent("daily-backups")
        let stale = directory.appendingPathComponent(".pending-" + UUID().uuidString)
        let keep = directory.appendingPathComponent("STRAP-backup-2026.zip")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try Data([1]).write(to: stale.appendingPathComponent("history.sqlite"))
        try Data([1]).write(to: keep)
        DailyLocalBackup.removeInterruptedStaging(in: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path), "legacy ZIPs are never touched")
    }
}

/// Independent SHA-256 for the keyed-name test, so it does not reuse repository code.
private enum SHA256Probe {
    static func digest(_ data: Data) -> [UInt8] {
        Array(CryptoKit.SHA256.hash(data: data))
    }
}
