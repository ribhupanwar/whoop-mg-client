import Foundation
import CryptoKit
import XCTest
@testable import Strap

final class FirmwareInstallCoordinatorTests: XCTestCase {
    private typealias Delivery = FirmwarePackageDelivery
    private typealias Plan = FirmwareGen5TransferPlan
    private let instant = Date(timeIntervalSince1970: 1_800_000_000)
    private let device = Delivery.Device(model: "test-MG", hardware: "test-board", firmware: "50.44.1.0")

    @MainActor
    private final class Transport: FirmwareInstallTransport {
        var current: FirmwareInstallLinkEvidence
        let lease = UUID()
        var acquired = false
        var commands: [Plan.Operation] = []
        var commitReplyLost = false
        var onSend: ((Plan.Operation) -> Void)?
        var allowClaim = true

        init(_ current: FirmwareInstallLinkEvidence) { self.current = current }
        func acquire(deviceID: String, device: Delivery.Device, targetVersion: String,
                     imageSHA256: String) -> UUID? {
            guard allowClaim, !acquired, deviceID == current.deviceID, device == current.device else { return nil }
            acquired = true
            return lease
        }
        func evidence(lease: UUID) -> FirmwareInstallLinkEvidence? {
            acquired && lease == self.lease ? current : nil
        }
        func release(lease: UUID) { if lease == self.lease { acquired = false } }
        func send(_ command: Plan.Command, lease: UUID) async -> FirmwareInstallReply? {
            guard acquired, lease == self.lease else { return nil }
            commands.append(command.operation)
            onSend?(command.operation)
            if command.operation == .commit && commitReplyLost { return nil }
            let body: Data
            switch command.operation {
            case .start, .load: body = Data([1, 0])
            case .verify: body = Data([1])
            case .commit: body = Data([1, 1])
            }
            return .init(correlated: true, final: true, status: 1, body: body)
        }
    }

    private func offer(_ bytes: Data) throws -> Delivery.AuthorizedOffer {
        let key = P256.Signing.PrivateKey()
        let manifest = Delivery.Manifest(schema: 1, model: device.model, hardware: device.hardware,
            fromVersion: device.firmware, toVersion: "50.45.1.0",
            imageURL: "https://firmware.example.test/image.bin", byteCount: bytes.count,
            sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
            expiresUnix: 1_800_003_600)
        let data = try JSONEncoder().encode(manifest)
        return try Delivery.authorize(manifestBytes: data, signatureDER: key.signature(for: data).derRepresentation,
            trust: .init(host: "firmware.example.test", signingKey: key.publicKey), device: device, now: instant)
    }

    private func evidence(battery: Int? = 80, observedAt: Date? = nil, id: String = "test-band",
                          version: String? = nil, generation: UUID = UUID()) -> FirmwareInstallLinkEvidence {
        .init(deviceID: id, device: .init(model: device.model, hardware: device.hardware,
            firmware: version ?? device.firmware), generation: generation, authenticated: true,
            identityObservedAt: instant, batteryPercent: battery, batteryObservedAt: observedAt ?? instant)
    }

    private func backup(id: String = "test-band", integrity: Bool = true) -> FirmwareInstallBackupEvidence {
        .init(deviceID: id, sourceVersion: device.firmware, archiveFrontierUnix: 1_799_999_990,
              verifiedAt: instant, archiveIntegrityVerified: integrity, coverageVerified: true)
    }

    private func temporaryJournalURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("firmware-install.json")
    }

    @MainActor
    func testConfirmedStageAndCommitJournalPrecedesSendAndRequiresRebootEvidence() async throws {
        let url = try temporaryJournalURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let journal = FirmwareInstallJournal(url: url)
        let transport = Transport(evidence())
        let bytes = Data(repeating: 7, count: 129)
        let signed = try offer(bytes)
        let coordinator = FirmwareInstallCoordinator(journal: journal, transport: transport, now: { self.instant },
            download: { try Delivery.verify(bytes, offer: $0, now: self.instant) })
        let prepared = await coordinator.prepare(offer: signed, deviceID: "test-band")
        XCTAssertTrue(prepared)
        let unconfirmed = await coordinator.stage(backup: backup(), confirmed: false)
        XCTAssertFalse(unconfirmed)
        XCTAssertTrue(transport.commands.isEmpty)
        let staged = await coordinator.stage(backup: backup(), confirmed: true)
        XCTAssertTrue(staged)
        XCTAssertEqual(transport.commands, [.start, .load, .load, .verify])
        XCTAssertEqual(coordinator.phase, .staged)
        XCTAssertTrue(transport.acquired)
        transport.onSend = { operation in
            if operation == .commit {
                XCTAssertEqual((try? journal.load())?.state, .commitOutcomeUnknown)
            }
        }
        let refused = await coordinator.commit(confirmed: false)
        XCTAssertFalse(refused)
        let accepted = await coordinator.commit(confirmed: true)
        XCTAssertTrue(accepted)
        XCTAssertEqual(coordinator.phase, .awaitingBoot)
        XCTAssertFalse(transport.acquired)
        XCTAssertEqual(try journal.load()?.state, .awaitingBoot)
        let wrong = FirmwarePostUpdateEvidence(link: evidence(id: "wrong", version: "50.45.1.0"),
            completedAt: instant, newestDurableRecordUnix: 1_800_000_000,
            newDurableRecords: 1, archiveIntegrityVerified: true)
        XCTAssertFalse(coordinator.verifyAfterRestart(wrong))
        let valid = FirmwarePostUpdateEvidence(link: evidence(version: "50.45.1.0"),
            completedAt: instant, newestDurableRecordUnix: 1_800_000_000,
            newDurableRecords: 1, archiveIntegrityVerified: true)
        XCTAssertTrue(coordinator.verifyAfterRestart(valid))
        XCTAssertEqual(try journal.load()?.state, .verified)
    }

    @MainActor
    func testUnknownCommitSurvivesRelaunchAndNeverRetries() async throws {
        let url = try temporaryJournalURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let journal = FirmwareInstallJournal(url: url)
        let transport = Transport(evidence())
        let bytes = Data([1, 2, 3])
        let signed = try offer(bytes)
        let loader: FirmwareInstallCoordinator.Downloader = { try Delivery.verify(bytes, offer: $0, now: self.instant) }
        let c = FirmwareInstallCoordinator(journal: journal, transport: transport, now: { self.instant }, download: loader)
        let prepared = await c.prepare(offer: signed, deviceID: "test-band")
        XCTAssertTrue(prepared)
        let staged = await c.stage(backup: backup(), confirmed: true)
        XCTAssertTrue(staged)
        transport.commitReplyLost = true
        let committed = await c.commit(confirmed: true)
        XCTAssertFalse(committed)
        XCTAssertEqual(c.phase, .needsRecovery)
        XCTAssertEqual(try journal.load()?.state, .commitOutcomeUnknown)
        let reopened = FirmwareInstallCoordinator(journal: FirmwareInstallJournal(url: url),
            transport: transport, now: { self.instant }, download: loader)
        XCTAssertEqual(reopened.phase, .needsRecovery)
        let retry = await reopened.prepare(offer: signed, deviceID: "test-band")
        XCTAssertFalse(retry)
        let repeatedCommit = await reopened.commit(confirmed: true)
        XCTAssertFalse(repeatedCommit)
        XCTAssertEqual(transport.commands.filter { $0 == .commit }.count, 1)
    }

    @MainActor
    func testStaleBatteryBadBackupAndCorruptJournalFailBeforeWrite() async throws {
        let url = try temporaryJournalURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let journal = FirmwareInstallJournal(url: url)
        let transport = Transport(evidence(observedAt: instant.addingTimeInterval(-301)))
        let bytes = Data([1, 2, 3])
        let signed = try offer(bytes)
        let loader: FirmwareInstallCoordinator.Downloader = { try Delivery.verify(bytes, offer: $0, now: self.instant) }
        let c = FirmwareInstallCoordinator(journal: journal, transport: transport, now: { self.instant }, download: loader)
        let prepared = await c.prepare(offer: signed, deviceID: "test-band")
        XCTAssertTrue(prepared)
        let badBackup = await c.stage(backup: backup(integrity: false), confirmed: true)
        XCTAssertFalse(badBackup)
        let staleBattery = await c.stage(backup: backup(), confirmed: true)
        XCTAssertFalse(staleBattery)
        XCTAssertTrue(transport.commands.isEmpty)
        XCTAssertFalse(transport.acquired)
        try Data("corrupt".utf8).write(to: url)
        let reopened = FirmwareInstallCoordinator(journal: journal, transport: transport,
            now: { self.instant }, download: loader)
        XCTAssertEqual(reopened.phase, .needsRecovery)
        let attempted = await reopened.prepare(offer: signed, deviceID: "test-band")
        XCTAssertFalse(attempted)
        XCTAssertTrue(transport.commands.isEmpty)
    }
}
