import Foundation
import CoreBluetooth

/// A reviewed release approval binds the precise signed image to the tested
/// device combination. This is NOT a user preference or a runtime switch.
/// Empty until a manufacturer-authorized source and spare-device test evidence
/// are available; no production firmware operation is currently authorized.
enum FirmwareBLEReleaseApproval {
    struct Target: Equatable {
        let device: FirmwarePackageDelivery.Device
        let targetVersion: String
        let imageSHA256: String
    }

    private static let approvedTargets: [Target] = []

    static func permits(device: FirmwarePackageDelivery.Device,
                        targetVersion: String, imageSHA256: String) -> Bool {
        approvedTargets.contains(Target(device: device, targetVersion: targetVersion,
                                        imageSHA256: imageSHA256))
    }
}

/// Requires BOTH the ATT completion and a final command response with the
/// expected route, opcode and origin sequence. Pending, stale and unrelated
/// responses cannot advance staging. The caller retires the link on timeout.
struct FirmwareBLEReplyExchange {
    let operation: FirmwareGen5TransferPlan.Operation
    let sequence: UInt8
    private(set) var didWrite = false
    private(set) var reply: FirmwareInstallReply?

    mutating func noteWrite() { didWrite = true }

    @discardableResult
    mutating func receive(_ inner: [UInt8], onCommandRoute: Bool) -> Bool {
        guard onCommandRoute, reply == nil,
              let result = BandCommandResult.decode(inner),
              result.commandOpcode == operation.rawValue,
              result.originSequence == sequence, !result.isPending else { return false }
        reply = .init(correlated: true, final: true, status: result.resultCode,
                      body: Data(inner.dropFirst(5)))
        return true
    }

    var completedReply: FirmwareInstallReply? { didWrite ? reply : nil }
}

/// Main-queue-owned session used by BandLink's existing CoreBluetooth
/// delegate. Does not take over another peripheral or install a new delegate.
final class FirmwareBLELease {
    let token = UUID()
    let deviceID: String
    let generation: UUID
    let device: FirmwarePackageDelivery.Device
    var retiring = false
    var exchange: FirmwareBLEReplyExchange?
    var continuation: CheckedContinuation<FirmwareInstallReply?, Never>?
    var timeout: DispatchWorkItem?

    init(deviceID: String, generation: UUID, device: FirmwarePackageDelivery.Device) {
        self.deviceID = deviceID
        self.generation = generation
        self.device = device
    }

    func finish(_ result: FirmwareInstallReply?) {
        timeout?.cancel()
        timeout = nil
        exchange = nil
        let completion = continuation
        continuation = nil
        completion?.resume(returning: result)
    }
}

/// Concrete adapter to the normal BandLink/CoreBluetooth connection. No
/// instance is constructed by production UI until release approval exists.
@MainActor
final class BandLinkFirmwareTransport: FirmwareInstallTransport {
    private weak var band: BandLink?
    init(band: BandLink) { self.band = band }

    func acquire(deviceID: String, device: FirmwarePackageDelivery.Device,
                 targetVersion: String, imageSHA256: String) -> UUID? {
        band?.claimFirmwareBLE(deviceID: deviceID, device: device,
                               targetVersion: targetVersion, imageSHA256: imageSHA256)
    }

    func evidence(lease: UUID) -> FirmwareInstallLinkEvidence? {
        band?.firmwareBLEEvidence(lease: lease)
    }

    func send(_ command: FirmwareGen5TransferPlan.Command, lease: UUID) async -> FirmwareInstallReply? {
        await band?.sendFirmwareBLE(command, lease: lease)
    }

    func release(lease: UUID) { band?.releaseFirmwareBLE(lease: lease) }
}
