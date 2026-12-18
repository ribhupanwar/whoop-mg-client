import Foundation
import CryptoKit

/// Explicit, local research import. Reassemble original data-characteristic
/// chunks and verify the envelope CRCs before retaining non-V18 records.
/// Frame mirrors do not independently establish CRC validity. Never feeds
/// the biometric pipeline or the history acknowledgement frontier.
enum RevisionEvidenceReplay {
    static let dataCharacteristic = "fd4b0005-cce1-4033-93ce-002d5875f58a"
    // Recognition in the app binary is not a decoded Gen5 payload. Legacy
    // WHOOP 4 V9/V12/V24/V25 and R10/R11 maps cannot be assumed on this wire.
    private static let decodedLayoutRevisions: Set<UInt8> = [16, 17, 20, 21, 22, 26]
    private static let maximumLineBytes = 1_048_576
    private static let maximumHexBytes = 131_070

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Report: Codable, Equatable, Sendable {
        var eligibleFiles = 0
        var scannedFiles = 0
        var unchangedFiles = 0
        var changedFiles = 0
        var cancelled = false
        var observedByRevision: [Int: Int] = [:]
        var structurallyDecodedByRevision: [Int: Int] = [:]
        var insertedByRevision: [Int: Int] = [:]
        var unsupportedByRevision: [Int: Int] = [:]
        var invalidEnvelopes = 0
        var unverifiedResearchMirrors = 0
        var reassemblyBadFrames = 0
        var reassemblyDroppedBytes = 0
        var oversizedRows = 0
        var supplementalInsertedByType: [Int: Int] = [:]
        var supplementalObservedByType: [Int: Int] = [:]
        var archivedAnalysis: ArchivedSensorResearch.Report? = nil
        var insertedCount: Int { insertedByRevision.values.reduce(0, +) }
    }

    // Do not pool captures from potentially different bands. The source is
    // local, stable for a canonical file path and never a serial/peripheral UUID.
    static func sourceKey(for file: URL) -> String {
        let digest = SHA256.hash(data: Data(file.standardizedFileURL.resolvingSymlinksInPath().path.utf8))
        return "capture:" + digest.map { String(format: "%02x", $0) }.joined()
    }

    static func checkpointKey(for file: URL) -> String {
        // Version bump ensures previously indexed captures gain live routes (HEAD/main).
        // #525: revisit previous captures to index formerly unsupported revisions.
        "research-revision-isolated-v4:" + sourceKey(for: file)
    }

    static func replay(directory: URL, database: HistoryDatabase, now: Date = Date(),
                       onlyFile: URL? = nil, includeOlder: Bool = false,
                       maximumFiles: Int = 16, minimumStableAge: TimeInterval = 0,
                       shouldContinue: () -> Bool = { true }) throws -> Report {
        var report = Report()
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else { return report }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        func fingerprint(_ v: URLResourceValues) -> String? {
            guard let size = v.fileSize, let modified = v.contentModificationDate else { return nil }
            return "\(size):\(modified.timeIntervalSince1970)"
        }
        try database.prepareSupplementalRoutes()
        let files: [URL]
        if let onlyFile {
            guard onlyFile.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
                throw Failure(message: "Capture outside archive directory")
            }
            files = [onlyFile]
        } else {
            files = try manager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        }
        for file in files.sorted(by: { $0.lastPathComponent > $1.lastPathComponent })
            where file.pathExtension.lowercased() == "jsonl" {
            guard shouldContinue() else { report.cancelled = true; break }
            let before = try file.resourceValues(forKeys: keys)
            guard before.isRegularFile == true, before.isSymbolicLink != true,
                  let modified = before.contentModificationDate,
                  modified <= now.addingTimeInterval(-minimumStableAge),
                  (includeOlder || onlyFile != nil || modified >= now.addingTimeInterval(-7 * 86_400)),
                  let signature = fingerprint(before) else { continue }
            report.eligibleFiles += 1
            let key = checkpointKey(for: file)
            if try database.metadata(key) == signature {
                report.unchangedFiles += 1
                continue
            }
            if report.scannedFiles >= max(1, min(64, maximumFiles)) { break }
            report.scannedFiles += 1
            guard try scan(file: file, database: database, report: &report,
                           shouldContinue: shouldContinue) else {
                report.cancelled = true
                break
            }
            var fresh = file
            fresh.removeAllCachedResourceValues()
            let after = try fresh.resourceValues(forKeys: keys)
            if fingerprint(after) == signature {
                try database.markRawReplayComplete(key: key, fingerprint: signature)
            } else {
                // A live writer may have appended during the scan. Batches are
                // idempotent; re-read the changing file on the next explicit run.
                report.changedFiles += 1
            }
        }
        return report
    }

    private static func scan(file: URL, database: HistoryDatabase, report: inout Report,
                             shouldContinue: () -> Bool) throws -> Bool {
        let source = sourceKey(for: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var activeParser = FrameReassembler()
        var parserResetPending = false
        var pending = Data()
        var discardingLongRow = false
        var batch: [[UInt8]] = []
        batch.reserveCapacity(128)
        var supplemental: [SupplementalRoutes.Record] = []
        var supplementalOrdinal = 0

        func flushSupplemental(_ result: inout Report) throws {
            for (type, records) in Dictionary(grouping: supplemental, by: { Int($0.bytes[0]) }) {
                result.supplementalInsertedByType[type, default: 0] +=
                    try database.commitSupplementalRoutes(source: source, records: records)
            }
            supplemental.removeAll(keepingCapacity: true)
        }

        func flush(_ result: inout Report) throws {
            // Existing DB API caps every transaction at 256 records and 1 MiB.
            // 128 * 4096 remains within both limits. Keep counts by revision.
            for (revision, records) in Dictionary(grouping: batch, by: { Int($0[1]) }) {
                result.insertedByRevision[revision, default: 0] +=
                    try database.commitResearchRevisionEvidence(source: source, frames: records)
            }
            batch.removeAll(keepingCapacity: true)
        }

        func accept(_ line: Data, result: inout Report) throws {
            guard !line.isEmpty, line.count <= maximumLineBytes,
                  let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            if let mirror = row["frame"] as? [String: Any],
               let hex = mirror["inner"] as? String,
               let header = decodeHex(String(hex.prefix(4))), header.count == 2,
               header[0] == 0x2f, header[1] != 18 {
                result.unverifiedResearchMirrors += 1
            }
            guard let uuid = row["uuid"] as? String,
                  uuid.lowercased() == dataCharacteristic,
                  let hex = row["chunk"] as? String else { return }
            // Invalid raw chunks break continuity; never join their neighbors.
            guard let bytes = decodeHex(hex) else {
                parserResetPending = true
                return
            }
            if parserResetPending {
                result.reassemblyBadFrames += activeParser.badFrames
                result.reassemblyDroppedBytes += activeParser.droppedBytes + activeParser.pending
                activeParser = FrameReassembler()
                parserResetPending = false
            }
            for inner in activeParser.feed(bytes) {
                if SupplementalRoutes.accepts(inner) {
                    supplementalOrdinal += 1
                    result.supplementalObservedByType[Int(inner[0]), default: 0] += 1
                    supplemental.append(.init(ordinal: supplementalOrdinal, bytes: inner))
                    if supplemental.count >= 16 { try flushSupplemental(&result) }
                    continue
                }
                guard inner.count >= 2, inner[0] == 0x2f, inner[1] != 18 else { continue }
                let revision = Int(inner[1])
                guard (13...4096).contains(inner.count),
                      let header = V18Decoder.header(of: inner), header.subsecQ15 < 32768 else {
                    result.invalidEnvelopes += 1
                    continue
                }
                // Historical revisions without a Gen5 layout are indexed byte-for-byte,
                // including recognized legacy identifiers and R28. No decoder
                // or physiology is inferred from a shared envelope.
                if !decodedLayoutRevisions.contains(inner[1]) {
                    result.unsupportedByRevision[revision, default: 0] += 1
                }
                result.observedByRevision[revision, default: 0] += 1
                if structurallyDecoded(inner) {
                    result.structurallyDecodedByRevision[revision, default: 0] += 1
                }
                batch.append(inner)
                if batch.count >= 128 { try flush(&result) }
            }
        }

        while shouldContinue() {
            let block = try autoreleasepool { try handle.read(upToCount: 64 * 1024) ?? Data() }
            if block.isEmpty {
                if !discardingLongRow { try accept(pending, result: &report) }
                try flush(&report)
                try flushSupplemental(&report)
                report.reassemblyBadFrames += activeParser.badFrames
                report.reassemblyDroppedBytes += activeParser.droppedBytes + activeParser.pending
                return true
            }
            try autoreleasepool {
                pending.append(block)
                var start = pending.startIndex
                for index in pending.indices where pending[index] == 0x0a {
                    if discardingLongRow {
                        discardingLongRow = false
                    } else if index - start > maximumLineBytes {
                        report.oversizedRows += 1
                        parserResetPending = true
                    } else {
                        try accept(Data(pending[start..<index]), result: &report)
                    }
                    start = pending.index(after: index)
                }
                if start != pending.startIndex { pending.removeSubrange(pending.startIndex..<start) }
                if pending.count > maximumLineBytes {
                    if !discardingLongRow { report.oversizedRows += 1 }
                    discardingLongRow = true
                    parserResetPending = true
                    pending.removeAll(keepingCapacity: false)
                }
            }
        }
        report.reassemblyBadFrames += activeParser.badFrames
        report.reassemblyDroppedBytes += activeParser.droppedBytes + activeParser.pending
        return false
    }

    static func structurallyDecoded(_ inner: [UInt8]) -> Bool {
        guard inner.count >= 2, inner[0] == 0x2f else { return false }
        switch inner[1] {
        case 16: return MGRawECGPacket.decodeVerifiedInner(inner) != nil
        case 17: return MGEcgPacket.decodeVerifiedInner(inner) != nil
        case 20: return Gen5V20Record.decode(inner) != nil
        case 21: return Gen5IMUBuffer.decode(inner) != nil
        case 22: return Gen5V22Record.decode(inner)?.hasKnownLayout == true
        case 26: return Gen5V26Record.decode(inner) != nil
        default: return false // retained as opaque research evidence
        }
    }

    private static func decodeHex(_ text: String) -> [UInt8]? {
        let count = text.utf8.count
        guard count > 0, count <= maximumHexBytes, count.isMultiple(of: 2) else { return nil }
        let chars = Array(text.utf8)
        func nibble(_ x: UInt8) -> UInt8? {
            switch x {
            case 48...57: return x - 48
            case 65...70: return x - 55
            case 97...102: return x - 87
            default: return nil
            }
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count / 2)
        for i in stride(from: 0, to: count, by: 2) {
            guard let high = nibble(chars[i]), let low = nibble(chars[i + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }
}
