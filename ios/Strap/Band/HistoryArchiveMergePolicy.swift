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
    static func route(foregroundActive: Bool, drainActive: Bool) -> HistoryArchiveMergeRoute {
        (foregroundActive && !drainActive) ? .persistAndHydrate : .persistOnly
    }
}
