import Foundation
import Darwin

/// One persistent, device-bound operation. A crash after the pre-commit
/// journal write cannot be interpreted as permission to send another commit.
/// No package URL, image bytes, credentials or private captures are stored.
struct FirmwareInstallReceipt: Codable, Equatable {
    enum State: String, Codable {
        case stagingOrInterrupted, commitOutcomeUnknown, awaitingBoot, verified
    }

    let operationID: UUID
    let deviceID: String
    let model: String
    let hardware: String
    let sourceVersion: String
    let targetVersion: String
    let sha256: String
    let initialLinkGeneration: UUID
    let backupFrontierUnix: Int
    let startedAt: Date
    var commitStartedAt: Date?
    var state: State
}

/// Supply a private, existing application-support directory. Read failures
/// (including a corrupt receipt) are not equivalent to a missing receipt.
/// Atomic replacement plus file/directory synchronization must succeed
/// before a commit command can be issued.
@MainActor
final class FirmwareInstallJournal {
    enum Failure: Error { case invalidReceipt, synchronizationFailed }
    private let url: URL
    private let maxBytes = 16 * 1024

    init(url: URL) { self.url = url }

    func load() throws -> FirmwareInstallReceipt? {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            let e = error as NSError
            if e.domain == NSCocoaErrorDomain &&
                (e.code == NSFileReadNoSuchFileError || e.code == NSFileNoSuchFileError) {
                return nil
            }
            throw error
        }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard !data.isEmpty, data.count <= maxBytes else { throw Failure.invalidReceipt }
        let receipt = try JSONDecoder().decode(FirmwareInstallReceipt.self, from: data)
        guard !receipt.deviceID.isEmpty, !receipt.model.isEmpty, !receipt.hardware.isEmpty,
              !receipt.sourceVersion.isEmpty, !receipt.targetVersion.isEmpty,
              receipt.sha256.utf8.count == 64, receipt.backupFrontierUnix > 0,
              receipt.state == .stagingOrInterrupted || receipt.commitStartedAt != nil
        else { throw Failure.invalidReceipt }
        return receipt
    }

    func save(_ receipt: FirmwareInstallReceipt) throws {
        let data = try JSONEncoder().encode(receipt)
        guard data.count <= maxBytes else { throw Failure.invalidReceipt }
        try data.write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        let parent = url.deletingLastPathComponent().path
        let descriptor = parent.withCString { Darwin.open($0, O_RDONLY) }
        guard descriptor >= 0 else { throw Failure.synchronizationFailed }
        defer { _ = Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw Failure.synchronizationFailed }
        guard try load() == receipt else { throw Failure.invalidReceipt }
    }
}

/// A future reviewed adapter must derive this evidence from the exact active
/// authenticated device, not cached settings. Generation changes invalidate
/// the staging lease; they are required for post-reboot verification.
struct FirmwareInstallLinkEvidence {
    let deviceID: String
    let device: FirmwarePackageDelivery.Device
    let generation: UUID
    let authenticated: Bool
    let identityObservedAt: Date
    let batteryPercent: Int?
    let batteryObservedAt: Date?

    func hasFreshIdentity(at now: Date) -> Bool {
        authenticated && !deviceID.isEmpty &&
            (0...60).contains(now.timeIntervalSince(identityObservedAt))
    }

    func hasSafeBattery(at now: Date) -> Bool {
        guard let batteryPercent, let batteryObservedAt else { return false }
        return (50...100).contains(batteryPercent) &&
            (0...300).contains(now.timeIntervalSince(batteryObservedAt))
    }
}

/// This receipt must originate from a verified on-disk backup and coverage
/// audit, never from a checkbox or a caller's cached last-sync timestamp.
struct FirmwareInstallBackupEvidence {
    let deviceID: String
    let sourceVersion: String
    let archiveFrontierUnix: Int
    let verifiedAt: Date
    let archiveIntegrityVerified: Bool
    let coverageVerified: Bool

    func qualifies(deviceID: String, sourceVersion: String, now: Date) -> Bool {
        self.deviceID == deviceID && self.sourceVersion == sourceVersion &&
            archiveIntegrityVerified && coverageVerified && archiveFrontierUnix > 0 &&
            Double(archiveFrontierUnix) <= now.timeIntervalSince1970 &&
            (0...900).contains(now.timeIntervalSince(verifiedAt))
    }
}

/// The gated BandLink adapter must acquire
/// exclusive ownership only for a manufacturer-authorized, physically
/// validated model/hardware/source/target combination; exclude history ACKs,
/// live leases and ordinary writes until release. Each send must be bounded
/// and return only its correlated final reply, never retry any operation.
@MainActor
protocol FirmwareInstallTransport: AnyObject {
    func acquire(deviceID: String, device: FirmwarePackageDelivery.Device,
                 targetVersion: String, imageSHA256: String) -> UUID?
    func evidence(lease: UUID) -> FirmwareInstallLinkEvidence?
    func send(_ command: FirmwareGen5TransferPlan.Command, lease: UUID) async -> FirmwareInstallReply?
    func release(lease: UUID)
}

struct FirmwareInstallReply {
    let correlated: Bool
    let final: Bool
    let status: UInt8
    let body: Data
}

struct FirmwarePostUpdateEvidence {
    let link: FirmwareInstallLinkEvidence
    let completedAt: Date
    let newestDurableRecordUnix: Int
    let newDurableRecords: Int
    let archiveIntegrityVerified: Bool
}

/// Production-oriented orchestration over an independently authorized offer
/// and a future verified transport. The current app deliberately supplies
/// neither a manufacturer provider nor an approved BLE target. These methods are not
/// wired to Device Settings and cannot flash the current production band.
/// The default downloader is the existing bounded, signed-offer HTTPS path.
@MainActor
final class FirmwareInstallCoordinator {
    typealias Delivery = FirmwarePackageDelivery
    typealias Plan = FirmwareGen5TransferPlan
    typealias Downloader = (Delivery.AuthorizedOffer) async throws -> Delivery.VerifiedImage

    enum Phase: Equatable {
        case idle, downloading, ready, staging, staged, committing,
             awaitingBoot, needsRecovery, verified, failed
    }

    private let journal: FirmwareInstallJournal
    private let transport: FirmwareInstallTransport
    private let download: Downloader
    private let now: () -> Date
    private var image: Delivery.VerifiedImage?
    private var expectedDeviceID: String?
    private var lease: UUID?
    private var receipt: FirmwareInstallReceipt?
    private var backup: FirmwareInstallBackupEvidence?
    private var cancellationRequested = false
    private(set) var phase: Phase = .idle
    private(set) var acknowledgedChunks = 0

    init(journal: FirmwareInstallJournal, transport: FirmwareInstallTransport,
         now: @escaping () -> Date = { Date() },
         download: @escaping Downloader = { try await Delivery.download($0) }) {
        self.journal = journal
        self.transport = transport
        self.now = now
        self.download = download
        do {
            if let prior = try journal.load() {
                phase = prior.state == .verified ? .verified : .needsRecovery
            }
        } catch {
            phase = .needsRecovery
        }
    }

    private func hasNoUnresolvedOperation() throws -> Bool {
        guard let prior = try journal.load() else { return true }
        return prior.state == .verified
    }

    /// The offer can only be created by Delivery.authorize with an
    /// independently provisioned signing trust. Revalidate bytes against
    /// the original offer even if a downloader adapter returns an image.
    @discardableResult
    func prepare(offer: Delivery.AuthorizedOffer, deviceID: String) async -> Bool {
        guard phase == .idle || phase == .failed || phase == .verified,
              !deviceID.isEmpty, offer.isCurrent(at: now()) else { return false }
        do {
            guard try hasNoUnresolvedOperation() else { phase = .needsRecovery; return false }
        } catch {
            phase = .needsRecovery
            return false
        }
        phase = .downloading
        cancellationRequested = false
        acknowledgedChunks = 0
        image = nil
        expectedDeviceID = nil
        do {
            let downloaded = try await download(offer)
            guard !Task.isCancelled, !cancellationRequested else { phase = .failed; return false }
            image = try Delivery.verify(downloaded.bytes, offer: offer, now: now())
            expectedDeviceID = deviceID
            phase = .ready
            return true
        } catch {
            phase = .failed
            return false
        }
    }

    private func validWrite(_ image: Delivery.VerifiedImage, lease: UUID,
                            generation: UUID) -> Bool {
        guard !Task.isCancelled, !cancellationRequested, image.offer.isCurrent(at: now()),
              let id = expectedDeviceID, let evidence = transport.evidence(lease: lease),
              evidence.deviceID == id, evidence.generation == generation,
              image.offer.matches(evidence.device),
              evidence.authenticated, evidence.identityObservedAt <= now(),
              evidence.hasSafeBattery(at: now()) else {
            return false
        }
        return true
    }

    private func release() {
        guard let lease else { return }
        self.lease = nil
        transport.release(lease: lease)
    }

    private func recoveryRequired() {
        release()
        phase = .needsRecovery
    }

    func cancel() {
        switch phase {
        case .downloading, .staging:
            cancellationRequested = true // do not release an in-flight command
        case .staged:
            cancellationRequested = true
            recoveryRequired()
        case .ready:
            image = nil
            expectedDeviceID = nil
            phase = .idle
        default: break // a commit cannot be cancelled or automatically retried
        }
    }

    private func send(_ command: Plan.Command, image: Delivery.VerifiedImage,
                      lease: UUID, generation: UUID) async -> Plan.Outcome {
        guard validWrite(image, lease: lease, generation: generation) else { return .unknown }
        guard let reply = await transport.send(command, lease: lease) else { return .unknown }
        return Plan.classify(command.operation, correlated: reply.correlated,
                             final: reply.final, status: reply.status, body: reply.body)
    }

    /// Start and stage every chunk, then stop at verified. A partial transfer
    /// leaves an unresolved journal; no automatic restage or trim is permitted.
    @discardableResult
    func stage(backup: FirmwareInstallBackupEvidence, confirmed: Bool) async -> Bool {
        guard confirmed, phase == .ready, let image, let id = expectedDeviceID,
              backup.qualifies(deviceID: id, sourceVersion: image.offer.manifest.fromVersion, now: now()),
              image.offer.isCurrent(at: now()) else { return false }
        do {
            guard try hasNoUnresolvedOperation() else { phase = .needsRecovery; return false }
        } catch { phase = .needsRecovery; return false }
        let m = image.offer.manifest
        let device = Delivery.Device(model: m.model, hardware: m.hardware, firmware: m.fromVersion)
        guard let lease = transport.acquire(deviceID: id, device: device, targetVersion: m.toVersion,
                                            imageSHA256: m.sha256) else { return false }
        self.lease = lease
        guard let initial = transport.evidence(lease: lease), initial.hasFreshIdentity(at: now()),
              validWrite(image, lease: lease, generation: initial.generation) else { release(); return false }
        let generation = initial.generation
        let entry = FirmwareInstallReceipt(operationID: UUID(), deviceID: id, model: m.model,
            hardware: m.hardware, sourceVersion: m.fromVersion, targetVersion: m.toVersion,
            sha256: m.sha256, initialLinkGeneration: generation, backupFrontierUnix: backup.archiveFrontierUnix,
            startedAt: now(), commitStartedAt: nil, state: .stagingOrInterrupted)
        do { try journal.save(entry) }
        catch { recoveryRequired(); return false }
        receipt = entry
        self.backup = backup
        phase = .staging
        let plan = Plan(image: image)
        guard await send(plan.start, image: image, lease: lease, generation: generation) == .accepted
        else { recoveryRequired(); return false }
        for index in 0..<plan.chunkCount {
            guard let command = plan.chunk(at: index),
                  await send(command, image: image, lease: lease, generation: generation) == .accepted
            else { recoveryRequired(); return false }
            acknowledgedChunks += 1
        }
        guard await send(plan.verify, image: image, lease: lease, generation: generation) == .accepted,
              validWrite(image, lease: lease, generation: generation) else { recoveryRequired(); return false }
        phase = .staged
        return true
    }

    /// Separate explicit confirmation; persist uncertain commit BEFORE send.
    /// A successful reply is acceptance, not proof of a booted firmware.
    @discardableResult
    func commit(confirmed: Bool) async -> Bool {
        guard confirmed, phase == .staged, let image, let lease, var entry = receipt,
              let backup, backup.qualifies(deviceID: entry.deviceID, sourceVersion: entry.sourceVersion, now: now()),
              validWrite(image, lease: lease, generation: entry.initialLinkGeneration) else { return false }
        do {
            guard try journal.load() == entry else { recoveryRequired(); return false }
            entry.state = .commitOutcomeUnknown
            entry.commitStartedAt = now()
            try journal.save(entry)
        } catch { recoveryRequired(); return false }
        receipt = entry
        phase = .committing
        let plan = Plan(image: image)
        let outcome = await send(plan.commit, image: image, lease: lease, generation: entry.initialLinkGeneration)
        release()
        guard outcome == .accepted else { phase = .needsRecovery; return false }
        entry.state = .awaitingBoot
        do { try journal.save(entry) }
        catch { phase = .needsRecovery; return false }
        receipt = entry
        phase = .awaitingBoot
        return true
    }

    /// Read-only reconciliation after reconnect/relaunch. A new link generation,
    /// exact identity + target revision and newly durable post-commit history
    /// must be supplied by actual authenticated read/sync consumers.
    @discardableResult
    func verifyAfterRestart(_ proof: FirmwarePostUpdateEvidence) -> Bool {
        guard phase == .awaitingBoot || phase == .needsRecovery else { return false }
        do {
            guard var entry = try journal.load(),
                  entry.state == .commitOutcomeUnknown || entry.state == .awaitingBoot,
                  let commitAt = entry.commitStartedAt,
                  proof.link.hasFreshIdentity(at: now()),
                  proof.link.identityObservedAt >= commitAt,
                  proof.link.deviceID == entry.deviceID,
                  proof.link.generation != entry.initialLinkGeneration,
                  proof.link.device.model == entry.model, proof.link.device.hardware == entry.hardware,
                  proof.link.device.firmware == entry.targetVersion,
                  proof.archiveIntegrityVerified, proof.newDurableRecords > 0,
                  proof.completedAt >= commitAt, proof.completedAt <= now(),
                  proof.newestDurableRecordUnix > entry.backupFrontierUnix,
                  Double(proof.newestDurableRecordUnix) >= commitAt.timeIntervalSince1970.rounded(.down),
                  Double(proof.newestDurableRecordUnix) <= now().timeIntervalSince1970
            else { return false }
            entry.state = .verified
            try journal.save(entry)
            receipt = entry
            phase = .verified
            image = nil
            expectedDeviceID = nil
            backup = nil
            return true
        } catch { phase = .needsRecovery; return false }
    }
}
