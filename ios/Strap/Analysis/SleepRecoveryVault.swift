import Foundation
import zlib

/// Append-only evidence of replaced sleep caches, including undecodable bytes.
/// Hash naming makes replay idempotent. Never pruned automatically.
enum SleepRecoveryVault {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sleep-recovery", isDirectory: true)
    }
    static let keys: Set<String> = BandMetricsStorage.legacyKeys
    private static let retainedEvidenceKeys = keys.union(["strap.live.rr.samples.v1"])
    private static let maintenanceLock = NSLock()
    static func preserve(_ data: Data, key: String, directory: URL = directory, compress: Bool = false) throws {
        guard retainedEvidenceKeys.contains(key) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = PersistenceDiagnostics.digest(data)
        let rawURL = directory.appendingPathComponent(key + "-" + digest + ".json")
        let zlibURL = directory.appendingPathComponent(key + "-" + digest + ".json.zlib")
        // Never write a duplicate copy if either raw or compressed entry exists.
        if FileManager.default.fileExists(atPath: rawURL.path) || FileManager.default.fileExists(atPath: zlibURL.path) {
            return
        }
        if compress, let deflated = try? zlibCompress(data) {
            try deflated.write(to: zlibURL, options: .atomic)
        } else {
            try data.write(to: rawURL, options: .atomic)
        }
    }
    struct Candidate: Identifiable {
        let session: SleepSession
        let provenance: String
        var id: String { provenance + ":\(session.sourceStartUnix):\(session.startUnix):\(session.endUnix)" }
    }
    static func candidates(defaults: UserDefaults = .standard, directory: URL = directory) throws -> [Candidate] {
        // Decode one checkpoint at a time. Keep only recoverable sleep sessions,
        // not the original Data or complete decoded capture summaries for the entire vault.
        var result: [Candidate] = []
        func appendCandidates(_ data: Data, provenance: String) {
            guard let summary = try? JSONDecoder().decode(CaptureSummary.self, from: data) else { return }
            // The current evaluation is not a qualified recoverable stage result.
            // Keep complete archived snapshots intact; do not auto-promote pending records.
            let excluded = summary.provisionalHeldWakeSessionIDs
            for session in summary.sleepSessions ?? [] where session.endUnix > session.startUnix && !excluded.contains(session.lifecycleID) {
                result.append(Candidate(session: session, provenance: provenance))
            }
        }
        autoreleasepool {
            if let stored = try? BandMetricsStorage.savedSummary(support: directory.deletingLastPathComponent()) {
                appendCandidates(stored, provenance: "Saved capture summary")
            } else if let data = defaults.data(forKey: "strap.capture.summary.v1") {
                appendCandidates(data, provenance: "Saved capture summary")
            }
        }
        if FileManager.default.fileExists(atPath: directory.path) {
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where url.lastPathComponent.hasPrefix("strap.capture.summary.v1-") {
                try autoreleasepool {
                    let raw = try Data(contentsOf: url)
                    let data = url.pathExtension == "zlib" ? ((try? zlibDecompress(raw)) ?? raw) : raw
                    appendCandidates(data, provenance: url.lastPathComponent)
                }
            }
        }
        return result.sorted { $0.session.endUnix > $1.session.endUnix }
    }

    struct CompactionReport: Equatable {
        var compressedCount = 0
        var deduplicatedCount = 0
        var skippedCount = 0
        var failedCount = 0
        var bytesBefore: Int64 = 0
        var bytesAfter: Int64 = 0
    }

    /// Resumable, fail-closed migration of existing uncompressed `.json` vault
    /// entries to `.json.zlib`. Never removes an original `.json` until the
    /// `.json.zlib` copy decompresses byte-identically to the original.
    /// Non-blocking single-flight lock prevents concurrent compaction races.
    @discardableResult
    static func compactLegacyFiles(directory: URL = directory, cancelled: () -> Bool = { false }) -> CompactionReport {
        var report = CompactionReport()
        guard maintenanceLock.try() else { return report }
        defer { maintenanceLock.unlock() }
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return report
        }
        // Clean only interrupted `.zlib.tmp` staging files from an earlier crash.
        for stale in entries where stale.lastPathComponent.hasSuffix(".json.zlib.tmp") {
            try? fm.removeItem(at: stale)
        }
        for url in entries where url.pathExtension == "json" {
            if cancelled() { break }
            autoreleasepool {
                do {
                    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                        report.skippedCount += 1
                        return
                    }
                    let original = try Data(contentsOf: url)
                    report.bytesBefore += Int64(original.count)
                    let zlibURL = url.appendingPathExtension("zlib")
                    if fm.fileExists(atPath: zlibURL.path) {
                        let existingCompressed = try Data(contentsOf: zlibURL)
                        if (try? zlibDecompress(existingCompressed)) == original {
                            report.bytesAfter += Int64(existingCompressed.count)
                            try fm.removeItem(at: url)
                            report.deduplicatedCount += 1
                            return
                        }
                        // Existing .zlib does not match — preserve both safely.
                        report.bytesAfter += Int64(original.count)
                        report.failedCount += 1
                        return
                    }
                    let deflated = try zlibCompress(original)
                    guard deflated.count < original.count else {
                        report.bytesAfter += Int64(original.count)
                        report.skippedCount += 1
                        return
                    }
                    // Verify exact round-trip before publishing or removing original.
                    guard (try zlibDecompress(deflated)) == original else {
                        report.bytesAfter += Int64(original.count)
                        report.failedCount += 1
                        return
                    }
                    let tmpURL = zlibURL.appendingPathExtension("tmp")
                    try deflated.write(to: tmpURL, options: .atomic)
                    if fm.fileExists(atPath: zlibURL.path) {
                        try? fm.removeItem(at: tmpURL)
                        report.bytesAfter += Int64(original.count)
                        report.skippedCount += 1
                        return
                    }
                    try fm.moveItem(at: tmpURL, to: zlibURL)
                    let check = try Data(contentsOf: zlibURL)
                    guard (try zlibDecompress(check)) == original else {
                        report.bytesAfter += Int64(original.count)
                        report.failedCount += 1
                        return
                    }
                    try fm.removeItem(at: url)
                    report.bytesAfter += Int64(check.count)
                    report.compressedCount += 1
                } catch {
                    report.failedCount += 1
                }
            }
        }
        return report
    }

    private static func zlibCompress(_ data: Data) throws -> Data {
        var length = compressBound(uLong(data.count))
        var out = [UInt8](repeating: 0, count: Int(length))
        let status = data.withUnsafeBytes { src in
            out.withUnsafeMutableBufferPointer { dst in
                compress2(dst.baseAddress!, &length,
                          src.bindMemory(to: UInt8.self).baseAddress!, uLong(data.count), 6)
            }
        }
        guard status == Z_OK else { throw CocoaError(.fileWriteUnknown) }
        return Data(out[0..<Int(length)])
    }

    private static func zlibDecompress(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { inflateEnd(&stream) }
        var out = Data()
        let chunk = 64 * 1024
        var buf = [UInt8](repeating: 0, count: chunk)
        let status: Int32 = data.withUnsafeBytes { src in
            stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            while true {
                let res: Int32 = buf.withUnsafeMutableBufferPointer { dst in
                    stream.next_out = dst.baseAddress
                    stream.avail_out = uInt(chunk)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunk - Int(stream.avail_out)
                if produced > 0 { out.append(buf, count: produced) }
                if res == Z_STREAM_END { return Z_OK }
                if res != Z_OK { return res }
            }
        }
        guard status == Z_OK else { throw CocoaError(.fileReadCorruptFile) }
        return out
    }
}
