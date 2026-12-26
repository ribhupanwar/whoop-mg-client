import Foundation

/// Parsed response body for WHOOP 5.0 / MG GET_DATA_RANGE (opcode 0x22 / 34).
/// Wire geometry: 65 bytes in the command response body starting at inner[5].
public struct DataRangeResponse: Equatable {
    public static let bodyLength = 65
    public static let minPlausibleUnix = 1_600_000_000
    public static let maxPlausibleUnix = 2_500_000_000

    public let revision: UInt8
    public let rawOldPage: UInt32
    public let readPage: UInt32
    public let writePage: UInt32
    public let trimPage: UInt32
    public let wrapCount: UInt32
    public let totalPages: UInt32
    public let usedRecords: UInt32
    public let freeRecords: UInt32
    public let oldestUnix: Int?
    public let trimUnix: Int?
    public let currentReadUnix: Int?
    public let newestUnix: Int?

    /// True when ring page cursors lie strictly within a non-empty circular buffer.
    public var hasValidRingGeometry: Bool {
        guard totalPages > 0 else { return false }
        return writePage < totalPages
            && trimPage < totalPages
            && readPage < totalPages
            && rawOldPage < totalPages
    }

    /// Verified Gen5 revision + bounded ring indices.
    public var hasUsableRange: Bool {
        isValidRevision && hasValidRingGeometry
    }

    /// Validated pages behind, or nil when revision or ring geometry is invalid.
    public var validatedPagesBehind: Int? {
        hasUsableRange ? pagesBehind : nil
    }

    /// True only when revision and ring geometry are valid and both pages-behind and used-records are zero.
    public var hasZeroBacklog: Bool {
        hasUsableRange && pagesBehind == 0 && usedRecords == 0
    }

    /// True when revision and ring geometry are valid and either wrapped pages or active-page records remain.
    public var hasBacklog: Bool {
        hasUsableRange && (pagesBehind > 0 || usedRecords > 0)
    }

    /// True when revision and ring geometry are valid and the strap reported a plausible RTC clock anchor.
    public var hasClockAnchor: Bool {
        hasUsableRange && newestUnix != nil
    }

    /// Number of pages between trim pointer and write pointer, accounting for ring buffer wrap.
    /// Returns 0 instead of negative or out-of-range values when ring cursors are invalid.
    public var pagesBehind: Int {
        guard totalPages > 0, writePage < totalPages, trimPage < totalPages else { return 0 }
        let w = Int(writePage)
        let t = Int(trimPage)
        if w >= t {
            return w - t
        } else {
            return (w + Int(totalPages)) - t
        }
    }

    public var isEmpty: Bool {
        hasUsableRange && (newestUnix == nil || (pagesBehind == 0 && usedRecords == 0))
    }

    /// True when the response carries the verified Gen5 revision-1 tag.
    public var isValidRevision: Bool {
        revision == 1
    }

    /// True for the `[1] + 64*0` failure/timeout payload documented in whoop-rs.
    public var isAllZeroFailure: Bool {
        revision == 1
            && rawOldPage == 0
            && readPage == 0
            && writePage == 0
            && trimPage == 0
            && wrapCount == 0
            && totalPages == 0
            && usedRecords == 0
            && freeRecords == 0
            && oldestUnix == nil
            && trimUnix == nil
            && currentReadUnix == nil
            && newestUnix == nil
    }

    /// Derived capacity formula verified 1,981/1,981 on MG wire captures.
    public var expectedFreeRecords: Int {
        guard totalPages > 0 else { return 0 }
        return 15 * max(0, Int(totalPages) - pagesBehind)
    }

    /// True when revision and ring geometry are valid and `freeRecords` matches `15 * (totalPages - pagesBehind)`.
    public var hasConsistentFreeRecords: Bool {
        hasUsableRange && Int(freeRecords) == expectedFreeRecords
    }

    private static func parseUnix(_ val: UInt32) -> Int? {
        let v = Int(val)
        guard v >= minPlausibleUnix, v <= maxPlausibleUnix else { return nil }
        return v
    }

    public static func decode(_ body: [UInt8]) -> DataRangeResponse? {
        guard body.count >= bodyLength else { return nil }

        let rev = body[0]
        func u32le(_ offset: Int) -> UInt32 {
            UInt32(body[offset]) |
            (UInt32(body[offset + 1]) << 8) |
            (UInt32(body[offset + 2]) << 16) |
            (UInt32(body[offset + 3]) << 24)
        }

        let rawOld = u32le(1)
        let readP = u32le(5)
        let writeP = u32le(9)
        let trimP = u32le(13)
        let wrapC = u32le(17)
        let totalP = u32le(21)
        let usedRec = u32le(25)
        let freeRec = u32le(29)

        let oldest = parseUnix(u32le(33))
        let trim = parseUnix(u32le(41))
        let curRead = parseUnix(u32le(49))
        let newest = parseUnix(u32le(57))

        return DataRangeResponse(
            revision: rev,
            rawOldPage: rawOld,
            readPage: readP,
            writePage: writeP,
            trimPage: trimP,
            wrapCount: wrapC,
            totalPages: totalP,
            usedRecords: usedRec,
            freeRecords: freeRec,
            oldestUnix: oldest,
            trimUnix: trim,
            currentReadUnix: curRead,
            newestUnix: newest
        )
    }
}

/// Manages CRC validation tolerance for GET_DATA_RANGE command responses.
///
/// Derived from Sixteen 2.0.11 clean-room reverse engineering:
/// - "GET_DATA_RANGE reply failed its CRC %d times in a row. Standing the CRC gate down for this connection:
///    a CRC we compute wrongly must not disable the range latch outright."
/// - "GET_DATA_RANGE reply FAILED its CRC (...). Not latching the strap's banked span from a frame we cannot verify:
///    a partial span would narrow the ingest gate and could make a live strap read as caught up."
public struct DataRangeCrcGate: Equatable {
    public let maxConsecutiveFailures: Int
    public private(set) var consecutiveFailures: Int = 0
    public private(set) var isStoodDown: Bool = false

    public init(maxConsecutiveFailures: Int = 3) {
        self.maxConsecutiveFailures = maxConsecutiveFailures
    }

    public mutating func validate(body: [UInt8], expectedCrc: UInt32) -> (isValid: Bool, isStoodDown: Bool) {
        // Standard IEEE 802.3 CRC32
        var crc: UInt32 = 0xFFFFFFFF
        for byte in body {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = (crc & 1) != 0 ? 0xEDB88320 : 0
                crc = (crc >> 1) ^ UInt32(mask)
            }
        }
        let computed = ~crc
        return computed == expectedCrc ? recordSuccess() : recordFailure()
    }

    @discardableResult
    public mutating func recordSuccess() -> (isValid: Bool, isStoodDown: Bool) {
        consecutiveFailures = 0
        isStoodDown = false
        return (isValid: true, isStoodDown: false)
    }

    @discardableResult
    public mutating func recordFailure() -> (isValid: Bool, isStoodDown: Bool) {
        consecutiveFailures += 1
        if consecutiveFailures >= maxConsecutiveFailures {
            isStoodDown = true
            return (isValid: true, isStoodDown: true)
        }
        return (isValid: false, isStoodDown: false)
    }

    public mutating func reset() {
        consecutiveFailures = 0
        isStoodDown = false
    }
}
