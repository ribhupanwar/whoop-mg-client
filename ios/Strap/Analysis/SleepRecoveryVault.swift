import Foundation

/// Append-only evidence of replaced sleep caches, including undecodable bytes.
/// Hash naming makes replay idempotent. Never pruned automatically.
enum SleepRecoveryVault {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sleep-recovery", isDirectory: true)
    }
    static let keys: Set<String> = BandMetricsStorage.legacyKeys
    private static let retainedEvidenceKeys = keys.union(["strap.live.rr.samples.v1"])
    static func preserve(_ data: Data, key: String, directory: URL = directory) throws {
        guard retainedEvidenceKeys.contains(key) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(key + "-" + PersistenceDiagnostics.digest(data) + ".json")
        if !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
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
                    let data = try Data(contentsOf: url)
                    appendCandidates(data, provenance: url.lastPathComponent)
                }
            }
        }
        return result.sorted { $0.session.endUnix > $1.session.endUnix }
    }
}
