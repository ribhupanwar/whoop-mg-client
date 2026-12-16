import Foundation
import CryptoKit
#if canImport(Security)
import Security
#endif

// Authenticated encryption for the incremental backup store.
//
// Design (independently implemented from public Apple CryptoKit APIs only):
//
//  * One random 256-bit Backup Master Key (BMK) per repository. The BMK is never
//    used directly; HKDF-SHA256 derives separate chunk, chunk-name and manifest
//    keys, so a key is never used for two purposes.
//  * Chunks are sealed with AES-256-GCM using a fresh random 96-bit nonce for
//    every stored record. Deduplication is decided by a keyed chunk *name*
//    (HMAC-SHA256 of the plaintext), never by reusing a nonce: an existing chunk
//    is reused as-is and is never re-encrypted, so no (key, nonce) pair repeats.
//  * The chunk name is bound into the AEAD associated data, so a valid record
//    cannot be swapped under another name.
//  * Snapshot manifests are sealed with AES-256-GCM too (confidentiality and
//    authentication); id and key id are bound as associated data.
//  * The BMK lives in the Keychain for unattended backups, and a copy wrapped by
//    a random 256-bit recovery key is stored *inside the repository*, so a backup
//    folder plus the recovery key restores on a reinstall or a new iPhone with no
//    account, server or cloud.

struct BackupKeyRequired: LocalizedError {
    var errorDescription: String? {
        "This backup is encrypted. Enter the STRAP backup recovery key to open it."
    }
}

struct BackupKeys {
    let keyID: String
    let chunkKey: SymmetricKey
    let nameKey: SymmetricKey
    let manifestKey: SymmetricKey

    init(master: Data) throws {
        guard master.count == 32 else { throw ChunkedBackupRepository.Failure(message: "Invalid backup key.") }
        let root = SymmetricKey(data: master)
        func derive(_ label: String, _ count: Int = 32) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: Data("STRAP.backup.v1".utf8),
                                   info: Data(label.utf8), outputByteCount: count)
        }
        chunkKey = derive("chunk-encryption")
        nameKey = derive("chunk-name")
        manifestKey = derive("manifest")
        keyID = BackupCrypto.hex(derive("key-id", 8).withUnsafeBytes { Data($0) })
    }
}

enum BackupCrypto {
    /// First byte of an encrypted chunk record. 0 and 1 are the legacy codecs.
    static let encryptedCodec: UInt8 = 2
    /// codec byte + nonce + (inner codec byte + up to one chunk) + tag.
    static let maxEncryptedRecord = 1 + 12 + 1 + ChunkedBackupRepository.chunkSize + 16

    static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }

    static func random(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    /// Keyed, deterministic chunk name: equal plaintext deduplicates, but the
    /// name reveals nothing to someone without the key.
    static func chunkName(_ plaintext: Data, keys: BackupKeys) -> String {
        hex(HMAC<SHA256>.authenticationCode(for: plaintext, using: keys.nameKey))
    }

    private static func chunkAAD(_ name: String) -> Data { Data(("STRAP.chunk.v1|" + name).utf8) }

    /// `inner` is the legacy `[codec][payload]` body. Output: `[2][nonce][ciphertext][tag]`.
    static func sealChunk(_ inner: Data, name: String, keys: BackupKeys) throws -> Data {
        let box = try AES.GCM.seal(inner, using: keys.chunkKey, nonce: AES.GCM.Nonce(),
                                   authenticating: chunkAAD(name))
        guard let combined = box.combined else { throw ChunkedBackupRepository.Failure(message: "Encryption failed.") }
        return Data([encryptedCodec]) + combined
    }

    static func openChunk(_ record: Data, name: String, keys: BackupKeys) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: record.dropFirst())
        return try AES.GCM.open(box, using: keys.chunkKey, authenticating: chunkAAD(name))
    }

    // MARK: Manifest

    struct SealedManifest: Codable {
        let version: Int
        let id: String
        let keyID: String
        let sealed: Data
    }

    private static func manifestAAD(id: String, keyID: String) -> Data {
        Data(("STRAP.manifest.v2|" + id + "|" + keyID).utf8)
    }

    static func sealManifest(_ plain: Data, id: String, keys: BackupKeys) throws -> SealedManifest {
        let box = try AES.GCM.seal(plain, using: keys.manifestKey, authenticating: manifestAAD(id: id, keyID: keys.keyID))
        guard let combined = box.combined else { throw ChunkedBackupRepository.Failure(message: "Encryption failed.") }
        return SealedManifest(version: 2, id: id, keyID: keys.keyID, sealed: combined)
    }

    static func openManifest(_ envelope: SealedManifest, keys: BackupKeys) throws -> Data {
        guard envelope.keyID == keys.keyID else {
            throw ChunkedBackupRepository.Failure(message: "This backup was encrypted with a different key.")
        }
        do {
            let box = try AES.GCM.SealedBox(combined: envelope.sealed)
            return try AES.GCM.open(box, using: keys.manifestKey,
                                    authenticating: manifestAAD(id: envelope.id, keyID: envelope.keyID))
        } catch {
            throw ChunkedBackupRepository.Failure(message: "Backup manifest failed authentication; it was modified or damaged.")
        }
    }
}

// MARK: - Recovery key

/// 256-bit random recovery key shown to the person as grouped Crockford Base32
/// with a 4-byte check so typing mistakes are caught before any decryption.
struct BackupRecoveryKey: Equatable {
    let bytes: Data
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func generate() -> BackupRecoveryKey { BackupRecoveryKey(bytes: BackupCrypto.random(32)) }

    private static func check(_ key: Data) -> Data {
        Data(SHA256.hash(data: Data("STRAP.recovery.check.v1".utf8) + key).prefix(4))
    }

    /// `XXXX-XXXX-...` (58 characters in groups of four).
    var displayString: String {
        let payload = bytes + Self.check(bytes)
        var out = "", buffer = 0, bits = 0
        for byte in payload {
            buffer = (buffer << 8) | Int(byte); bits += 8
            while bits >= 5 { bits -= 5; out.append(Self.alphabet[(buffer >> bits) & 31]) }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { out.append(Self.alphabet[(buffer << (5 - bits)) & 31]) }
        return stride(from: 0, to: out.count, by: 4).map { start in
            let lower = out.index(out.startIndex, offsetBy: start)
            return String(out[lower..<out.index(lower, offsetBy: min(4, out.count - start))])
        }.joined(separator: "-")
    }

    init(bytes: Data) { self.bytes = bytes }

    init(parsing text: String) throws {
        let invalid = ChunkedBackupRepository.Failure(message: "The recovery key is not valid. Check for typing mistakes.")
        var values: [Int] = []
        for scalar in text.uppercased() where scalar != "-" && !scalar.isWhitespace {
            let mapped: Character = (scalar == "O") ? "0" : (scalar == "I" || scalar == "L") ? "1" : scalar
            guard let index = Self.alphabet.firstIndex(of: mapped) else { throw invalid }
            values.append(index)
        }
        guard values.count == 58 else { throw invalid }
        var out = Data(), buffer = 0, bits = 0
        for value in values {
            buffer = (buffer << 5) | value; bits += 5
            if bits >= 8 { bits -= 8; out.append(UInt8((buffer >> bits) & 255)) }
            buffer &= (1 << bits) - 1
        }
        guard out.count == 36, buffer == 0 else { throw invalid }
        let key = out.prefix(32)
        guard Data(out.suffix(4)) == Self.check(Data(key)) else { throw invalid }
        self.bytes = Data(key)
    }
}

// MARK: - Key store

protocol BackupKeyStoring {
    func masterKey() throws -> Data?
    func save(_ key: Data) throws
    func delete() throws
}

#if canImport(Security)
/// Keychain-backed store. `AfterFirstUnlock` lets scheduled backups run while the
/// phone is locked. The item is deliberately not `ThisDeviceOnly` and not iCloud
/// synchronized: it follows an encrypted device backup or direct transfer to a
/// new iPhone, and the recovery key covers every other path.
struct KeychainBackupKeyStore: BackupKeyStoring {
    var service = "app.strap.backup.master-key"
    var account = "repository-default"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    func masterKey() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ChunkedBackupRepository.Failure(message: "Cannot read the backup key from the Keychain (\(status)).")
        }
        return data
    }

    func save(_ key: Data) throws {
        let attributes: [String: Any] = [kSecValueData as String: key,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else {
            throw ChunkedBackupRepository.Failure(message: "Cannot save the backup key to the Keychain (\(status)).")
        }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ChunkedBackupRepository.Failure(message: "Cannot remove the backup key (\(status)).")
        }
    }
}
#endif

// MARK: - Manager

/// Encryption state is "enabled" exactly when the repository holds a key envelope.
///
/// Encryption is never activated automatically and `enable` is refused until a
/// workflow exists that (1) shows the recovery key, (2) makes the person confirm
/// they recorded it, and (3) accepts it again on restore. Until that ships,
/// `recoveryWorkflowShipped` stays false, so no envelope can be created and every
/// backup remains in the compatible unencrypted format. Flip it only together with
/// that workflow; tests opt in explicitly through `recoveryWorkflowAvailable`.
struct BackupEncryptionManager {
    static let recoveryWorkflowShipped = false
    struct Envelope: Codable, Equatable {
        let version: Int
        let keyID: String
        let salt: Data
        let wrappedKey: Data
    }

    let store: BackupKeyStoring
    var recoveryWorkflowAvailable = BackupEncryptionManager.recoveryWorkflowShipped

    static func envelopeURL(_ root: URL) -> URL {
        root.appendingPathComponent("keys", isDirectory: true).appendingPathComponent("key-envelope.json")
    }

    func isEnabled(repositoryRoot root: URL) -> Bool {
        FileManager.default.fileExists(atPath: Self.envelopeURL(root).path)
    }

    func loadEnvelope(repositoryRoot root: URL) throws -> Envelope? {
        guard isEnabled(repositoryRoot: root) else { return nil }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: Self.envelopeURL(root)))
        guard envelope.version == 1 else { throw ChunkedBackupRepository.Failure(message: "Unsupported backup key envelope.") }
        return envelope
    }

    private static func recoveryKEK(_ recovery: BackupRecoveryKey, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: recovery.bytes), salt: salt,
                               info: Data("STRAP.backup.recovery-kek.v1".utf8), outputByteCount: 32)
    }
    private static func envelopeAAD(_ keyID: String) -> Data { Data(("STRAP.envelope.v1|" + keyID).utf8) }

    /// Creates the repository key, stores it in the Keychain, writes the recovery
    /// envelope durably, and returns the recovery key to show exactly once.
    /// Refuses to replace a key that existing encrypted backups depend on.
    func enable(repository: ChunkedBackupRepository) throws -> String {
        guard recoveryWorkflowAvailable else {
            throw ChunkedBackupRepository.Failure(
                message: "Backup encryption is not available until the recovery-key workflow is released.")
        }
        let root = repository.root
        if isEnabled(repositoryRoot: root) {
            let stale = (try? store.masterKey()) == nil && !repository.hasEncryptedSnapshots()
            guard stale else { throw ChunkedBackupRepository.Failure(message: "Backup encryption is already enabled.") }
        }
        let master = BackupCrypto.random(32)
        let keys = try BackupKeys(master: master)
        let recovery = BackupRecoveryKey.generate()
        let salt = BackupCrypto.random(16)
        let wrapped = try AES.GCM.seal(master, using: Self.recoveryKEK(recovery, salt: salt),
                                       authenticating: Self.envelopeAAD(keys.keyID))
        guard let combined = wrapped.combined else { throw ChunkedBackupRepository.Failure(message: "Encryption failed.") }
        let envelope = Envelope(version: 1, keyID: keys.keyID, salt: salt, wrappedKey: combined)
        // Keychain first: if the envelope write then fails nothing is enabled.
        try store.save(master)
        do { try Self.writeEnvelope(envelope, root: root) }
        catch { try? store.delete(); throw error }
        return recovery.displayString
    }

    /// Keys for this repository from the Keychain, or nil when encryption is not
    /// enabled or the Keychain has no key (reinstall / new phone → use `recover`).
    func keys(repositoryRoot root: URL) throws -> BackupKeys? {
        guard let envelope = try loadEnvelope(repositoryRoot: root),
              let master = try store.masterKey() else { return nil }
        let keys = try BackupKeys(master: master)
        guard keys.keyID == envelope.keyID else { return nil }   // Keychain holds a different repository's key.
        return keys
    }

    /// Unwraps the repository key with the recovery key and restores it to the Keychain.
    func recover(repositoryRoot root: URL, recoveryKey text: String) throws -> BackupKeys {
        guard let envelope = try loadEnvelope(repositoryRoot: root) else {
            throw ChunkedBackupRepository.Failure(message: "This backup is not encrypted.")
        }
        let recovery = try BackupRecoveryKey(parsing: text)
        let master: Data
        do {
            let box = try AES.GCM.SealedBox(combined: envelope.wrappedKey)
            master = try AES.GCM.open(box, using: Self.recoveryKEK(recovery, salt: envelope.salt),
                                      authenticating: Self.envelopeAAD(envelope.keyID))
        } catch {
            throw ChunkedBackupRepository.Failure(message: "The recovery key does not match this backup.")
        }
        let keys = try BackupKeys(master: master)
        guard keys.keyID == envelope.keyID else {
            throw ChunkedBackupRepository.Failure(message: "The recovery key does not match this backup.")
        }
        try store.save(master)
        return keys
    }

    private static func writeEnvelope(_ envelope: Envelope, root: URL) throws {
        let fm = FileManager.default
        let url = envelopeURL(root)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = url.appendingPathExtension("partial")
        try? fm.removeItem(at: partial)
        guard fm.createFile(atPath: partial.path, contents: nil) else {
            throw ChunkedBackupRepository.Failure(message: "Cannot write the backup key envelope.")
        }
        do {
            let output = try FileHandle(forWritingTo: partial)
            defer { try? output.close() }
            try output.write(contentsOf: JSONEncoder().encode(envelope))
            try output.synchronize()
        } catch { try? fm.removeItem(at: partial); throw error }
        guard rename(partial.path, url.path) == 0 else {
            try? fm.removeItem(at: partial)
            throw ChunkedBackupRepository.Failure(message: "Cannot publish the backup key envelope.")
        }
        let descriptor = open(url.deletingLastPathComponent().path, O_RDONLY)
        if descriptor >= 0 { _ = fsync(descriptor); close(descriptor) }
    }
}
