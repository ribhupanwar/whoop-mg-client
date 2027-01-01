import Foundation

/// Raw activity-side metadata shared by the pinned 50.41.1.0 R22
/// tag-4 and tag-6 writers. No sport label, physical cadence, freshness,
/// or qualification of a different firmware is inferred.
struct FirmwareActivityWireReference: Equatable {
    let tag: UInt8
    let contextWordRaw: UInt16
    let mirrorWordRaw: UInt16?
    let contextStateRaw: UInt8
    let gaitCodeRaw: UInt8?
    let cadenceWordRaw: UInt16?
    let axisCountersRaw: [UInt8]

    var mirrorMatches: Bool? { mirrorWordRaw.map { $0 == contextWordRaw } }
    var cadenceHighByteZero: Bool? { cadenceWordRaw.map { $0 <= 0xff } }

    static func read(_ record: Gen5V22Record) -> Self? {
        let b = record.rawBody
        guard b.count == 163, b[0] == record.tag, b[1] == 0 else { return nil }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        switch record.tag {
        case 4:
            return Self(tag: 4, contextWordRaw: u16(126), mirrorWordRaw: u16(146),
                        contextStateRaw: b[150], gaitCodeRaw: nil, cadenceWordRaw: nil,
                        axisCountersRaw: [])
        case 6:
            return Self(tag: 6, contextWordRaw: u16(2), mirrorWordRaw: nil,
                        contextStateRaw: b[158], gaitCodeRaw: b[4], cadenceWordRaw: u16(159),
                        axisCountersRaw: Array(b[155..<158]))
        default: return nil
        }
    }

    var diagnosticSummary: String {
        if let matches = mirrorMatches {
            return "R22 tag 4 reference: duplicated context word " + (matches ? "matches" : "differs")
        }
        return "R22 tag 6 reference: raw axis counters " + axisCountersRaw.map { String($0) }.joined(separator: "/") +
            (cadenceHighByteZero == false ? " · unexpected cadence high byte" : "")
    }
}
