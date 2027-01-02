import Foundation
import CryptoKit

/// Disconnected byte-copy foundation for ordinary backup members. The input
/// size and optional preexisting digest come from a separate admitted owner.
/// This does not open a path, create a file, or confer backup/cleanup authority.
/// Read/consume/check callbacks are synchronous and nonauthorizing. A caller
/// must independently verify native protection/exclusion, creator identity,
/// source identity, capacity, and terminal held-byte equality before use.
enum BackupOrdinaryByteCopy {
    static let chunkBytes = 256 * 1024

    struct Fingerprint: Equatable, Sendable {
        let bytes: Int64
        let sha256: String
    }

    enum Failure: LocalizedError {
        case budget, malformedIdentity, incomplete, changed
        var errorDescription: String? {
            switch self {
            case .budget: return "Backup file exceeds supported copy limits."
            case .malformedIdentity: return "Backup file identity could not be verified."
            case .incomplete: return "Backup file could not be read completely."
            case .changed: return "Backup file contents changed during copy."
            }
        }
    }

    /// Require exact declared length, explicit EOF, and verified existing
    /// digest when one is available. No extra bytes reach the sink. The
    /// fingerprint describes the bytes supplied, not durable sink state.
    static func stream(expectedBytes: Int64, maximumBytes: Int64,
                       expectedSHA256: String? = nil,
                       read: (Int) throws -> Data,
                       consume: (Data) throws -> Void,
                       check: () throws -> Void = {}) throws -> Fingerprint {
        guard expectedBytes >= 0, maximumBytes >= expectedBytes,
              maximumBytes <= Int64(PortableChunkedBackup.maximumLogicalBytes)
        else { throw Failure.budget }
        if let expectedSHA256 {
            guard expectedSHA256.utf8.count == 64, expectedSHA256.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) else { throw Failure.malformedIdentity }
        }
        var count: Int64 = 0
        var hash = SHA256()
        while count < expectedBytes {
            try check()
            try autoreleasepool {
                let maximum = Int(min(Int64(chunkBytes), expectedBytes - count))
                let piece = try read(maximum)
                guard !piece.isEmpty, piece.count <= maximum else { throw Failure.incomplete }
                try check()
                hash.update(data: piece)
                try consume(piece)
                count += Int64(piece.count)
            }
        }
        try check()
        // Terminal input boundary: a late append/extra byte is not admitted.
        let eof = try autoreleasepool { try read(1).isEmpty }
        guard eof else { throw Failure.changed }
        try check()
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        if let expectedSHA256, digest != expectedSHA256 { throw Failure.changed }
        return .init(bytes: count, sha256: digest)
    }
}
