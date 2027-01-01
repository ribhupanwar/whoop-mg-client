import Foundation

/// Where an archive merge may do work (HyperSync V5, P0).
///
/// `persistOnly` commits rows to SQLite and never decodes the 72-hour analysis
/// window. `persistAndHydrate` also reloads that window and replaces the
/// in-memory copy, which costs one JSON decode per retained second.
enum HistoryArchiveMergeRoute: Equatable {
    case persistOnly
    case persistAndHydrate
}

/// Pure decision, no I/O. Analysis is already deferred while a historical drain
/// is active, so hydrating on a drain checkpoint produces a window nothing reads
/// before the drain ends. Hydrate only when the UI is in the foreground and no
/// drain is running.
enum HistoryArchiveMergePolicy {
    enum ProjectionAdmission: Equatable { case current, refresh, deferred }

    /// A new durable personal R18 tail needs canonical recalculation even
    /// when replay inserts nothing. Never replace a newer saved projection
    /// from missing or older raw data; no quality or completeness inference.
    static func projectionAdmission(verifiedTail: Int?, publishedTail: Int?,
                                    hasSavedMetrics: Bool, missingCanonicalDay: Bool,
                                    outdatedStressModel: Bool) -> ProjectionAdmission {
        guard let tail = verifiedTail else { return hasSavedMetrics ? .deferred : .current }
        if let publishedTail, publishedTail > tail { return .deferred }
        if publishedTail != tail || missingCanonicalDay || outdatedStressModel { return .refresh }
        return .current
    }

    /// The completion receipt survives a process restart. Reject non-finite
    /// or unrepresentable elapsed times rather than trapping on a corrupt
    /// preference or certifying it. A representable negative elapsed time
    /// remains valid after a system wall-clock correction.
    static func publicationElapsedMilliseconds(since completedAt: Date, now: Date = Date()) -> Int? {
        Int(exactly: (now.timeIntervalSince(completedAt) * 1000).rounded(.towardZero))
    }

    /// Admission to hydrate is not permission to publish indefinitely. A
    /// warning can arrive while the archive queue is reading the extended
    /// upgrade window. Keep the committed rows and defer that result instead
    /// of immediately replacing the buffer that memory relief released.
    static func mayInstallHydratedWindow(requestedSeconds: Int, steadyWindowSeconds: Int,
                                         extendedHydrationWithheld: Bool) -> Bool {
        !extendedHydrationWithheld || requestedSeconds <= steadyWindowSeconds
    }

    static func route(foregroundActive: Bool, drainActive: Bool,
                      canonicalWorkerActive: Bool = false) -> HistoryArchiveMergeRoute {
        (foregroundActive && !drainActive && !canonicalWorkerActive) ? .persistAndHydrate : .persistOnly
    }
}
