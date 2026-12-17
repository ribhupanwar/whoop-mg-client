import Foundation

/// Raw layout receipt and the existing frame-writer admission signal. No
/// timestamp, sample, firmware identity, decoding success or disk durability
/// is inferred. Passive notification-spool admission is a separate signal.
struct TargetedSensorWireCoverage: Equatable, Codable {
    static let maxLayouts = 64

    struct Counts: Equatable, Codable {
        var observed = 0
        var writerReportedAccepted = 0
        var writerNotReportedAccepted = 0

        mutating func record(writerAccepted: Bool) {
            observed += 1
            if writerAccepted { writerReportedAccepted += 1 }
            else { writerNotReportedAccepted += 1 }
        }
    }

    private(set) var parsedFrames = 0
    private(set) var total = Counts()
    private(set) var targets: [String: Counts] = [:]
    private(set) var layouts: [String: Counts] = [:]
    private(set) var omittedLayouts = Counts()

    /// The characteristic is the existing diagnostics' normalized name.
    /// Targets are fixed labels, never derived from arbitrary payload bytes
    /// beyond the documented raw selector positions. Unknown R22 sizes do
    /// not qualify the position of a tagged sublayout.
    mutating func record(characteristic: String, inner: [UInt8], writerAccepted: Bool) {
        guard let type = inner.first else { return }
        parsedFrames += 1
        let target: String
        let variant: String
        if type == 0x33 || type == 0x34 {
            target = "Type \(type)"
            variant = ""
        } else if type == 0x2F || type == 0x2B, inner.count >= 2 {
            let selector = inner[1]
            switch selector {
            case 9, 10, 11, 12, 19, 24, 25, 28:
                target = "R\(selector)"
                variant = ""
            case 22 where type == 0x2F && inner.count == 176 && inner[13] == 8:
                target = "R22 tag 8"
                variant = "|variant=8.\(inner[14])"
            default:
                return
            }
        } else {
            return
        }
        total.record(writerAccepted: writerAccepted)
        targets[target, default: Counts()].record(writerAccepted: writerAccepted)
        let key = "\(target)|\(characteristic)|type=\(type)|len=\(inner.count)\(variant)"
        guard layouts[key] != nil || layouts.count < Self.maxLayouts else {
            omittedLayouts.record(writerAccepted: writerAccepted)
            return
        }
        layouts[key, default: Counts()].record(writerAccepted: writerAccepted)
    }

    var targetSummary: String {
        targets.keys.sorted().compactMap { key in
            targets[key].map { "\(key): \($0.writerReportedAccepted)/\($0.observed)" }
        }.joined(separator: " · ")
    }
}
