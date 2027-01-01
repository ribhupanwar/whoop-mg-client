import Foundation

/// Non-retroactive per-session firmware provenance ledger.
///
/// Mirrors `whoop/firmware_provenance.py`. Records firmware/sigproc versions
/// strictly when explicitly observed from `client_hello` or `boot_device_info`.
/// Queries earlier than the first observation (or after an `unknown_gap`)
/// return `nil` — historical data is never retroactively attributed.
struct FirmwareProvenanceLedger: Codable, Equatable, Sendable {
    static let schemaVersion = "firmware_provenance_ledger/v1"

    enum Source: String, Codable, Equatable, Sendable {
        case clientHello = "client_hello"
        case bootDeviceInfo = "boot_device_info"
        case unknownGap = "unknown_gap"
    }

    struct Entry: Codable, Equatable, Sendable {
        let observedUnix: Double
        let firmwareVersion: String?
        let sigprocVersion: String?
        let source: Source

        init?(
            observedUnix: Double,
            firmwareVersion: String?,
            sigprocVersion: String? = nil,
            source: Source
        ) {
            guard observedUnix.isFinite, observedUnix >= 0 else { return nil }
            self.observedUnix = observedUnix
            self.source = source
            if source == .unknownGap {
                self.firmwareVersion = nil
                self.sigprocVersion = nil
            } else {
                guard let fw = firmwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !fw.isEmpty else { return nil }
                self.firmwareVersion = fw
                let sp = sigprocVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
                self.sigprocVersion = (sp?.isEmpty == false) ? sp : nil
            }
        }
    }

    let schema: String
    let retroactiveGuessing: Bool
    private(set) var entries: [Entry]

    init(entries: [Entry] = []) {
        self.schema = Self.schemaVersion
        self.retroactiveGuessing = false
        self.entries = []
        for entry in entries {
            record(entry)
        }
    }

    mutating func record(_ entry: Entry) {
        if let last = entries.last,
           last.firmwareVersion == entry.firmwareVersion,
           last.sigprocVersion == entry.sigprocVersion,
           last.source == entry.source,
           entry.observedUnix >= last.observedUnix {
            return
        }
        entries.append(entry)
        entries.sort { $0.observedUnix < $1.observedUnix }
    }

    @discardableResult
    mutating func observe(
        observedUnix: Double,
        firmwareVersion: String,
        sigprocVersion: String? = nil,
        source: Source = .clientHello
    ) -> Entry? {
        guard source != .unknownGap,
              let entry = Entry(
                  observedUnix: observedUnix,
                  firmwareVersion: firmwareVersion,
                  sigprocVersion: sigprocVersion,
                  source: source
              ) else { return nil }
        record(entry)
        return entry
    }

    @discardableResult
    mutating func markUnknownGap(observedUnix: Double) -> Entry? {
        guard let entry = Entry(
            observedUnix: observedUnix,
            firmwareVersion: nil,
            sigprocVersion: nil,
            source: .unknownGap
        ) else { return nil }
        record(entry)
        return entry
    }

    /// Returns the active firmware observation at `unix`, or `nil` if unknown.
    func resolve(unix: Double) -> Entry? {
        guard unix.isFinite, unix >= 0 else { return nil }
        var active: Entry?
        for entry in entries {
            if entry.observedUnix > unix { break }
            active = entry
        }
        guard let active, active.source != .unknownGap else { return nil }
        return active
    }
}
