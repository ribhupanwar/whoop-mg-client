import XCTest
import SQLite3
import ZIPFoundation
@testable import Strap

/// Covers the privacy-preserving paired-band identity evidence that the
/// diagnostics exporter adds for the IPA upgrade verifier.
final class DeviceIdentityEvidenceTests: XCTestCase {
    private let raw = "6F9B1D2C-0A11-4E3D-9C44-5F0A7B8C9D10"

    private func scratchDefaults() throws -> UserDefaults {
        let suite = "DeviceIdentityEvidenceTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    private func makeSupport(_ root: URL, checkpoint: String?,
                             firmware: String? = "1.2.3") throws -> URL {
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        var db: OpaquePointer?
        let path = support.appendingPathComponent("strap-history-v18.sqlite").path
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE history_sync_checkpoint(
                id INTEGER PRIMARY KEY CHECK (id = 1), last_token TEXT,
                checkpoint_sequence INTEGER NOT NULL DEFAULT 0, device_identifier TEXT,
                firmware_revision TEXT);
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        if let checkpoint {
            let row = "INSERT INTO history_sync_checkpoint(id, device_identifier, firmware_revision) VALUES(1, '\(checkpoint)', '\(firmware ?? "")')"
            XCTAssertEqual(sqlite3_exec(db, row, nil, nil, nil), SQLITE_OK)
        }
        return support
    }

    private func export(_ root: URL, support: URL, defaults: UserDefaults) throws -> (URL, Data) {
        let zip = try PersistenceDiagnostics.write(
            support: support, documents: root, preferences: [:],
            destinationDirectory: root, defaults: defaults)
        let archive = try Archive(url: zip, accessMode: .read)
        let entry = try XCTUnwrap(archive["manifest.json"])
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        return (zip, data)
    }

    func testHashIsStableAndNeverExposesTheRawIdentifier() {
        let first = DeviceIdentityEvidence.hash(raw)
        let second = DeviceIdentityEvidence.hash(raw)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 64)
        XCTAssertTrue(first.allSatisfy { $0.isHexDigit })
        XCTAssertFalse(first.lowercased().contains(raw.lowercased()))
        XCTAssertEqual(DeviceIdentityEvidence.hash("  " + raw.lowercased() + " "), first,
                       "Normalization must make the hash stable")
        XCTAssertNotEqual(DeviceIdentityEvidence.hash(raw + "-other"), first,
                          "Different bands must produce different hashes")
    }

    func testIdentityIsAbsentWhenNeverPaired() {
        XCTAssertNil(DeviceIdentityEvidence.make(identifier: nil, checkpoint: nil,
                                                 appVersion: "0.1.0", appBuild: "abc1234"))
        XCTAssertNil(DeviceIdentityEvidence.make(identifier: "   ",
                                                 checkpoint: DeviceIdentityEvidence.CheckpointIdentity(
                                                    deviceIdentifier: nil, firmwareRevision: nil),
                                                 appVersion: "0.1.0", appBuild: "abc1234"))
    }

    func testCheckpointOnlyEvidenceCarriesNoPairedBandHash() throws {
        let record = try XCTUnwrap(DeviceIdentityEvidence.make(
            identifier: nil,
            checkpoint: .init(deviceIdentifier: raw, firmwareRevision: "1.2.3"),
            appVersion: "0.1.0", appBuild: "abc1234"))
        XCTAssertNil(record.bandIdHash)
        XCTAssertEqual(record.bandIdSource, DeviceIdentityEvidence.checkpointSource)
        XCTAssertEqual(record.checkpointDeviceIdentifierHash, DeviceIdentityEvidence.hash(raw))
        XCTAssertEqual(record.checkpointFirmwareRevision, "1.2.3")
    }

    func testManifestCarriesHashedIdentityAndNotTheRawIdentifier() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = try makeSupport(root, checkpoint: raw)
        let defaults = try scratchDefaults()
        defaults.set(raw, forKey: DeviceIdentityEvidence.preferredBandIDKey)

        let (_, manifestBytes) = try export(root, support: support, defaults: defaults)
        let json = String(decoding: manifestBytes, as: UTF8.self)
        XCTAssertFalse(json.contains(raw), "The raw identifier must stay out of the manifest")
        XCTAssertFalse(json.lowercased().contains(raw.lowercased()))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
        let identity = try XCTUnwrap(manifest.deviceIdentity)
        XCTAssertEqual(identity.version, 1)
        XCTAssertEqual(identity.algorithm, "sha256")
        XCTAssertEqual(identity.hashPrefix, DeviceIdentityEvidence.hashPrefix)
        XCTAssertEqual(identity.bandIdHash, DeviceIdentityEvidence.hash(raw))
        XCTAssertEqual(identity.bandIdSource, DeviceIdentityEvidence.userDefaultsSource)
        XCTAssertEqual(identity.checkpointDeviceIdentifierHash, DeviceIdentityEvidence.hash(raw))
        XCTAssertEqual(identity.checkpointFirmwareRevision, "1.2.3")
        XCTAssertNotNil(identity.appVersion)
    }

    func testIdentityIsStableAcrossRepeatedExports() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = try makeSupport(root, checkpoint: raw)
        let defaults = try scratchDefaults()
        defaults.set(raw, forKey: DeviceIdentityEvidence.preferredBandIDKey)

        let (_, firstBytes) = try export(root, support: support, defaults: defaults)
        let (_, secondBytes) = try export(root, support: support, defaults: defaults)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let first = try XCTUnwrap(decoder.decode(PersistenceDiagnostics.Manifest.self, from: firstBytes).deviceIdentity)
        let second = try XCTUnwrap(decoder.decode(PersistenceDiagnostics.Manifest.self, from: secondBytes).deviceIdentity)
        XCTAssertEqual(first.bandIdHash, second.bandIdHash)
    }

    func testExportWithoutPairedBandHasNoBandHash() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = try makeSupport(root, checkpoint: nil)
        let defaults = try scratchDefaults()

        let (_, manifestBytes) = try export(root, support: support, defaults: defaults)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
        XCTAssertNil(manifest.deviceIdentity, "Never paired: no identity evidence may claim a band")
    }

    func testHashIsStableAcrossAppVersionBump() throws {
        let older = try XCTUnwrap(DeviceIdentityEvidence.make(
            identifier: raw,
            checkpoint: .init(deviceIdentifier: raw, firmwareRevision: "1.2.3"),
            appVersion: "0.1.0", appBuild: "abc1234"))
        let newer = try XCTUnwrap(DeviceIdentityEvidence.make(
            identifier: raw,
            checkpoint: .init(deviceIdentifier: raw, firmwareRevision: "1.2.4"),
            appVersion: "0.2.0", appBuild: "def5678"))
        XCTAssertEqual(older.bandIdHash, newer.bandIdHash)
        XCTAssertEqual(older.checkpointDeviceIdentifierHash, newer.checkpointDeviceIdentifierHash)
        XCTAssertNotEqual(older.appVersion, newer.appVersion)
    }
}
