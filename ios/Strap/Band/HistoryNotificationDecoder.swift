import Foundation

/// One decoder and serial queue per transfer. Admission and delivery run on
/// main. The worker owns the reassembler and uses notification arrival times
/// even when processing is delayed.
final class HistoryNotificationDecoder {
    struct Frame {
        let bytes: [UInt8]
        let sample: V18Sample?
    }

    struct Result {
        let frames: [Frame]
        let dropped: Int
        let bad: Int
        let unsupportedHeaders: Int
        let truncatedFrames: Int

        init(
            frames: [Frame],
            dropped: Int,
            bad: Int,
            unsupportedHeaders: Int,
            truncatedFrames: Int = 0
        ) {
            self.frames = frames
            self.dropped = dropped
            self.bad = bad
            self.unsupportedHeaders = unsupportedHeaders
            self.truncatedFrames = truncatedFrames
        }
    }

    private let queue = DispatchQueue(label: "strap.history.decode", qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private let reassembler = FrameReassembler(giveUpTruncatedFrames: true)
    private static let byteBudget = 2 * 1024 * 1024
    private static let notificationBudget = 4096
    private var pendingBytes = 0
    private var pendingNotifications = 0
    private(set) var peakPendingBytes = 0
    private(set) var hasTrailingBufferBytes = false

    var hasPendingNotifications: Bool { pendingNotifications != 0 }
    var isUnderPressure: Bool {
        pendingBytes >= Self.byteBudget * 3 / 4 || pendingNotifications >= Self.notificationBudget * 3 / 4
    }

    /// A refused notification has already been handed to the raw writer.
    /// The caller interrupts the drain without acknowledging its burst.
    @discardableResult
    func submit(_ data: Data, at arrival: Date, completion: @escaping (Result) -> Void) -> Bool {
        guard data.count <= Self.byteBudget - pendingBytes,
              pendingNotifications < Self.notificationBudget else { return false }
        let count = data.count
        pendingBytes += count
        pendingNotifications += 1
        peakPendingBytes = max(peakPendingBytes, pendingBytes)
        queue.async { [weak self] in
            guard let self else { return }
            let dropped = self.reassembler.droppedBytes
            let bad = self.reassembler.badFrames
            let unsupported = self.reassembler.unsupportedFormatHeaders
            let truncated = self.reassembler.truncatedFramesLost
            let frames = self.reassembler.feed(data, now: arrival).map { bytes in
                let sample = Gen5ProtocolGates.isHistoricalPacket(bytes)
                    ? V18Decoder.decode(bytes)
                    : nil
                return Frame(bytes: bytes, sample: sample)
            }
            let remainingPending = self.reassembler.pending
            let output = Result(
                frames: frames,
                dropped: self.reassembler.droppedBytes - dropped,
                bad: self.reassembler.badFrames - bad,
                unsupportedHeaders: self.reassembler.unsupportedFormatHeaders - unsupported,
                truncatedFrames: self.reassembler.truncatedFramesLost - truncated
            )
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingBytes -= count
                self.pendingNotifications -= 1
                self.hasTrailingBufferBytes = remainingPending > 0
                completion(output)
            }
        }
        return true
    }

    /// Explicitly drain stalled ambiguous/phantom prefixes once a burst completes
    /// or idles, keeping `truncatedFrames` accounting intact so upstream refuses
    /// to emit a destructive trim ACK.
    func flushTruncated(at arrival: Date = Date(), completion: @escaping (Result) -> Void) {
        pendingNotifications += 1
        queue.async { [weak self] in
            guard let self else { return }
            let dropped = self.reassembler.droppedBytes
            let bad = self.reassembler.badFrames
            let unsupported = self.reassembler.unsupportedFormatHeaders
            let truncated = self.reassembler.truncatedFramesLost
            let frames = self.reassembler.flushTruncatedFrames(now: arrival).map { bytes in
                let sample = Gen5ProtocolGates.isHistoricalPacket(bytes)
                    ? V18Decoder.decode(bytes)
                    : nil
                return Frame(bytes: bytes, sample: sample)
            }
            self.reassembler.discardUnresolvedCompletionTail()
            let output = Result(
                frames: frames,
                dropped: self.reassembler.droppedBytes - dropped,
                bad: self.reassembler.badFrames - bad,
                unsupportedHeaders: self.reassembler.unsupportedFormatHeaders - unsupported,
                truncatedFrames: self.reassembler.truncatedFramesLost - truncated
            )
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingNotifications -= 1
                self.hasTrailingBufferBytes = false
                completion(output)
            }
        }
    }
}
