import Foundation
import CryptoKit

/// Independent STRAP-side delivery contract. This is NOT a decoded WHOOP
/// service response or the band's secure-boot signature format. A reviewed,
/// manufacturer-authorized provider must supply the trust root and metadata.
/// No provider, host, credentials or trust key is shipped with this module.
enum FirmwarePackageDelivery {
    static let maximumBytes = 4 * 1024 * 1024
    static let maximumManifestBytes = 16 * 1024

    enum Failure: Error, Equatable {
        case invalidSignature, invalidOffer, incompatibleDevice, expired
        case responseRejected, invalidSize, digestMismatch
    }

    struct Device: Equatable {
        let model: String
        let hardware: String
        let firmware: String
    }

    struct Manifest: Codable {
        let schema: Int
        let model: String
        let hardware: String
        let fromVersion: String
        let toVersion: String
        let imageURL: String
        let byteCount: Int
        let sha256: String
        let expiresUnix: Int64
    }

    /// Construct only from independently reviewed provider configuration,
    /// never from a downloaded manifest, a public article or a user-entered key.
    struct Trust {
        let host: String
        let signingKey: P256.Signing.PublicKey
    }

    struct AuthorizedOffer {
        let manifest: Manifest
        let url: URL
        fileprivate init(manifest: Manifest, url: URL) {
            self.manifest = manifest
            self.url = url
        }

        func matches(_ device: Device) -> Bool {
            manifest.model == device.model && manifest.hardware == device.hardware
                && manifest.fromVersion == device.firmware
        }

        func isCurrent(at now: Date) -> Bool {
            now.timeIntervalSince1970 < Double(manifest.expiresUnix)
        }
    }

    /// A verified download matches the authenticated delivery descriptor.
    /// That still does not prove firmware boot-signature acceptance.
    struct VerifiedImage {
        let offer: AuthorizedOffer
        let bytes: Data
        fileprivate init(offer: AuthorizedOffer, bytes: Data) {
            self.offer = offer
            self.bytes = bytes
        }
    }

    static func authorize(manifestBytes: Data, signatureDER: Data,
                          trust: Trust, device: Device, now: Date = Date()) throws -> AuthorizedOffer {
        guard !manifestBytes.isEmpty, manifestBytes.count <= maximumManifestBytes,
              !signatureDER.isEmpty, signatureDER.count <= 128,
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureDER),
              trust.signingKey.isValidSignature(signature, for: manifestBytes) else {
            throw Failure.invalidSignature
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: manifestBytes)
        guard manifest.schema == 1, !manifest.model.isEmpty, !manifest.hardware.isEmpty,
              (1...maximumBytes).contains(manifest.byteCount),
              manifest.sha256.utf8.count == 64,
              manifest.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              FirmwarePublicReleaseNotes.compare(observed: manifest.fromVersion,
                  published: manifest.toVersion) == .newerPublicRelease,
              let components = URLComponents(string: manifest.imageURL),
              components.scheme == "https",
              let host = components.host, !trust.host.isEmpty,
              host.caseInsensitiveCompare(trust.host) == .orderedSame,
              components.user == nil, components.password == nil,
              components.fragment == nil, components.port == nil || components.port == 443,
              let url = components.url else {
            throw Failure.invalidOffer
        }
        let offer = AuthorizedOffer(manifest: manifest, url: url)
        guard offer.matches(device) else { throw Failure.incompatibleDevice }
        guard offer.isCurrent(at: now) else { throw Failure.expired }
        return offer
    }

    static func verify(_ bytes: Data, offer: AuthorizedOffer, now: Date = Date()) throws -> VerifiedImage {
        guard offer.isCurrent(at: now) else { throw Failure.expired }
        guard bytes.count == offer.manifest.byteCount else { throw Failure.invalidSize }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard digest == offer.manifest.sha256 else { throw Failure.digestMismatch }
        return VerifiedImage(offer: offer, bytes: bytes)
    }

    static func acceptsResponse(_ response: HTTPURLResponse, offer: AuthorizedOffer) -> Bool {
        guard response.statusCode == 200, response.url == offer.url,
              response.mimeType?.lowercased() == "application/octet-stream" else { return false }
        let length = response.expectedContentLength
        return length == -1 || length == Int64(offer.manifest.byteCount)
    }

    /// Actual bounded HTTPS download, only for an authenticated offer. Keep
    /// bytes in memory; no cache, redirects, cookies, automatic retry or BLE.
    /// Production has no authorized provider or call site yet.
    static func download(_ offer: AuthorizedOffer) async throws -> VerifiedImage {
        guard offer.isCurrent(at: Date()) else { throw Failure.expired }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: offer.url)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, acceptsResponse(http, offer: offer) else {
            throw Failure.responseRejected
        }
        var data = Data()
        data.reserveCapacity(offer.manifest.byteCount)
        for try await byte in stream {
            guard data.count < offer.manifest.byteCount else { throw Failure.invalidSize }
            data.append(byte)
            if data.count % 4096 == 0 { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        return try verify(data, offer: offer)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

/// Pure packet preparation from public Gen5 protocol references.
/// NOOP documents these contracts at 50.42.1.0; they are not validated for
/// the owner's 50.44.1.0. No BandLink, BLE sender or command guard changes.
/// In particular an accepted commit is NOT proof of a successful installation.
struct FirmwareGen5TransferPlan {
    enum Operation: UInt8 {
        case start = 0x8e
        case load = 0x8f
        case verify = 0x53
        case commit = 0x90
    }

    struct Command: Equatable {
        let operation: Operation
        let body: Data
    }

    enum Outcome: Equatable {
        case accepted, rejected, unknown
    }

    static let chunkBytes = 128
    let image: FirmwarePackageDelivery.VerifiedImage

    var chunkCount: Int { (image.bytes.count + Self.chunkBytes - 1) / Self.chunkBytes }
    var start: Command { Command(operation: .start, body: Data([1])) }
    var verify: Command { Command(operation: .verify, body: Data([1])) }

    /// Kept separate from staging; a future exclusive transport must durably
    /// journal uncertainty BEFORE sending, and require an explicit decision.
    var commit: Command { Command(operation: .commit, body: Data([1])) }

    func chunk(at index: Int) -> Command? {
        guard index >= 0, index < chunkCount else { return nil }
        let offset = index * Self.chunkBytes
        let length = min(Self.chunkBytes, image.bytes.count - offset)
        let position = UInt32(offset)
        var body = Data([1, UInt8(truncatingIfNeeded: position),
            UInt8(truncatingIfNeeded: position >> 8),
            UInt8(truncatingIfNeeded: position >> 16),
            UInt8(truncatingIfNeeded: position >> 24), UInt8(length)])
        let start = image.bytes.startIndex + offset
        body.append(image.bytes[start..<(start + length)])
        return Command(operation: .load, body: body)
    }

    /// Only final, correlated responses may settle operations. Silence,
    /// malformed replies and unrelated callbacks remain unknown.
    static func classify(_ operation: Operation, correlated: Bool,
                         final: Bool, status: UInt8, body: Data) -> Outcome {
        guard correlated, final else { return .unknown }
        let bytes = Array(body)
        let expected: [UInt8]
        switch operation {
        case .start, .load: expected = [1, 0]
        case .verify: expected = [1]
        case .commit: expected = [1, 1]
        }
        if status == 1 && bytes == expected { return .accepted }
        if status == 0 {
            switch operation {
            case .start, .load:
                if bytes.count == 2 && bytes.first == 1 && bytes.last != 0 { return .rejected }
            case .verify:
                if bytes == [1] { return .rejected }
            case .commit:
                if bytes == [1, 0] { return .rejected }
            }
        }
        return .unknown
    }
}
