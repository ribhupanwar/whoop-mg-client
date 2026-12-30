import Foundation

/// Read-only metadata census; never opens SQLite, hashes raw data, or scans
/// rows. The visible total is an estimate of these sandbox roots, not Apple's
/// system storage figure (app binary, clones, hard links, and OS accounting).
enum LocalStorageInventory {
    enum RootKind: Sendable { case support, documents, caches, temporary }
    struct Root: Sendable {
        let kind: RootKind
        let url: URL
    }
    enum Category: String, CaseIterable, Sendable {
        case history = "History database"
        case historyCompanions = "History transaction files (WAL / SHM)"
        case metrics = "Saved metrics database"
        case captures = "Retained raw captures"
        case legacy = "Legacy history and sleep recovery"
        case forensic = "Recovery / restore evidence"
        case automaticBackups = "Automatic backup repository"
        case pendingBackup = "Saved large-backup preparation"
        case backupExports = "Temporary backup exports"
        case diagnosticExports = "Diagnostic copies / logs"
        case derivedReports = "Generated report cache"
        case other = "Other app files"
    }
    struct Usage: Sendable, Equatable {
        var files = 0
        var logicalBytes: UInt64 = 0
        var allocatedBytes: UInt64? = 0
    }
    struct Report: Sendable {
        let usage: [Category: Usage]
        let complete: Bool
        let entriesVisited: Int
        var logicalBytes: UInt64? {
            var total: UInt64 = 0
            for value in usage.values {
                let (next, overflow) = total.addingReportingOverflow(value.logicalBytes)
                guard !overflow else { return nil }
                total = next
            }
            return total
        }
        var allocatedBytes: UInt64? {
            var total: UInt64 = 0
            for value in usage.values {
                guard let bytes = value.allocatedBytes else { return nil }
                let (next, overflow) = total.addingReportingOverflow(bytes)
                guard !overflow else { return nil }
                total = next
            }
            return total
        }
    }

    static func appRoots(fileManager: FileManager = .default) -> [Root] {
        var roots: [Root] = []
        let locations: [(RootKind, FileManager.SearchPathDirectory)] = [
            (.support, .applicationSupportDirectory), (.documents, .documentDirectory),
            (.caches, .cachesDirectory)
        ]
        for (kind, directory) in locations {
            if let url = fileManager.urls(for: directory, in: .userDomainMask).first {
                roots.append(.init(kind: kind, url: url))
            }
        }
        roots.append(.init(kind: .temporary, url: fileManager.temporaryDirectory))
        return roots
    }

    static func category(kind: RootKind, relative: [String]) -> Category {
        guard let first = relative.first else { return .other }
        switch kind {
        case .support:
            if first == "strap-history-v18.sqlite" { return .history }
            if ["strap-history-v18.sqlite-wal", "strap-history-v18.sqlite-shm",
                "strap-history-v18.sqlite-journal"].contains(first) { return .historyCompanions }
            if ["strap-band-metrics-v1.sqlite", "strap-band-metrics-v1.sqlite-wal",
                "strap-band-metrics-v1.sqlite-shm", "strap-band-metrics-v1.sqlite-journal"].contains(first) { return .metrics }
            if first == "strap-history-v18.json" || first == "sleep-recovery" { return .legacy }
            if first == "daily-backups" { return .automaticBackups }
            if first == "portable-backup-pending" || first.hasPrefix(".portable-preparation-") { return .pendingBackup }
            if first == "quarantine" || first.hasPrefix("recovering-") ||
                first.hasSuffix(".recovery-pending") || first.hasPrefix("restore-") { return .forensic }
        case .documents:
            if first == "captures" { return .captures }
            if first == "ble-diagnostics.log" || first == "ble-diagnostics.log.1" { return .diagnosticExports }
        case .caches:
            if ["activity-diagnostics", "pipeline-diagnostics", "recovery-exports", "sleep-staging-exports"].contains(first) {
                return .derivedReports
            }
        case .temporary:
            if first.hasPrefix("STRAP-backup-") || first.hasPrefix("STRAP-large-backup-") { return .backupExports }
            if first.hasPrefix("restore-preview-") || first.hasPrefix("portable-preview-") { return .forensic }
            if first.hasPrefix("STRAP-diagnostics-") || first.hasPrefix("STRAP-export-operation-") ||
                first.hasPrefix("STRAP-quick-diagnostic-") { return .diagnosticExports }
        }
        return .other
    }

    static func scan(roots: [Root], maximumEntries: Int = 100_000,
                     fileManager: FileManager = .default,
                     shouldContinue: () -> Bool = { true }) -> Report {
        var usage: [Category: Usage] = [:]
        var visited = 0
        var complete = true
        var seenRoots = Set<String>()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey,
            .isSymbolicLinkKey, .fileSizeKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]
        rootsLoop: for root in roots {
            guard shouldContinue(), visited < max(0, maximumEntries) else { complete = false; break }
            do {
                let attributes = try fileManager.attributesOfItem(atPath: root.url.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { complete = false; continue }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                continue
            } catch { complete = false; continue }
            let canonical = root.url.resolvingSymlinksInPath().standardizedFileURL
            let components = canonical.pathComponents
            // Roots should be independent. Don't count nested or repeated roots twice.
            guard !seenRoots.contains(where: {
                canonical.path == $0 || canonical.path.hasPrefix($0 + "/") ||
                    $0.hasPrefix(canonical.path + "/")
            }) else { complete = false; continue }
            seenRoots.insert(canonical.path)
            guard let entries = fileManager.enumerator(at: canonical,
                includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in complete = false; return false }) else {
                complete = false; continue
            }
            for item in entries {
                guard visited < max(0, maximumEntries), shouldContinue() else { complete = false; break rootsLoop }
                visited += 1
                guard let url = item as? URL else { complete = false; continue }
                do {
                    let values = try url.resourceValues(forKeys: keys)
                    guard values.isSymbolicLink != true else {
                        // Report incomplete rather than follow an alias to unrelated data.
                        entries.skipDescendants(); complete = false; continue
                    }
                    if values.isDirectory == true { continue }
                    guard values.isRegularFile == true,
                          let size = values.fileSize, let logical = UInt64(exactly: size) else {
                        complete = false; continue
                    }
                    let path = url.standardizedFileURL.pathComponents
                    guard path.count > components.count,
                          Array(path.prefix(components.count)) == components else { complete = false; continue }
                    let group = category(kind: root.kind, relative: Array(path.dropFirst(components.count)))
                    var value = usage[group] ?? Usage()
                    let (next, overflow) = value.logicalBytes.addingReportingOverflow(logical)
                    guard !overflow else { complete = false; break rootsLoop }
                    value.logicalBytes = next
                    value.files += 1
                    if let old = value.allocatedBytes,
                       let allocated = values.totalFileAllocatedSize ?? values.fileAllocatedSize,
                       let bytes = UInt64(exactly: allocated) {
                        let (sum, overflow) = old.addingReportingOverflow(bytes)
                        value.allocatedBytes = overflow ? nil : sum
                    } else { value.allocatedBytes = nil }
                    usage[group] = value
                } catch { complete = false }
            }
        }
        return .init(usage: usage, complete: complete, entriesVisited: visited)
    }
}
