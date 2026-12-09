import Foundation

/// Retention for `Caches/sleep-staging-exports`, the folders written by the
/// opt-in staging diagnostics export. Pure file logic, no UI or BandLink
/// dependency, so it can be tested without a device.
///
/// Safety rules:
/// - Deletes only direct children of `root` whose names are UUIDs and that are
///   directories. Anything else in `root` is left alone.
/// - Never deletes a directory listed in `keep` (for example, a folder the
///   person is still sharing). Kept folders do not count toward `keepCount`.
/// - Never follows symbolic links out of `root`.
/// - Orders by modification date, newest first, with path as a tie-break so the
///   result is deterministic.
enum SleepStagingExportCleanup {
    static let defaultKeepCount = 3

    /// Returns the directories removed. Returns [] when `root` does not exist.
    @discardableResult
    static func prune(root: URL,
                      keepCount: Int = defaultKeepCount,
                      keep: Set<URL> = [],
                      fileManager: FileManager = .default) throws -> [URL] {
        guard keepCount >= 0 else { return [] }
        let rootURL = root.standardizedFileURL
        guard fileManager.fileExists(atPath: rootURL.path) else { return [] }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let children = try fileManager.contentsOfDirectory(
            at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])

        var candidates: [(url: URL, date: Date)] = []
        for child in children {
            guard UUID(uuidString: child.lastPathComponent) != nil else { continue }
            let values = try child.resourceValues(forKeys: Set(keys))
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            guard child.standardizedFileURL.deletingLastPathComponent() == rootURL else { continue }
            candidates.append((child.standardizedFileURL, values.contentModificationDate ?? .distantPast))
        }

        let protected = Set(keep.map { $0.standardizedFileURL })
        let ordered = candidates.sorted {
            $0.date != $1.date ? $0.date > $1.date : $0.url.path < $1.url.path
        }

        var retained = 0
        var removed: [URL] = []
        for entry in ordered {
            if protected.contains(entry.url) { continue }
            if retained < keepCount {
                retained += 1
                continue
            }
            try fileManager.removeItem(at: entry.url)
            removed.append(entry.url)
        }
        return removed
    }
}
