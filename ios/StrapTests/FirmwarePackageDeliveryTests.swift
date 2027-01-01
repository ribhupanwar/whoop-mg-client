import Foundation
import CryptoKit
import XCTest
@testable import Strap

final class FirmwarePackageDeliveryTests: XCTestCase {
    private typealias Delivery = FirmwarePackageDelivery
    private typealias Plan = FirmwareGen5TransferPlan
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let device = FirmwarePackageDelivery.Device(model: "test-MG", hardware: "test-board", firmware: "50.44.1.0")
    private let host = "firmware.example.test"
    private let key = P256.Signing.PrivateKey()

    private func manifest(bytes: Data, model: String = "test-MG",
                          hardware: String = "test-board", from: String = "50.44.1.0",
                          to: String = "50.45.1.0", url: String = "https://firmware.example.test/test.bin",
                          size: Int? = nil, digest: String? = nil,
                          expires: Int64 = 1_800_003_600) -> Delivery.Manifest {
        Delivery.Manifest(schema: 1, model: model, hardware: hardware, fromVersion: from,
            toVersion: to, imageURL: url, byteCount: size ?? bytes.count,
            sha256: digest ?? SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
            expiresUnix: expires)
    }

    private func authorize(_ manifest: Delivery.Manifest,
                           device target: Delivery.Device? = nil) throws -> Delivery.AuthorizedOffer {
        let data = try JSONEncoder().encode(manifest)
        let signature = try key.signature(for: data).derRepresentation
        return try Delivery.authorize(manifestBytes: data, signatureDER: signature,
            trust: .init(host: host, signingKey: key.publicKey), device: target ?? device, now: now)
    }

    func testAuthenticatedOfferRejectsTamperingAndWrongSigningKey() throws {
        let bytes = Data([1, 2, 3])
        let document = try JSONEncoder().encode(manifest(bytes: bytes))
        let signature = try key.signature(for: document).derRepresentation
        let trust = Delivery.Trust(host: host, signingKey: key.publicKey)
        XCTAssertNoThrow(try Delivery.authorize(manifestBytes: document, signatureDER: signature,
            trust: trust, device: device, now: now))
        var tampered = document
        tampered.append(32)
        XCTAssertThrowsError(try Delivery.authorize(manifestBytes: tampered, signatureDER: signature,
            trust: trust, device: device, now: now))
        let wrong = Delivery.Trust(host: host, signingKey: P256.Signing.PrivateKey().publicKey)
        XCTAssertThrowsError(try Delivery.authorize(manifestBytes: document, signatureDER: signature,
            trust: wrong, device: device, now: now))
    }

    func testFailClosedCompatibilityURLAndVersionRules() throws {
        let bytes = Data([1, 2, 3])
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, model: "test-other")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, hardware: "other-board")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, from: "50.43.1.0")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, to: "50.44.1.0")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, to: "50.43.1.0")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, expires: 1_800_000_000)))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, url: "http://firmware.example.test/file")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, url: "https://firmware.example.test.evil.test/file")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, url: "https://user@firmware.example.test/file")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, url: "https://firmware.example.test:444/file")))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, size: 0)))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, size: Delivery.maximumBytes + 1)))
        XCTAssertThrowsError(try authorize(manifest(bytes: bytes, digest: String(repeating: "g", count: 64))))
    }

    func testByteCountDigestAndExpirationAreIndependentGates() throws {
        let bytes = Data([1, 2, 3])
        let offer = try authorize(manifest(bytes: bytes))
        XCTAssertEqual(try Delivery.verify(bytes, offer: offer, now: now).bytes, bytes)
        XCTAssertThrowsError(try Delivery.verify(Data([1, 2]), offer: offer, now: now))
        XCTAssertThrowsError(try Delivery.verify(Data([1, 2, 4]), offer: offer, now: now))
        XCTAssertThrowsError(try Delivery.verify(bytes, offer: offer,
            now: Date(timeIntervalSince1970: 1_800_003_600)))
    }

    func testHTTPResponseCannotSubstituteRedirectHtmlOrSize() throws {
        let offer = try authorize(manifest(bytes: Data([1, 2, 3])))
        func response(_ url: URL, _ status: Int = 200, _ mime: String = "application/octet-stream",
                      _ length: Int = 3) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": mime, "Content-Length": String(length)]))
        }
        XCTAssertTrue(Delivery.acceptsResponse(try response(offer.url), offer: offer))
        XCTAssertFalse(Delivery.acceptsResponse(try response(offer.url, 302), offer: offer))
        XCTAssertFalse(Delivery.acceptsResponse(try response(offer.url, 200, "text/html"), offer: offer))
        XCTAssertFalse(Delivery.acceptsResponse(try response(offer.url, 200, "application/octet-stream", 4), offer: offer))
        XCTAssertFalse(Delivery.acceptsResponse(try response(XCTUnwrap(URL(string: "https://other.example.test/test.bin"))), offer: offer))
    }

    func testTransferPlanMatchesPublishedGen5PayloadBoundaries() throws {
        let data = Data((0..<129).map { UInt8($0) })
        let offer = try authorize(manifest(bytes: data))
        let plan = Plan(image: try Delivery.verify(data, offer: offer, now: now))
        XCTAssertEqual(plan.chunkCount, 2)
        XCTAssertEqual(plan.start.operation.rawValue, 0x8e)
        XCTAssertEqual(plan.verify.operation.rawValue, 0x53)
        XCTAssertEqual(plan.commit.operation.rawValue, 0x90)
        XCTAssertEqual(plan.start.body, Data([1]))
        XCTAssertEqual(plan.verify.body, Data([1]))
        XCTAssertEqual(plan.commit.body, Data([1]))
        let first = try XCTUnwrap(plan.chunk(at: 0))
        XCTAssertEqual(first.operation.rawValue, 0x8f)
        XCTAssertEqual(Array(first.body.prefix(6)), [1, 0, 0, 0, 0, 128])
        XCTAssertEqual(Array(first.body.dropFirst(6)), Array(data.prefix(128)))
        let last = try XCTUnwrap(plan.chunk(at: 1))
        XCTAssertEqual(Array(last.body), [1, 128, 0, 0, 0, 1, 128])
        XCTAssertNil(plan.chunk(at: -1))
        XCTAssertNil(plan.chunk(at: 2))
        XCTAssertNil(plan.chunk(at: Int.max))
    }

    func testNonzeroDataSliceIndexIsSafe() throws {
        let bytes = Data([0, 1, 2, 3])[1...]
        let offer = try authorize(manifest(bytes: bytes))
        let plan = Plan(image: try Delivery.verify(bytes, offer: offer, now: now))
        XCTAssertEqual(try XCTUnwrap(plan.chunk(at: 0)).body, Data([1, 0, 0, 0, 0, 3, 1, 2, 3]))
    }

    func testResponseCorrelationAndCommitAreNotBootEvidence() {
        XCTAssertEqual(Plan.classify(.start, correlated: true, final: true, status: 1, body: Data([1, 0])), .accepted)
        XCTAssertEqual(Plan.classify(.load, correlated: true, final: true, status: 0, body: Data([1, 10])), .rejected)
        XCTAssertEqual(Plan.classify(.verify, correlated: true, final: false, status: 1, body: Data([1])), .unknown)
        XCTAssertEqual(Plan.classify(.verify, correlated: false, final: true, status: 1, body: Data([1])), .unknown)
        XCTAssertEqual(Plan.classify(.verify, correlated: true, final: true, status: 1, body: Data([1])), .accepted)
        XCTAssertEqual(Plan.classify(.commit, correlated: true, final: true, status: 1, body: Data([1, 0])), .unknown)
        XCTAssertEqual(Plan.classify(.commit, correlated: true, final: true, status: 0, body: Data([1, 0])), .rejected)
        XCTAssertEqual(Plan.classify(.commit, correlated: true, final: true, status: 1, body: Data([1, 1])), .accepted)
        XCTAssertEqual(Plan.classify(.commit, correlated: true, final: true, status: 1, body: Data()), .unknown)
    }
}
