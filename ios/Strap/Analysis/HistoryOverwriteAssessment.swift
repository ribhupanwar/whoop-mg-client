import Foundation

/// Read-only ring-overwrite assessment (HyperSync V4 diagnostic).
///
/// Mirrors whoop/history_integrity.py. It compares the strap's banked oldest
/// record with the host's durable frontier and never issues commands, changes
/// ACKs, or alters stored samples. PROBABLE_OVERWRITE means the interval may have
/// been trimmed before acknowledgement. It is not proof of loss.
enum HistoryOverwriteVerdict: String, Equatable {
    case noRange = "no_range"
    case clockImplausible = "clock_implausible"
    case inconsistent
    case noHostFrontier = "no_host_frontier"
    case contiguous
    case probableOverwrite = "probable_overwrite"
}

struct HistoryOverwriteAssessment: Equatable {
    let verdict: HistoryOverwriteVerdict
    let missingStartUnix: Int?
    let missingEndUnix: Int?
    let wrapAdvanced: Bool
}

enum HistoryOverwriteAssessor {
    static let minPlausibleUnix = 1_600_000_000
    static let maxPlausibleUnix = 2_500_000_000
    static let defaultToleranceSeconds = 300

    static func assess(
        oldestUnix: Int?,
        newestUnix: Int?,
        wrapCount: Int,
        previousWrapCount: Int?,
        hostDurableNewestUnix: Int?,
        toleranceSeconds: Int = defaultToleranceSeconds
    ) -> HistoryOverwriteAssessment {
        let wrapAdvanced = previousWrapCount.map { wrapCount > $0 } ?? false

        guard let oldest = oldestUnix, let newest = newestUnix else {
            return HistoryOverwriteAssessment(verdict: .noRange, missingStartUnix: nil,
                                              missingEndUnix: nil, wrapAdvanced: false)
        }
        guard isPlausible(oldest), isPlausible(newest) else {
            return HistoryOverwriteAssessment(verdict: .clockImplausible, missingStartUnix: nil,
                                              missingEndUnix: nil, wrapAdvanced: wrapAdvanced)
        }
        guard newest >= oldest else {
            return HistoryOverwriteAssessment(verdict: .inconsistent, missingStartUnix: nil,
                                              missingEndUnix: nil, wrapAdvanced: wrapAdvanced)
        }
        guard let frontier = hostDurableNewestUnix else {
            return HistoryOverwriteAssessment(verdict: .noHostFrontier, missingStartUnix: nil,
                                              missingEndUnix: nil, wrapAdvanced: wrapAdvanced)
        }
        if oldest > frontier + toleranceSeconds {
            return HistoryOverwriteAssessment(verdict: .probableOverwrite, missingStartUnix: frontier,
                                              missingEndUnix: oldest, wrapAdvanced: wrapAdvanced)
        }
        return HistoryOverwriteAssessment(verdict: .contiguous, missingStartUnix: nil,
                                          missingEndUnix: nil, wrapAdvanced: wrapAdvanced)
    }

    private static func isPlausible(_ unix: Int) -> Bool {
        (minPlausibleUnix...maxPlausibleUnix).contains(unix)
    }
}
