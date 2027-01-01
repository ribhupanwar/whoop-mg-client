import Foundation

/// One persisted, validated revision frame. Its sample indices are local to
/// the frame, so gaps between frames never become a fabricated continuous trace.
struct ArchivedECGSegment: Identifiable, Equatable {
    struct ID: Hashable {
        let revision: UInt8
        let seconds: UInt32
        let subseconds: UInt16
        let sequence: UInt32
    }

    let id: ID
    let packetType: UInt8
    let samples: [Int32]
    let qualityCode: UInt8?
    let inner: [UInt8]
    var source: String? = nil
    var status: NativeECGStatus? = nil
    let wireSignalShape: ECGWireSignalShape

    var date: Date { Date(timeIntervalSince1970: TimeInterval(id.seconds)) }
    var label: String { id.revision == 16 ? "R16 raw" : "R17 filtered" }
    var captureLabel: String { packetType == 0x2F ? "Band history" : "Band live capture" }
    var hasTerminalStatus: Bool { status?.isTerminal == true }
    var hasAbortedStatus: Bool { status?.isInvalid == true }
    var unreadableReasons: [String] { status?.unreadableReasons ?? [] }

    init?(inner: [UInt8]) {
        self.init(inner: inner, source: nil)
    }

    init?(inner: [UInt8], source: String?) {
        let values: (UInt8, UInt32, UInt16, UInt32, [Int32], NativeECGStatus?, ECGWireSignalShape)
        if let raw = MGRawECGPacket.decodeVerifiedInner(inner) {
            values = (raw.packetType, raw.strapSeconds, raw.subseconds, raw.sequence,
                      raw.samples.map(\.code), raw.status, raw.wireSignalShape)
        } else if let filtered = MGEcgPacket.decodeVerifiedInner(inner) {
            values = (filtered.packetType, filtered.strapSeconds, filtered.subseconds, filtered.sequence,
                      filtered.samples.map(Int32.init), filtered.status, filtered.wireSignalShape)
        } else {
            return nil
        }
        guard !values.4.isEmpty else { return nil }
        packetType = values.0
        id = ID(revision: inner[1], seconds: values.1, subseconds: values.2, sequence: values.3)
        samples = values.4
        status = values.5
        qualityCode = values.5?.qualityCode
        wireSignalShape = values.6
        self.source = source
        self.inner = inner
    }

    func exportDictionary() -> [String: Any] {
        // Disclose source, raw clock fields, and units. Both representations
        // preserve their sample ordering and the original archived frame.
        var record: [String: Any] = [
            "source": "WHOOP",
            "capture": captureLabel,
            "revision": id.revision,
            "bandUnixSeconds": id.seconds,
            "rawSubseconds": id.subseconds,
            "sequence": id.sequence,
            "sampleUnits": "uncalibrated native codes",
            "wireSignalShape": wireSignalShape.rawValue,
            "clinicalInterpretation": "unavailable (passive uncalibrated telemetry)",
            "samples": samples,
            "archivedInnerBase64": Data(inner).base64EncodedString()
        ]
        if let source { record["deviceSource"] = source }
        if let qualityCode { record["rawQualityCode"] = qualityCode }
        if let presence = status?.presence { record["rawLeadContactBit"] = presence }
        if !unreadableReasons.isEmpty { record["unreadableReasons"] = unreadableReasons }
        return record
    }

    func exportData() throws -> Data {
        try JSONSerialization.data(withJSONObject: exportDictionary(), options: [.prettyPrinted, .sortedKeys])
    }

    static func latest(in databaseURL: URL, source: String) throws -> [Self] {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return [] }
        let archive = try HistoryDatabase(url: databaseURL, readOnly: true)
        let frames = try archive.latestRevisionFrames(source: source, revisions: [16, 17])
        return frames.reversed().compactMap { Self(inner: $0, source: source) }
    }
}

/// Discrete passive ECG reading session grouped only across contiguous same-device,
/// same-revision frames. Temporal gaps split sessions rather than fabricating continuity.
struct ArchivedECGSession: Identifiable, Equatable {
    enum LifecycleState: String, Equatable {
        case complete = "Complete telemetry"
        case aborted = "Invalid / Aborted"
        case incomplete = "Incomplete capture"
    }

    struct ID: Hashable {
        let source: String?
        let revision: UInt8
        let startSeconds: UInt32
        let startSequence: UInt32
    }

    let id: ID
    let source: String?
    let revision: UInt8
    let segments: [ArchivedECGSegment]
    let state: LifecycleState
    let startDate: Date
    let endDate: Date
    let totalSamples: Int
    let unreadableReasons: [String]
    let allFlatline: Bool
    let lostContactObserved: Bool

    var label: String { revision == 16 ? "R16 raw" : "R17 filtered" }
    var durationSeconds: UInt32 {
        guard let first = segments.first?.id.seconds, let last = segments.last?.id.seconds, last >= first else {
            return 0
        }
        return last - first
    }

    static func group(_ segments: [ArchivedECGSegment], maxGapSeconds: UInt32 = 2) -> [Self] {
        guard !segments.isEmpty else { return [] }
        let ordered = segments.sorted { lhs, rhs in
            if lhs.id.seconds != rhs.id.seconds { return lhs.id.seconds < rhs.id.seconds }
            if lhs.id.subseconds != rhs.id.subseconds { return lhs.id.subseconds < rhs.id.subseconds }
            if lhs.id.sequence != rhs.id.sequence { return lhs.id.sequence < rhs.id.sequence }
            if lhs.id.revision != rhs.id.revision { return lhs.id.revision < rhs.id.revision }
            if let leftSource = lhs.source, let rightSource = rhs.source {
                return leftSource < rightSource
            }
            // nil and an empty source are distinct unassigned observations.
            return lhs.source == nil && rhs.source != nil
        }

        struct StreamKey: Hashable {
            let source: String
            let revision: UInt8
        }
        var buckets: [[ArchivedECGSegment]] = []
        var lastBucketByStream: [StreamKey: Int] = [:]
        var previousBucketIndex: Int?
        var terminalOrAbortObservedBuckets = Set<Int>()

        for segment in ordered {
            let stream: StreamKey?
            if let source = segment.source, !source.isEmpty {
                stream = StreamKey(source: source, revision: segment.id.revision)
            } else {
                stream = nil
            }
            // A known device and revision can resume its own contiguous
            // stream across interleaving observations. Without a source
            // identity, keep only the existing immediate adjacency.
            let candidateIndex: Int?
            if let stream {
                candidateIndex = lastBucketByStream[stream]
            } else {
                candidateIndex = previousBucketIndex
            }
            let bucketIndex: Int
            if let candidateIndex,
               // Do not newly extend a terminal/aborted telemetry bucket
               // across another stream. These raw status bits are not proof
               // of the ownership of the subsequent reading.
               (candidateIndex == previousBucketIndex || !terminalOrAbortObservedBuckets.contains(candidateIndex)),
               let last = buckets[candidateIndex].last,
               last.source == segment.source,
               last.id.revision == segment.id.revision,
               segment.id.seconds >= last.id.seconds,
               segment.id.seconds - last.id.seconds <= maxGapSeconds {
                buckets[candidateIndex].append(segment)
                bucketIndex = candidateIndex
            } else {
                bucketIndex = buckets.count
                buckets.append([segment])
            }
            if let stream {
                lastBucketByStream[stream] = bucketIndex
            }
            if segment.hasTerminalStatus || segment.hasAbortedStatus {
                terminalOrAbortObservedBuckets.insert(bucketIndex)
            }
            previousBucketIndex = bucketIndex
        }

        return buckets.compactMap { group -> ArchivedECGSession? in
            guard let first = group.first, let last = group.last else { return nil }
            let state: LifecycleState
            if group.contains(where: \.hasAbortedStatus) {
                state = .aborted
            } else if group.contains(where: \.hasTerminalStatus) {
                state = .complete
            } else {
                state = .incomplete
            }
            let reasons = Array(Set(group.flatMap(\.unreadableReasons))).sorted()
            return ArchivedECGSession(
                id: ID(
                    source: first.source,
                    revision: first.id.revision,
                    startSeconds: first.id.seconds,
                    startSequence: first.id.sequence
                ),
                source: first.source,
                revision: first.id.revision,
                segments: group,
                state: state,
                startDate: first.date,
                endDate: last.date,
                totalSamples: group.reduce(0) { $0 + $1.samples.count },
                unreadableReasons: reasons,
                allFlatline: group.allSatisfy { $0.wireSignalShape != .varying },
                lostContactObserved: group.contains { $0.status?.presence == false }
            )
        }.reversed()
    }

    func exportData() throws -> Data {
        var record: [String: Any] = [
            "provenance": "WHOOP passive telemetry",
            "revision": revision,
            "lifecycleState": state.rawValue,
            "startUnixSeconds": segments.first?.id.seconds ?? 0,
            "endUnixSeconds": segments.last?.id.seconds ?? 0,
            "segmentCount": segments.count,
            "totalSamples": totalSamples,
            "signalShape": allFlatline ? ECGWireSignalShape.flatline.rawValue : ECGWireSignalShape.varying.rawValue,
            "lostContactObserved": lostContactObserved,
            "clinicalInterpretation": "unavailable (passive uncalibrated telemetry)",
            "note": "Sample indices are local per archived segment; gaps are preserved and units are uncalibrated native codes.",
            "segments": segments.map { $0.exportDictionary() }
        ]
        if let source { record["deviceSource"] = source }
        if !unreadableReasons.isEmpty { record["unreadableReasons"] = unreadableReasons }
        return try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
    }
}
