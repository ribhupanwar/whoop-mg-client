import Foundation

/// Diagnostic comparison of two reported Type 51/52 count layouts.
/// The caller supplies a CRC-validated format-1 inner. Neither an exact
/// span nor the earlier report of a second layout establishes semantics.
/// No sample extraction, scaling, timestamp inference or routing occurs.
struct DedicatedIMUWireEvidence: Equatable, Codable {
    struct Span: Equatable {
        let accelerometerCount: Int
        let gyroscopeCount: Int
        let sampleStart: Int
        let sampleEnd: Int
        let alignmentByteCount: Int
    }

    enum Match: String, Equatable {
        case primaryOnly, alternateOnly, both, neither
    }

    struct Inspection: Equatable {
        let primary: Span?
        let alternate: Span?

        var match: Match {
            switch (primary, alternate) {
            case (.some, .some): return .both
            case (.some, .none): return .primaryOnly
            case (.none, .some): return .alternateOnly
            case (.none, .none): return .neither
            }
        }
    }

    struct Counts: Equatable, Codable {
        var observed = 0
        var primaryOnly = 0
        var alternateOnly = 0
        var both = 0
        var neither = 0
        // Host wall-clock receipt of an accepted raw candidate only.
        // This is never a band sample timestamp or a freshness estimate.
        var lastAcceptedPhoneUnix: Int?

        mutating func record(_ match: Match) {
            observed += 1
            switch match {
            case .primaryOnly: primaryOnly += 1
            case .alternateOnly: alternateOnly += 1
            case .both: both += 1
            case .neither: neither += 1
            }
        }

        var summary: String {
            "\(observed) observed; 16/18 only \(primaryOnly), 20/22 only \(alternateOnly), both \(both), neither \(neither)"
        }
    }

    private(set) var type51 = Counts()
    private(set) var type52 = Counts()

    private static func span(_ inner: [UInt8], countOffset: Int) -> Span? {
        let start = countOffset + 4
        guard inner.count >= start, inner.count <= 65_520 else { return nil }
        func word(_ i: Int) -> Int { Int(inner[i]) | (Int(inner[i + 1]) << 8) }
        let a = word(countOffset), g = word(countOffset + 2)
        guard a > 0 || g > 0 else { return nil }
        let available = inner.count - start
        guard a <= available / 6, g <= (available - 6 * a) / 6 else { return nil }
        let end = start + 6 * (a + g)
        let aligned = (end + 3) / 4 * 4
        guard aligned == inner.count else { return nil }
        return Span(accelerometerCount: a, gyroscopeCount: g, sampleStart: start,
                    sampleEnd: end, alignmentByteCount: aligned - end)
    }

    static func inspect(_ inner: [UInt8]) -> Inspection? {
        guard let type = inner.first, type == 51 || type == 52 else { return nil }
        return Inspection(primary: span(inner, countOffset: 16), alternate: span(inner, countOffset: 20))
    }

    mutating func record(_ inner: [UInt8]) {
        guard let inspection = Self.inspect(inner) else { return }
        if inner[0] == 51 { type51.record(inspection.match) }
        else { type52.record(inspection.match) }
    }

    mutating func noteAccepted(packetType: UInt8, receivedAtUnix: Int) {
        if packetType == 51 { type51.lastAcceptedPhoneUnix = receivedAtUnix }
        else if packetType == 52 { type52.lastAcceptedPhoneUnix = receivedAtUnix }
    }
}
