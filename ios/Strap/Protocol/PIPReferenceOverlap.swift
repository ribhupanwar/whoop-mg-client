import Foundation

/// Bounded comparison of the shared PIP ring footprint in reference firmware
/// 50.41.1.0. Caller validates transport and scopes the ledger to one device.
/// No metric, archive deduplication, clock correction, or firmware identity.
struct PIPReferenceOverlap: Equatable {
    enum Route: Equatable { case r26, r22Tag5 }

    struct Origin: Hashable {
        let secondsRaw: UInt32
        let subsecondsRaw: UInt16
    }

    struct Observation: Equatable {
        let route: Route
        let origin: Origin
        let sharedBytes: [UInt8]
    }

    private struct Entry: Equatable {
        var r26: [UInt8]?
        var tag5: [UInt8]?
        var conflicting = false

        mutating func record(_ observation: Observation) {
            switch observation.route {
            case .r26:
                if let r26 { conflicting = conflicting || r26 != observation.sharedBytes }
                else { r26 = observation.sharedBytes }
            case .r22Tag5:
                if let tag5 { conflicting = conflicting || tag5 != observation.sharedBytes }
                else { tag5 = observation.sharedBytes }
            }
        }
    }

    struct Coverage: Equatable {
        var exactPairs = 0
        var differentPairs = 0
        var conflictingOrigins = 0
        var r26Only = 0
        var tag5Only = 0
    }

    private let capacity: Int
    private var origins: [Origin] = []
    private var entries: [Origin: Entry] = [:]
    private(set) var evictedOrigins = 0
    private(set) var r26Observations = 0
    private(set) var tag5Observations = 0

    init(capacity: Int = 128) {
        self.capacity = min(512, max(1, capacity))
    }

    /// Only the intersection of fields copied by the two reference writers.
    /// Excludes outer sequence, wrapper flags/time, padding and opaque tail.
    static func inspect(_ inner: [UInt8]) -> Observation? {
        let route: Route
        let shared: [UInt8]
        if inner.count == 76, inner[0] == 47, inner[1] == 26 {
            route = .r26
            shared = Array(inner[7..<75])
        } else if inner.count == 176, inner[0] == 47, inner[1] == 22,
                  inner[13] == 5, inner[14] == 0 {
            route = .r22Tag5
            shared = Array(inner[15..<83])
        } else {
            return nil
        }
        func u16(_ i: Int) -> UInt16 {
            UInt16(shared[i]) | UInt16(shared[i + 1]) << 8
        }
        let seconds = UInt32(u16(0)) | UInt32(u16(2)) << 16
        return Observation(route: route, origin: Origin(secondsRaw: seconds,
            subsecondsRaw: u16(4)), sharedBytes: shared)
    }

    /// FIFO by distinct raw origin. Repeated records cannot expand the cache
    /// or inflate its pair counts. No lifetime-unique claim after eviction.
    mutating func record(_ inner: [UInt8]) {
        guard let observation = Self.inspect(inner) else { return }
        switch observation.route {
        case .r26: r26Observations += 1
        case .r22Tag5: tag5Observations += 1
        }
        let key = observation.origin
        if entries[key] == nil {
            if origins.count == capacity {
                entries.removeValue(forKey: origins.removeFirst())
                evictedOrigins += 1
            }
            origins.append(key)
        }
        var entry = entries[key] ?? Entry()
        entry.record(observation)
        entries[key] = entry
    }

    /// Counts refer only to retained raw origins, not independent samples.
    /// A disagreement within either route quarantines the origin; no winner.
    var coverage: Coverage {
        var result = Coverage()
        for entry in entries.values {
            if entry.conflicting { result.conflictingOrigins += 1 }
            else if let a = entry.r26, let b = entry.tag5 {
                if a == b { result.exactPairs += 1 }
                else { result.differentPairs += 1 }
            } else if entry.r26 != nil { result.r26Only += 1 }
            else if entry.tag5 != nil { result.tag5Only += 1 }
        }
        return result
    }
}
