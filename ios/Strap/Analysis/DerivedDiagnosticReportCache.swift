import Foundation

/// Reuse only exact, immutable generated JSON report bytes in their existing
/// Caches directories. No removal, migration, or changes to raw evidence,
/// backup ZIPs, recovery journals, or prior reports. The app issues a share
/// URL only after a successful exclusive write, or an exact stable read.
enum DerivedDiagnosticReportCache {
    enum Kind: String { case activity = "activity-diagnostics", pipeline = "pipeline-diagnostics", recovery = "recovery-exports" }
    private static let activityLock = NSLock()
    private static let pipelineLock = NSLock()
    private static let recoveryLock = NSLock()

    private static func lock(for kind: Kind) -> NSLock {
        switch kind {
        case .activity: return activityLock
        case .pipeline: return pipelineLock
        case .recovery: return recoveryLock
        }
    }

    private struct Identity: Equatable {
        let bytes: Int
        let modified: Date
        let inode: UInt64
        let device: UInt64
    }

    private static func identity(_ url: URL, fileManager: FileManager) throws -> Identity {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, let bytes = Int(exactly: size.int64Value), bytes >= 0,
              let modified = attributes[.modificationDate] as? Date,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let device = attributes[.systemNumber] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
        return .init(bytes: bytes, modified: modified, inode: inode.uint64Value, device: device.uint64Value)
    }

    private static func validPrefix(_ prefix: String, kind: Kind) -> Bool {
        switch kind {
        case .activity: return prefix == "activity-decisions"
        case .pipeline: return prefix == "raw-pipeline-diagnostics"
        case .recovery:
            return prefix.range(of: "^recovery-[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil
        }
    }

    private static func exactBytes(_ url: URL, data: Data, fileManager: FileManager) throws -> Bool {
        let before = try identity(url, fileManager: fileManager)
        guard before.bytes == data.count else { return false }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var offset = 0
        while offset < data.count {
            guard let chunk = try file.read(upToCount: min(256 * 1024, data.count - offset)), !chunk.isEmpty,
                  data[(data.startIndex + offset)..<(data.startIndex + offset + chunk.count)].elementsEqual(chunk) else { return false }
            offset += chunk.count
        }
        return try identity(url, fileManager: fileManager) == before
    }

    /// No overwrite or unlink even on collision, error, or interruption. A
    /// failed exclusive cache write is never returned as a successful export;
    /// any partial/unrelated bytes at that name remain untouched on retry.
    static func write(_ data: Data, kind: Kind, prefix: String, directory: URL,
                      fileManager: FileManager = .default) throws -> URL {
        // Pipeline export is synchronous; it must never queue behind a
        // detached activity or recovery report's potentially large file I/O.
        let ownerLock = lock(for: kind)
        ownerLock.lock(); defer { ownerLock.unlock() }
        guard validPrefix(prefix, kind: kind), directory.lastPathComponent == kind.rawValue else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        guard try fileManager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteUnknown)
        }
        let target = directory.appendingPathComponent(prefix + "-sha256-" + PersistenceDiagnostics.digest(data) + ".json")
        if (try? exactBytes(target, data: data, fileManager: fileManager)) == true { return target }
        do {
            // Exclusive creation avoids a check-then-replace rename. The
            // file is not exposed through the app's share UI before completion.
            try data.write(to: target, options: [.withoutOverwriting, .completeFileProtection])
            return target
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
            // Some volumes do not permit alternate spellings even when an
            // alternate read fails. Never overwrite an existing conflicting
            // file (including a symbolic link). A new unique copy is safe.
            let unique = directory.appendingPathComponent(prefix + "-" + UUID().uuidString + ".json")
            try data.write(to: unique, options: [.withoutOverwriting, .completeFileProtection])
            return unique
        }
    }
}
