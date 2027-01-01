import Foundation
import CryptoKit
import SQLite3

/// Privacy-preserving paired-band identity evidence for diagnostics exports.
///
/// The persistent paired-band identity is `BandLink.preferredBandID`, stored in
/// `UserDefaults` under `strap.band.preferred.id.v1` (a CBPeripheral UUID
/// string). UserDefaults survives an IPA upgrade and the value differs between
/// bands, so it is the correct anchor for cross-upgrade identity checks.
///
/// This type reads that key directly instead of depending on `BandLink`, so the
/// diagnostics pipeline stays independent of the connection layer. The raw
/// identifier never leaves this type unhashed: exports carry only a SHA-256 of
/// the normalized value under a fixed, public prefix.
enum DeviceIdentityEvidence {
    /// Same key `BandLink.Keys.preferredBandID` persists. Read-only here.
    static let preferredBandIDKey = "strap.band.preferred.id.v1"
    /// Stable, non-secret domain separator. Never change it: hashes are compared
    /// across app versions.
    static let hashPrefix = "strap.band.identity.v1:"
    static let schemaVersion = 1
    static let algorithm = "sha256"

    /// Optional, versioned manifest block. Older exports have no such block and
    /// still decode, because every field is optional or defaulted.
    struct Record: Codable, Equatable {
        let version: Int
        let algorithm: String
        let hashPrefix: String
        /// SHA-256 of the normalized paired-band identifier, or nil when the
        /// app has no trusted paired-band identity yet.
        let bandIdHash: String?
        /// Where `bandIdHash` came from, e.g. `userDefaults:strap.band.preferred.id.v1`.
        let bandIdSource: String?
        let appVersion: String?
        let appBuild: String?
        /// SHA-256 of the history sync checkpoint identifier, hashed the same way.
        let checkpointDeviceIdentifierHash: String?
        let checkpointFirmwareRevision: String?
    }

    struct CheckpointIdentity: Equatable {
        let deviceIdentifier: String?
        let firmwareRevision: String?
    }

    static let unpairedSource = "unpaired"
    static let checkpointSource = "history_sync_checkpoint.device_identifier"
    static let userDefaultsSource = "userDefaults:" + preferredBandIDKey

    static func normalized(_ identifier: String) -> String {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// SHA-256 over `hashPrefix + normalized identifier`, lowercase hex.
    static func hash(_ identifier: String) -> String {
        let data = Data((hashPrefix + normalized(identifier)).utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func preferredBandID(preferences: [String: Any],
                                defaults: UserDefaults = .standard) -> String? {
        if let value = preferences[preferredBandIDKey] as? String, !normalized(value).isEmpty {
            return value
        }
        guard let value = defaults.string(forKey: preferredBandIDKey),
              !normalized(value).isEmpty else { return nil }
        return value
    }

    /// Builds the manifest block. Returns nil only when there is no evidence at
    /// all (never paired and no checkpoint identity), so an unpaired export
    /// cannot look like a verified identity.
    static func make(identifier: String?,
                     checkpoint: CheckpointIdentity?,
                     appVersion: String? = BuildInfo.appVersion,
                     appBuild: String? = BuildInfo.revision) -> Record? {
        let paired = identifier.map(normalized).flatMap { $0.isEmpty ? nil : $0 }
        let checkpointIdentifier = checkpoint?.deviceIdentifier
            .map(normalized)
            .flatMap { $0.isEmpty ? nil : $0 }
        guard paired != nil || checkpointIdentifier != nil else { return nil }
        let source: String?
        if paired != nil {
            source = userDefaultsSource
        } else {
            source = checkpointSource
        }
        return Record(
            version: schemaVersion,
            algorithm: algorithm,
            hashPrefix: hashPrefix,
            bandIdHash: paired.map(hash),
            bandIdSource: source,
            appVersion: appVersion,
            appBuild: appBuild,
            checkpointDeviceIdentifierHash: checkpointIdentifier.map(hash),
            checkpointFirmwareRevision: checkpoint?.firmwareRevision
        )
    }

    /// Reads `history_sync_checkpoint` from an exported standalone SQLite copy.
    /// Tolerant by design: an older or partial database yields nil fields.
    static func checkpoint(at databaseURL: URL) -> CheckpointIdentity? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        var table: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name='history_sync_checkpoint'", -1, &table, nil) == SQLITE_OK else {
            return nil
        }
        let present = sqlite3_step(table) == SQLITE_ROW
        sqlite3_finalize(table)
        guard present else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT device_identifier, firmware_revision FROM history_sync_checkpoint WHERE id = 1", -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        func text(_ column: Int32) -> String? {
            sqlite3_column_type(statement, column) == SQLITE_NULL
                ? nil : sqlite3_column_text(statement, column).map { String(cString: $0) }
        }
        return CheckpointIdentity(deviceIdentifier: text(0), firmwareRevision: text(1))
    }
}
