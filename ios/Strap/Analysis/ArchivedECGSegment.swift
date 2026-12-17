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

    var date: Date { Date(timeIntervalSince1970: TimeInterval(id.seconds)) }
    var label: String { id.revision == 16 ? "R16 raw" : "R17 filtered" }
    var captureLabel: String { packetType == 0x2F ? "Band history" : "Band live capture" }

    init?(inner: [UInt8]) {
        let values: (UInt8, UInt32, UInt16, UInt32, [Int32], UInt8?)
        if let raw = MGRawECGPacket.decodeVerifiedInner(inner) {
            values = (raw.packetType, raw.strapSeconds, raw.subseconds, raw.sequence,
                      raw.samples.map(\.code), raw.status.qualityCode)
        } else if let filtered = MGEcgPacket.decodeVerifiedInner(inner) {
            values = (filtered.packetType, filtered.strapSeconds, filtered.subseconds, filtered.sequence,
                      filtered.samples.map(Int32.init), filtered.status?.qualityCode)
        } else {
            return nil
        }
        guard !values.4.isEmpty else { return nil }
        packetType = values.0
        id = ID(revision: inner[1], seconds: values.1, subseconds: values.2, sequence: values.3)
        samples = values.4
        qualityCode = values.5
        self.inner = inner
    }

    func exportData() throws -> Data {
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
            "samples": samples,
            "archivedInnerBase64": Data(inner).base64EncodedString()
        ]
        if let qualityCode { record["rawQualityCode"] = qualityCode }
        return try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
    }

    static func latest(in databaseURL: URL, source: String) throws -> [Self] {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return [] }
        let archive = try HistoryDatabase(url: databaseURL, readOnly: true)
        let frames = try archive.latestRevisionFrames(source: source, revisions: [16, 17])
        return frames.reversed().compactMap(Self.init(inner:))
    }
}
