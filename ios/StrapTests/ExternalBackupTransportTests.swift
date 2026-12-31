import XCTest
@testable import Strap

final class ExternalBackupTransportTests: XCTestCase {
    private typealias Transport = ExternalBackupTransport
    private let snapshot = Date(timeIntervalSince1970: 1_700_000_000)
    private let handoff = Date(timeIntervalSince1970: 1_700_000_100)

    private func withFixture(_ body: (URL, Transport.Identity) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("files-handoff-test-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let zip = root.appendingPathComponent("verified.zip")
        // Synthetic bytes; this exercises transport identity, not ZIP semantics.
        try Data((0..<800_013).map { UInt8(truncatingIfNeeded: $0) }).write(to: zip)
        try body(zip, Transport.identity(of: zip))
    }

    func testExactSourceHandoffReceiptAndRelaunchNoDestinationClaim() throws {
        try withFixture { zip, expected in
            let request = try Transport.prepare(zip, expected: expected, snapshotCreatedAt: snapshot)
            var gate = Transport.Gate()
            XCTAssertTrue(gate.begin(request))
            let owned = try XCTUnwrap(gate.take(request.id))
            XCTAssertNil(gate.take(request.id), "Duplicate picker callback")
            let receipt = try XCTUnwrap(Transport.receipt(for: owned, outcome: .handedOff, callbackAt: handoff))
            XCTAssertEqual(receipt.archive, expected)
            XCTAssertEqual(receipt.snapshotCreatedAt, snapshot)
            XCTAssertEqual(receipt.handedOffAt, handoff)
            XCTAssertEqual(receipt.requestID, request.id)
            let suite = "FilesHandoffTest-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            XCTAssertTrue(try Transport.record(receipt, defaults: defaults))
            XCTAssertFalse(try Transport.record(receipt, defaults: defaults))
            let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertEqual(Transport.lastReceipt(defaults: reopened), receipt)
            let encoded = try XCTUnwrap(reopened.data(forKey: Transport.receiptKey))
            let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertEqual(Set(keys.keys), Set(["version", "requestID", "archive", "snapshotCreatedAt", "handedOffAt"]))
            XCTAssertEqual(try Transport.identity(of: zip), expected)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: zip.deletingLastPathComponent().path), ["verified.zip"])
        }
    }

    func testCancelDismissAndStaleCallbackCannotConsumeNextRequest() throws {
        try withFixture { zip, expected in
            let a = try Transport.prepare(zip, expected: expected, snapshotCreatedAt: snapshot)
            let b = try Transport.prepare(zip, expected: expected, snapshotCreatedAt: snapshot)
            var gate = Transport.Gate()
            XCTAssertTrue(gate.begin(a))
            XCTAssertFalse(gate.begin(b))
            XCTAssertNil(gate.take(b.id))
            let cancelled = try XCTUnwrap(gate.take(a.id))
            XCTAssertNil(try Transport.receipt(for: cancelled, outcome: .cancelled, callbackAt: handoff))
            XCTAssertTrue(gate.begin(b))
            XCTAssertNil(gate.take(a.id))
            XCTAssertEqual(gate.active, b)
            XCTAssertNotNil(gate.take(b.id))
            XCTAssertNil(gate.take(b.id))
            let progress = Progress(totalUnitCount: 0)
            progress.cancel()
            XCTAssertThrowsError(try Transport.prepare(zip, expected: expected,
                snapshotCreatedAt: snapshot, cancellation: progress))
            XCTAssertThrowsError(try Transport.receipt(for: b, outcome: .handedOff, callbackAt: handoff, cancellation: progress))
            XCTAssertEqual(try Transport.identity(of: zip), expected)
        }
    }

    func testPickerDismantleIsBoundToOriginalPresentation() throws {
        try withFixture { zip, expected in
            let first = try Transport.prepare(zip, expected: expected, snapshotCreatedAt: snapshot)
            let later = try Transport.prepare(zip, expected: expected, snapshotCreatedAt: snapshot)
            var firstPicker = Transport.PickerLifecycle(requestID: first.id)
            var laterPicker = Transport.PickerLifecycle(requestID: later.id)
            var gate = Transport.Gate()
            XCTAssertTrue(gate.begin(first))
            let completed = try XCTUnwrap(firstPicker.finish(.handedOff, callbackAt: handoff))
            XCTAssertEqual(completed.requestID, first.id)
            XCTAssertEqual(completed.callbackAt, handoff)
            let firstOwned = try XCTUnwrap(gate.take(completed.requestID))
            let afterReverification = try XCTUnwrap(Transport.receipt(for: firstOwned,
                outcome: completed.outcome, callbackAt: completed.callbackAt))
            XCTAssertEqual(afterReverification.handedOffAt, handoff)
            XCTAssertEqual(firstOwned, first)
            XCTAssertTrue(gate.begin(later))
            // The prior view's dismantle may run well after the delegate.
            XCTAssertNil(firstPicker.finish(.cancelled))
            XCTAssertNil(gate.take(completed.requestID))
            XCTAssertEqual(gate.active, later)
            // Dismissal before the delegate consumes only the later request.
            let dismissed = try XCTUnwrap(laterPicker.finish(.cancelled))
            XCTAssertEqual(dismissed.requestID, later.id)
            let owned = try XCTUnwrap(gate.take(dismissed.requestID))
            XCTAssertNil(try Transport.receipt(for: owned, outcome: dismissed.outcome, callbackAt: dismissed.callbackAt))
            XCTAssertNil(laterPicker.finish(.handedOff))
            XCTAssertNil(gate.active)
        }
    }

    func testMissingOrSameSizeChangedZIPCannotMintHandoffReceipt() throws {
        try withFixture { zip, expected in
            let request = try Transport.prepare(zip, expected: expected, snapshotCreatedAt: snapshot)
            let handle = try FileHandle(forWritingTo: zip)
            try handle.seek(toOffset: 512_001)
            try handle.write(contentsOf: Data([0xff]))
            try handle.close()
            XCTAssertThrowsError(try Transport.prepare(zip, expected: expected, snapshotCreatedAt: snapshot))
            XCTAssertThrowsError(try Transport.receipt(for: request, outcome: .handedOff, callbackAt: handoff))
            try FileManager.default.removeItem(at: zip) // synthetic fixture only
            XCTAssertThrowsError(try Transport.receipt(for: request, outcome: .handedOff, callbackAt: handoff))
            // Cancellation never dereferences the source or invents a receipt.
            XCTAssertNil(try Transport.receipt(for: request, outcome: .cancelled, callbackAt: handoff))
        }
    }

    func testWrongSourceAndSymlinkRefused() throws {
        try withFixture { zip, expected in
            XCTAssertThrowsError(try Transport.prepare(zip,
                expected: .init(bytes: expected.bytes, sha256: String(repeating: "0", count: 64)),
                snapshotCreatedAt: snapshot))
            let alias = zip.deletingLastPathComponent().appendingPathComponent("alias.zip")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: zip)
            XCTAssertThrowsError(try Transport.identity(of: alias))
            XCTAssertThrowsError(try Transport.prepare(alias, expected: expected, snapshotCreatedAt: snapshot))
            let nonZIP = zip.deletingLastPathComponent().appendingPathComponent("not-an-archive.json")
            try FileManager.default.copyItem(at: zip, to: nonZIP)
            XCTAssertThrowsError(try Transport.identity(of: nonZIP))
            XCTAssertEqual(try Transport.identity(of: zip), expected)
        }
    }

    func testMalformedOrOlderLocalReceiptDoesNotReplaceLastHandoff() throws {
        try withFixture { zip, expected in
            let requested = try Transport.prepare(zip, expected: expected, snapshotCreatedAt: snapshot)
            let receipt = try XCTUnwrap(Transport.receipt(for: requested, outcome: .handedOff, callbackAt: handoff))
            let suite = "FilesHandoffReceipt-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            XCTAssertTrue(try Transport.record(receipt, defaults: defaults))
            let invalid = Transport.Receipt(version: 2, requestID: UUID(), archive: receipt.archive,
                snapshotCreatedAt: snapshot, handedOffAt: handoff)
            XCTAssertFalse(try Transport.record(invalid, defaults: defaults))
            let older = Transport.Receipt(version: 1, requestID: UUID(), archive: receipt.archive,
                snapshotCreatedAt: snapshot, handedOffAt: handoff.addingTimeInterval(-1))
            XCTAssertFalse(try Transport.record(older, defaults: defaults))
            XCTAssertEqual(Transport.lastReceipt(defaults: defaults), receipt)
            defaults.set(try JSONEncoder().encode(invalid), forKey: Transport.receiptKey)
            XCTAssertNil(Transport.lastReceipt(defaults: defaults))
            defaults.set(Data(repeating: 0, count: 4097), forKey: Transport.receiptKey)
            XCTAssertNil(Transport.lastReceipt(defaults: defaults))
        }
    }
}

extension ExternalBackupTransportTests {
    /// App-target integration: a real portable SQLite backup remains intact
    /// after a synthetic system handoff callback; normal restore still works.
    func testPreparedPortableHandoffRetainsSavedPreparationAndRestoreRows() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("external-portable-" + UUID().uuidString)
        let support = root.appendingPathComponent("support")
        let documents = root.appendingPathComponent("docs")
        for folder in [support, documents] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }
        let suite = "ExternalPortable-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("[]".utf8), forKey: BandMetricsStorage.daysKey)
        let db = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        let row = V18Sample(header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: 100, unix: 100, subsecQ15: 0),
            heartRate: 63, rrIntervalsMS: [943, 951], dynamicAccelG: 0.02,
            gravityXG: nil, gravityYG: nil, gravityZG: nil, stepCounter: 12, stepCadence: nil,
            activityClass: nil, skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: nil, cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
        try db.commit([row])
        let proof = try BackupCaptureVerification.prepare(directory: nil, database: db, registry: [:])
        let prepared = try PortableChunkedBackup.start(support: support, documents: documents,
            backupProof: proof, defaults: defaults, destinationDirectory: root)
        let pending = PortableChunkedBackup.pendingStatus(support: support)
        guard case .ready(let date, _) = pending else { return XCTFail("Expected saved preparation") }
        XCTAssertEqual(prepared.snapshotCreatedAt, date)
        let request = try Transport.prepare(prepared.url, expected: prepared.verifiedArchiveIdentity,
            snapshotCreatedAt: prepared.snapshotCreatedAt)
        let receipt = try XCTUnwrap(Transport.receipt(for: request, outcome: .handedOff, callbackAt: Date()))
        XCTAssertEqual(receipt.snapshotCreatedAt, date)
        XCTAssertEqual(try Transport.identity(of: prepared.url), prepared.verifiedArchiveIdentity)
        XCTAssertEqual(PortableChunkedBackup.pendingStatus(support: support), pending)
        let preview = try StrapBackup.inspect(prepared.url)
        defer { StrapBackup.discard(preview) }
        XCTAssertEqual(preview.manifest.createdAt, prepared.snapshotCreatedAt)
        XCTAssertEqual(preview.manifest.database?.rows, 1)
        let restored = try HistoryDatabase(url: preview.folder.appendingPathComponent("history.sqlite"), readOnly: true)
        XCTAssertEqual(try restored.samples(from: 0, through: 1000).map(\.unix), [100])
        XCTAssertEqual(try db.samples(from: 0, through: 1000).map(\.unix), [100])
    }

    func testFinishPackageAutoMultipartExportVerifyAndRestoreRoundTrip() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mp-e2e-" + UUID().uuidString, isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let documents = root.appendingPathComponent("documents", isDirectory: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let suite = "mp-e2e-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("[]".utf8), forKey: BandMetricsStorage.daysKey)
        let db = try HistoryDatabase(url: support.appendingPathComponent("strap-history-v18.sqlite"))
        let row = V18Sample(header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: 2, unix: 200, subsecQ15: 0),
            heartRate: 61, rrIntervalsMS: [980], dynamicAccelG: 0.01,
            gravityXG: nil, gravityYG: nil, gravityZG: nil, stepCounter: 5, stepCadence: nil,
            activityClass: nil, skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: nil, cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
        try db.commit([row])
        let proof = try BackupCaptureVerification.prepare(directory: nil, database: db, registry: [:])
        // Create the saved pending preparation via normal start()
        _ = try PortableChunkedBackup.start(support: support, documents: documents,
            backupProof: proof, defaults: defaults, destinationDirectory: root)
        let pendingRoot = support.appendingPathComponent("portable-backup-pending", isDirectory: true)

        // Drive finish() -> packageAuto() -> PreparedExport(isMultipart: true)
        let prepared = try PortableChunkedBackup.finish(
            root: pendingRoot,
            cancellation: nil,
            destinationDirectory: root,
            maxSingleZIPEntries: 1,
            maxPartBytes: 1024 * 1024,
            maxPartEntries: 2
        )
        XCTAssertTrue(prepared.isMultipart)
        XCTAssertGreaterThanOrEqual(prepared.partCount, 2)
        // Single-ZIP identity check must still reject multipart directories
        XCTAssertThrowsError(try Transport.identity(of: prepared.url))
        let mpRequest = try Transport.prepareMultipart(prepared.url, expected: prepared.verifiedArchiveIdentity,
            snapshotCreatedAt: prepared.snapshotCreatedAt)
        XCTAssertTrue(mpRequest.isMultipart)
        let mpReceipt = try XCTUnwrap(Transport.receipt(for: mpRequest, outcome: .handedOff, callbackAt: Date()))
        XCTAssertEqual(mpReceipt.snapshotCreatedAt, prepared.snapshotCreatedAt)

        // Full inspect -> restore -> HistoryDatabase parity
        let preview = try StrapBackup.inspect(prepared.url)
        defer { StrapBackup.discard(preview) }
        XCTAssertEqual(preview.manifest.createdAt, prepared.snapshotCreatedAt)
        XCTAssertEqual(preview.manifest.database?.rows, 1)
        let restored = try HistoryDatabase(url: preview.folder.appendingPathComponent("history.sqlite"), readOnly: true)
        XCTAssertEqual(try restored.samples(from: 0, through: 1000).map(\.unix), [200])

        // Deleting a part must fail multipartIdentity verification immediately
        let part1 = prepared.url.appendingPathComponent("part_0001.zip")
        try fm.removeItem(at: part1)
        XCTAssertThrowsError(try Transport.multipartIdentity(of: prepared.url))
    }
}
