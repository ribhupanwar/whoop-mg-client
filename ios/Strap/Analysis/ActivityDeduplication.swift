import Foundation

/// Removes genuine duplicate band-detected sessions without discarding
/// legitimate consecutive activities or differently typed activities that
/// merely share clock time. Manual and live records are separate stores and
/// never pass through this function.
enum ActivityDeduplication {
    static func deduplicate(_ sessions: [ActivitySession]) -> [ActivitySession] {
        let ordered = sessions.sorted {
            ($0.startUnix, $0.endUnix, $0.kind) < ($1.startUnix, $1.endUnix, $1.kind)
        }
        var result: [ActivitySession] = []
        for candidate in ordered {
            if let index = result.firstIndex(where: { isDuplicate($0, candidate) }) {
                if prefers(candidate, over: result[index]) { result[index] = candidate }
            } else {
                result.append(candidate)
            }
        }
        return result.sorted { $0.startUnix < $1.startUnix }
    }

    /// Same start means the same identity (ActivitySession.id is startUnix).
    /// Otherwise a duplicate needs the same kind and at least half of the
    /// shorter session overlapped. End instants are inclusive.
    static func isDuplicate(_ a: ActivitySession, _ b: ActivitySession) -> Bool {
        if a.startUnix == b.startUnix { return true }
        guard a.kind == b.kind else { return false }
        let overlap = min(a.endUnix, b.endUnix) - max(a.startUnix, b.startUnix) + 1
        guard overlap > 0 else { return false }
        return overlap * 2 >= min(a.durationS, b.durationS)
    }

    /// Prefer the session carrying more measured evidence, then more steps,
    /// then the longer window. Ties keep the earlier-sorted session.
    private static func prefers(_ candidate: ActivitySession, over existing: ActivitySession) -> Bool {
        func quality(_ session: ActivitySession) -> (Int, Int, Int) {
            let evidence = (session.meanHR != nil ? 1 : 0) + (session.maxHR != nil ? 1 : 0)
                + (session.strain != nil ? 1 : 0)
            return (evidence, session.steps, session.durationS)
        }
        return quality(candidate) > quality(existing)
    }
}
