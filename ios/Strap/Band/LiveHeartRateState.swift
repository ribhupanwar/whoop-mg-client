import Foundation

/// Live presentation accepts only current-connection, recent sensor packets.
/// Archive samples and ATT read/write acknowledgements are never live samples.
enum LiveHeartRateState {
    static let freshnessSeconds: TimeInterval = 8
    enum Recovery: Equatable { case wait, rearm, reconnect, unavailable }

    static func fresh(_ bpm: Int?, receivedAt: Date?, connected: Bool, now: Date) -> Int? {
        guard connected, let bpm, (25...230).contains(bpm), let receivedAt else { return nil }
        let age = now.timeIntervalSince(receivedAt)
        return age >= 0 && age <= freshnessSeconds ? bpm : nil
    }

    static func recovery(now: Date, connectedAt: Date?, receivedAt: Date?,
                         lastAttempt: Date?, attempts: Int, reconnects: Int,
                         protectsHistoryLink: Bool = false) -> Recovery {
        guard let origin = receivedAt ?? connectedAt else { return .wait }
        guard now.timeIntervalSince(origin) >= 30,
              lastAttempt.map({ now.timeIntervalSince($0) >= 45 }) ?? true else { return .wait }
        guard !protectsHistoryLink else { return .wait }
        if attempts < 4 { return .rearm }
        return reconnects < 2 ? .reconnect : .unavailable
    }

    /// Fixed 40–180 display scale; padding keeps the endpoint inside its frame.
    static func indicatorFraction(bpm: Int) -> Double {
        min(1, max(0, (Double(bpm) - 40) / 140))
    }
}

// Test-only helper for constructing Type-40 envelopes.
#if DEBUG
extension Type40HeartRate {
    static func mock(wearing: Bool, bpm: Int, rrMS: [Int]) -> Envelope {
        let rrCount = UInt8(min(rrMS.count, 4))
        var inner: [UInt8] = [0x28, 2] // packet type, revision
        inner.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // strap unix (placeholder)
        inner.append(contentsOf: [0x00, 0x00]) // subsec q15
        inner.append(UInt8(bpm))
        inner.append(UInt8(min(rrMS.count, 4)))
        for rr in rrMS.prefix(4) {
            inner.append(contentsOf: [UInt8(rr & 0xFF), UInt8((rr >> 8) & 0xFF)])
        }
        inner.append(wearing ? 1 : 0) // wearing flag
        inner.append(0) // location raw
        return parseEnvelope(inner)!
    }
}
#endif

enum Type40HeartRate {
    struct Reading: Equatable { let bpm: Int; let rrMS: [Int] }

    /// Full Gen5 Type-40 (`0x28`) packet envelope (revisions 1 and 2).
    /// Layout (inner-relative):
    ///   [0]    packet type `0x28`
    ///   [1]    revision (observed `2` on current Gen5/MG)
    ///   [2..5] strap unix seconds (u32 LE)
    ///   [6..7] strap subseconds in 1/32768 s (u16 LE)
    ///   [8]    HR BPM (25...230 valid; 0 when off-wrist / acquiring)
    ///   [9]    RR count (0...4)
    ///   [10..<18] up to 4 RR slots (u16 LE milliseconds)
    ///   [18]   wearing flag (`1` on-wrist, `0` off-body; optional on short frames)
    ///   [19]   garment/body location (rev 2+; optional)
    struct Envelope: Equatable {
        let revision: UInt8
        let strapUnix: UInt32?
        let subsecQ15: UInt16?
        let bpm: Int
        let rrMS: [Int]
        let wearing: Bool?
        let locationRaw: UInt8?

        var hasValidHR: Bool { (25...230).contains(bpm) }
    }

    static func parseEnvelope(_ inner: [UInt8]) -> Envelope? {
        guard inner.first == 0x28, inner.count > 8 else { return nil }
        let revision = inner[1]
        let strapUnix: UInt32? = inner.count >= 6
            ? (UInt32(inner[2]) | (UInt32(inner[3]) << 8) | (UInt32(inner[4]) << 16) | (UInt32(inner[5]) << 24))
            : nil
        let subsecQ15: UInt16? = inner.count >= 8
            ? (UInt16(inner[6]) | (UInt16(inner[7]) << 8))
            : nil
        let bpm = Int(inner[8])
        let count = inner.count > 9 ? Int(inner[9]) : 0
        var rr: [Int] = []
        if count <= 4, inner.count >= 10 + count * 2 {
            for index in 0..<count {
                let offset = 10 + 2 * index
                let ms = Int(inner[offset]) | (Int(inner[offset + 1]) << 8)
                if (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains(ms) { rr.append(ms) }
            }
        }
        let wearing: Bool? = inner.count > 18 ? (inner[18] != 0) : nil
        let locationRaw: UInt8? = inner.count > 19 ? inner[19] : nil
        return Envelope(
            revision: revision,
            strapUnix: strapUnix,
            subsecQ15: subsecQ15,
            bpm: bpm,
            rrMS: rr,
            wearing: wearing,
            locationRaw: locationRaw
        )
    }

    /// Gen5 inner payload, after CRC-validated envelope removal: HR@8, count@9.
    static func parse(_ inner: [UInt8]) -> Reading? {
        guard let envelope = parseEnvelope(inner), envelope.hasValidHR else { return nil }
        // Bad/missing RR does not invalidate an independently valid HR byte.
        return Reading(bpm: envelope.bpm, rrMS: envelope.rrMS)
    }
}
