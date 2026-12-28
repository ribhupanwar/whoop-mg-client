import Foundation

/// Gen5 frame envelope: 8-byte header, word-padded inner, trailing crc32.
///
/// Header: [0xAA][0x01][declared u16 LE][dir marker x2][crc16-modbus LE].
/// declared = padded inner length + 4, and the frame ends with a crc32 over
/// the padded inner. Reassembly is driven by the declared length, never by
/// scanning for 0xAA: sensor payloads are full of 0xAA bytes.
enum Gen5Frame {
    static let headerLength = 8
    static let startOfFrame: UInt8 = 0xAA
    static let format: UInt8 = 0x01

    static func padded(_ inner: [UInt8]) -> [UInt8] {
        let remainder = inner.count % 4
        guard remainder != 0 else { return inner }
        return inner + [UInt8](repeating: 0, count: 4 - remainder)
    }

    static func declaredLength(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        return Int(bytes[2]) | (Int(bytes[3]) << 8)
    }

    static func declaredLength(_ bytes: ArraySlice<UInt8>) -> Int? {
        guard bytes.count >= 4 else { return nil }
        let start = bytes.startIndex
        return Int(bytes[start + 2]) | (Int(bytes[start + 3]) << 8)
    }

    static func build(_ inner: [UInt8]) -> [UInt8] {
        let payload = padded(inner)
        let declared = payload.count + 4
        var frame = [UInt8](repeating: 0, count: headerLength)
        frame[0] = startOfFrame
        frame[1] = format
        frame[2] = UInt8(declared & 0xFF)
        frame[3] = UInt8((declared >> 8) & 0xFF)
        frame[4] = 0x00
        frame[5] = 0x01
        let headerCRC = BandChecksums.crc16Modbus(frame[0..<6])
        frame[6] = UInt8(headerCRC & 0xFF)
        frame[7] = UInt8(headerCRC >> 8)
        frame.append(contentsOf: payload)
        let payloadCRC = BandChecksums.crc32(payload)
        frame.append(UInt8(payloadCRC & 0xFF))
        frame.append(UInt8((payloadCRC >> 8) & 0xFF))
        frame.append(UInt8((payloadCRC >> 16) & 0xFF))
        frame.append(UInt8((payloadCRC >> 24) & 0xFF))
        return frame
    }

    static func isValidDeclaredLength(_ length: Int) -> Bool {
        length >= 8 && length % 4 == 0 && length + headerLength <= 65_535
    }

    enum ParseFailure: Equatable {
        case truncated
        case badStartOfFrame
        case unsupportedFormat(UInt8, headerCRCValid: Bool)
        case headerCRCMismatch
        case invalidDeclaredLength
        case payloadCRCMismatch
    }

    static func parseDetailed(_ frame: ArraySlice<UInt8>) -> Result<[UInt8], Error> {
        switch parseChecked(frame) {
        case .success(let inner):
            return .success(inner)
        case .failure:
            return .failure(NSError(domain: "Gen5Frame", code: 1))
        }
    }

    static func parseChecked(_ frame: ArraySlice<UInt8>) -> ParseOutcome {
        guard frame.count >= headerLength else { return .failure(.truncated) }
        let start = frame.startIndex
        guard frame[start] == startOfFrame else { return .failure(.badStartOfFrame) }
        let storedHeaderCRC = UInt16(frame[start + 6]) | (UInt16(frame[start + 7]) << 8)
        let headerCRCValid = BandChecksums.crc16Modbus(frame[start..<(start + 6)]) == storedHeaderCRC
        if frame[start + 1] != format {
            return .failure(.unsupportedFormat(frame[start + 1], headerCRCValid: headerCRCValid))
        }
        guard headerCRCValid else { return .failure(.headerCRCMismatch) }
        guard let declared = declaredLength(frame), isValidDeclaredLength(declared) else {
            return .failure(.invalidDeclaredLength)
        }
        let total = headerLength + declared
        guard frame.count == total else { return .failure(.truncated) }
        let body = frame[(start + headerLength)..<(start + total)]
        guard body.count >= 4 else { return .failure(.truncated) }
        let payload = body[body.startIndex..<(body.endIndex - 4)]
        let tail = body.endIndex - 4
        let stored = UInt32(body[tail])
            | (UInt32(body[tail + 1]) << 8)
            | (UInt32(body[tail + 2]) << 16)
            | (UInt32(body[tail + 3]) << 24)
        guard BandChecksums.crc32(payload) == stored else { return .failure(.payloadCRCMismatch) }
        return .success(Array(payload))
    }

    enum ParseOutcome: Equatable {
        case success([UInt8])
        case failure(ParseFailure)
    }

    /// Returns the padded inner, or nil when either checksum fails.
    static func parse(_ frame: [UInt8]) -> [UInt8]? {
        parse(frame[...])
    }

    static func parse(_ frame: ArraySlice<UInt8>) -> [UInt8]? {
        if case .success(let payload) = parseChecked(frame) {
            return payload
        }
        return nil
    }
}

struct FrameReassemblerDiagnostics: Equatable {
    var droppedBytes: Int = 0
    var badFrames: Int = 0
    var unsupportedFormatHeaders: Int = 0
    var observedUnsupportedFormats: Set<UInt8> = []
    var headerCRCFailures: Int = 0
    var payloadCRCFailures: Int = 0
    var partialTimeouts: Int = 0
    var bufferOverflows: Int = 0
    var fragmentedHeadersRecovered: Int = 0
    var scanStepLimitHits: Int = 0
    var quarantinedFormat2Frames: Int = 0
    var quarantinedFormat2Bytes: Int = 0
    var truncatedFramesLost: Int = 0
    var nonInboundEvidenceFrames: Int = 0
    var nonInboundEvidenceBytes: Int = 0
}

enum Gen5ProtocolGates {
    /// OpenStrap/protocol#109: reject non-historical (non-0x2F) packet types inside
    /// a historical stream before revision-specific field decoders touch them.
    static func isHistoricalPacket(_ inner: [UInt8]) -> Bool {
        guard let first = inner.first else { return false }
        return first == 0x2F
    }

    /// OpenStrap/protocol#103: Type 0x2B (43) realtime payload is not a valid 1 Hz HR
    /// carrier; reject undersized (< 4 bytes) or non-0x2B frames from research decoders.
    static func isValidRealtime43Packet(_ inner: [UInt8]) -> Bool {
        inner.count >= 4 && inner[0] == 0x2B
    }
}

final class FrameReassembler {
    private var buffer: [UInt8] = []
    private var cursor: Int = 0
    private var pendingStartedAt: Date?

    /// Bounded memory & scanning limits (WHOOP PacketStitcher hardening).
    let maxBufferBytes: Int
    let partialFrameTimeoutSeconds: TimeInterval
    /// Minimum dwell time before giving up on a waiting incomplete header via
    /// phantom-header resync. Prevents an intact multi-notification fragmented
    /// frame that happens to contain an embedded CRC-valid payload slice from
    /// being prematurely split before trailing fragments arrive.
    let phantomGiveUpDelaySeconds: TimeInterval
    let maxScanStepsPerChunk: Int
    /// OpenStrap/protocol#110: opt-in phantom-header give-up resync. When enabled, a
    /// complete CRC-verified frame buffered behind an incomplete/phantom header is
    /// recovered once the header stalls or flushes, and `truncatedFramesLost`
    /// increments so callers refuse to trim the affected burst.
    let giveUpTruncatedFrames: Bool
    /// Only authority-bearing replay opts into this gate. The raw codec and
    /// ordinary diagnostic/legacy replay still preserve either wire direction.
    let requiresInboundEvidence: Bool

    private(set) var droppedBytes = 0
    private(set) var badFrames = 0
    private(set) var truncatedFramesLost = 0
    // Header-CRC-valid unknown format observations only. Their length and
    // payload semantics are deliberately not interpreted as format 1.
    private(set) var unsupportedFormatHeaders = 0
    private(set) var diagnostics = FrameReassemblerDiagnostics()

    init(
        maxBufferBytes: Int = 262_144,
        partialFrameTimeoutSeconds: TimeInterval = 12.0,
        phantomGiveUpDelaySeconds: TimeInterval = 2.0,
        maxScanStepsPerChunk: Int = 8_192,
        giveUpTruncatedFrames: Bool = false,
        requiresInboundEvidence: Bool = false
    ) {
        self.maxBufferBytes = max(16_384, maxBufferBytes)
        self.partialFrameTimeoutSeconds = max(1.0, partialFrameTimeoutSeconds)
        self.phantomGiveUpDelaySeconds = min(self.partialFrameTimeoutSeconds, max(0.2, phantomGiveUpDelaySeconds))
        self.maxScanStepsPerChunk = max(128, maxScanStepsPerChunk)
        self.giveUpTruncatedFrames = giveUpTruncatedFrames
        self.requiresInboundEvidence = requiresInboundEvidence
    }

    var pending: Int { buffer.count - cursor }

    func reset() {
        buffer.removeAll(keepingCapacity: true)
        cursor = 0
        pendingStartedAt = nil
    }

    func feed<Bytes: Collection>(_ chunk: Bytes, now: Date = Date()) -> [[UInt8]] where Bytes.Element == UInt8 {
        var rescuedBeforeTimeout: [[UInt8]] = []
        // Recover from stalled truncated tail across a quiet gap so a malformed
        // partial header never blocks subsequent valid packets forever.
        if pending > 0, let started = pendingStartedAt,
           now.timeIntervalSince(started) >= partialFrameTimeoutSeconds {
            if giveUpTruncatedFrames {
                rescuedBeforeTimeout = drainFrames(now: now, allowPhantomGiveUp: true)
            }
            let remainingPending = pending
            if remainingPending > 0 {
                diagnostics.droppedBytes += remainingPending
                droppedBytes += remainingPending
                diagnostics.partialTimeouts += 1
                reset()
            }
        }

        let currentPending = pending
        if currentPending > 0 && currentPending < Gen5Frame.headerLength && !chunk.isEmpty {
            diagnostics.fragmentedHeadersRecovered += 1
        }

        if currentPending + chunk.count > maxBufferBytes {
            // Hard buffer overflow cap: drop stalled stale prefix before accepting fresh bytes.
            if currentPending > 0 {
                diagnostics.droppedBytes += currentPending
                droppedBytes += currentPending
                diagnostics.bufferOverflows += 1
                reset()
            }
            if chunk.count > maxBufferBytes {
                diagnostics.droppedBytes += chunk.count
                droppedBytes += chunk.count
                diagnostics.bufferOverflows += 1
                return rescuedBeforeTimeout
            }
        }

        if !chunk.isEmpty && pending == 0 {
            pendingStartedAt = now
        }
        buffer.append(contentsOf: chunk)

        let allowGiveUp = giveUpTruncatedFrames && (pendingStartedAt.map {
            now.timeIntervalSince($0) >= phantomGiveUpDelaySeconds
        } ?? false)
        let decoded = drainFrames(now: now, allowPhantomGiveUp: allowGiveUp)
        return rescuedBeforeTimeout.isEmpty ? decoded : (rescuedBeforeTimeout + decoded)
    }

    /// Explicitly drain stalled truncated prefixes at end-of-burst or idle.
    func flushTruncatedFrames(now: Date = Date()) -> [[UInt8]] {
        drainFrames(now: now, allowPhantomGiveUp: giveUpTruncatedFrames)
    }

    /// Completion must report unresolved trailing bytes as an integrity loss.
    /// The original bytes remain in the raw capture.
    func discardUnresolvedCompletionTail() {
        let remaining = pending
        guard remaining > 0 else { return }
        droppedBytes += remaining
        badFrames += 1
        truncatedFramesLost += 1
        diagnostics.droppedBytes += remaining
        diagnostics.badFrames += 1
        diagnostics.truncatedFramesLost += 1
        reset()
    }

    private func drainFrames(now: Date, allowPhantomGiveUp: Bool) -> [[UInt8]] {
        var frames: [[UInt8]] = []
        var scanSteps = 0

        while buffer.count - cursor >= Gen5Frame.headerLength {
            scanSteps += 1
            if scanSteps > maxScanStepsPerChunk {
                diagnostics.scanStepLimitHits += 1
                break
            }
            let start = cursor
            if buffer[start] != Gen5Frame.startOfFrame {
                cursor += 1
                droppedBytes += 1
                diagnostics.droppedBytes += 1
                continue
            }
            let checksum = UInt16(buffer[start + 6]) | (UInt16(buffer[start + 7]) << 8)
            let headerCRCValid = BandChecksums.crc16Modbus(buffer[start..<(start + 6)]) == checksum
            // The pinned 50.41.1.0 firmware has an inbound AA02 envelope
            // with the same alignment and checksum boundaries as AA01.
            // Only quarantine a fully CRC-verified envelope: never emit its
            // payload (or scan for embedded AA01 records within it). Keep the
            // normal dropped/bad counters so history cannot acknowledge it.
            if buffer[start + 1] == 0x02, headerCRCValid,
               buffer[start + 4] == 1, buffer[start + 5] == 0,
               let declared = Gen5Frame.declaredLength(buffer[start..<(start + 4)]),
               Gen5Frame.isValidDeclaredLength(declared) {
                let total = Gen5Frame.headerLength + declared
                if buffer.count - cursor < total { break }
                let tail = start + total - 4
                let stored = UInt32(buffer[tail])
                    | (UInt32(buffer[tail + 1]) << 8)
                    | (UInt32(buffer[tail + 2]) << 16)
                    | (UInt32(buffer[tail + 3]) << 24)
                if BandChecksums.crc32(buffer[(start + Gen5Frame.headerLength)..<tail]) == stored {
                    cursor += total
                    unsupportedFormatHeaders += 1
                    diagnostics.unsupportedFormatHeaders += 1
                    diagnostics.observedUnsupportedFormats.insert(0x02)
                    diagnostics.quarantinedFormat2Frames += 1
                    diagnostics.quarantinedFormat2Bytes += total
                    droppedBytes += total
                    diagnostics.droppedBytes += total
                    badFrames += 1
                    diagnostics.badFrames += 1
                    pendingStartedAt = (buffer.count - cursor) > 0 ? now : nil
                    continue
                }
                // Invalid payload CRC: do not trust the advertised boundary.
                diagnostics.payloadCRCFailures += 1
            }
            guard buffer[start + 1] == Gen5Frame.format else {
                if headerCRCValid {
                    unsupportedFormatHeaders += 1
                    diagnostics.unsupportedFormatHeaders += 1
                    diagnostics.observedUnsupportedFormats.insert(buffer[start + 1])
                } else {
                    diagnostics.headerCRCFailures += 1
                }
                cursor += 1
                droppedBytes += 1
                badFrames += 1
                diagnostics.droppedBytes += 1
                diagnostics.badFrames += 1
                continue
            }
            guard headerCRCValid else {
                cursor += 1
                droppedBytes += 1
                badFrames += 1
                diagnostics.droppedBytes += 1
                diagnostics.badFrames += 1
                diagnostics.headerCRCFailures += 1
                continue
            }
            guard let declared = Gen5Frame.declaredLength(buffer[start..<(start + 4)]) else { break }
            let total = Gen5Frame.headerLength + declared
            if !Gen5Frame.isValidDeclaredLength(declared) {
                cursor += 1
                droppedBytes += 1
                badFrames += 1
                diagnostics.droppedBytes += 1
                diagnostics.badFrames += 1
                continue
            }
            if buffer.count - cursor < total {
                if allowPhantomGiveUp, let nextOffset = completeFrameOffsetWithinPending() {
                    cursor += nextOffset
                    droppedBytes += nextOffset
                    badFrames += 1
                    truncatedFramesLost += 1
                    diagnostics.droppedBytes += nextOffset
                    diagnostics.badFrames += 1
                    diagnostics.truncatedFramesLost += 1
                    pendingStartedAt = (buffer.count - cursor) > 0 ? now : nil
                    continue
                }
                break
            }
            let candidate = buffer[cursor..<(cursor + total)]
            switch Gen5Frame.parseChecked(candidate) {
            case .success(let inner):
                cursor += total
                // The header CRC covers the sender marker. For replay that
                // may establish a prior burst/sequence receipt, a CRC-valid
                // host-to-band or unknown direction is not acquisition proof.
                // Consume the entire verified envelope: never search its body
                // for a nested inbound-looking record or metadata marker.
                if requiresInboundEvidence && (buffer[start + 4] != 1 || buffer[start + 5] != 0) {
                    droppedBytes += total
                    badFrames += 1
                    diagnostics.droppedBytes += total
                    diagnostics.badFrames += 1
                    diagnostics.nonInboundEvidenceFrames += 1
                    diagnostics.nonInboundEvidenceBytes += total
                } else {
                    frames.append(inner)
                }
                pendingStartedAt = (buffer.count - cursor) > 0 ? now : nil
            case .failure(let reason):
                if reason == .payloadCRCMismatch {
                    diagnostics.payloadCRCFailures += 1
                }
                cursor += 1
                droppedBytes += 1
                badFrames += 1
                diagnostics.droppedBytes += 1
                diagnostics.badFrames += 1
            }
        }

        if cursor == buffer.count {
            if buffer.capacity > 16_384 {
                buffer = []
            } else {
                buffer.removeAll(keepingCapacity: true)
            }
            cursor = 0
            pendingStartedAt = nil
        } else if cursor >= 4096 || (cursor >= 512 && cursor > buffer.count / 2) {
            buffer.removeSubrange(0..<cursor)
            cursor = 0
        }
        return frames
    }

    /// Bounded scan starting at `k = 1` inside the pending span for a complete
    /// valid Gen5 frame (passing both CRC-16-MODBUS header and CRC-32 payload).
    /// Only triggers when `buffer.count - cursor < total`; an intact waiting
    /// fragmented frame contains only its own incomplete bytes and cannot yield
    /// a valid 48-bit-CRC-verified trailing frame inside `maxScanStepsPerChunk`.
    private func completeFrameOffsetWithinPending() -> Int? {
        let count = buffer.count - cursor
        guard count > Gen5Frame.headerLength + 4 else { return nil }
        let maxOffset = min(count - Gen5Frame.headerLength - 4, maxScanStepsPerChunk)
        guard maxOffset >= 1 else { return nil }
        for k in 1...maxOffset {
            let idx = cursor + k
            guard buffer[idx] == Gen5Frame.startOfFrame,
                  buffer[idx + 1] == Gen5Frame.format || buffer[idx + 1] == 0x02 else { continue }
            let headerEnd = idx + Gen5Frame.headerLength
            let storedCRC = UInt16(buffer[idx + 6]) | (UInt16(buffer[idx + 7]) << 8)
            guard BandChecksums.crc16Modbus(buffer[idx..<(idx + 6)]) == storedCRC,
                  let declared = Gen5Frame.declaredLength(buffer[idx..<headerEnd]),
                  Gen5Frame.isValidDeclaredLength(declared) else { continue }
            let total = Gen5Frame.headerLength + declared
            if buffer[idx + 1] == 0x02 {
                guard buffer[idx + 4] == 1, buffer[idx + 5] == 0 else { continue }
                // Never rescue a nested format-1 candidate through an incomplete opaque envelope.
                guard k + total <= count else { return nil }
                let tail = idx + total - 4
                let stored = UInt32(buffer[tail])
                    | (UInt32(buffer[tail + 1]) << 8)
                    | (UInt32(buffer[tail + 2]) << 16)
                    | (UInt32(buffer[tail + 3]) << 24)
                if BandChecksums.crc32(buffer[(idx + Gen5Frame.headerLength)..<tail]) == stored {
                    return k // drainFrames quarantines the whole envelope
                }
                continue
            }
            guard k + total <= count else { continue }
            if case .success = Gen5Frame.parseChecked(buffer[idx..<(idx + total)]) {
                return k
            }
        }
        return nil
    }
}
