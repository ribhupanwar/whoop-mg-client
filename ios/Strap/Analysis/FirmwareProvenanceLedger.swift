import Foundation

/// Non-retroactive device/session-scoped firmware provenance ledger (schema v2).
///
/// Mirrors `whoop/firmware_provenance.py` using one canonical `snake_case` JSON
/// schema. Never retroactively assigns firmware versions to earlier historical
/// sensor timestamps, never compacts away distinct observation timestamps (so a
/// late `unknown_gap` at `t=200` never erases `A@300`), and fails closed on
/// `unknown_gap`, `conflict`, same-timestamp disagreement, and session expiry.
struct FirmwareProvenanceLedger: Codable, Equatable, Sendable {
    static let schemaVersion = "firmware_provenance_ledger/v2"

    enum Source: String, Codable, Equatable, Sendable {
        case clientHello = "client_hello"
        case bootDeviceInfo = "boot_device_info"
        case disFirmwareRead = "dis_firmware_read"
        case unknownGap = "unknown_gap"
        case conflict = "conflict"

        var isMarker: Bool { self == .unknownGap || self == .conflict }
    }

    struct Entry: Codable, Equatable, Sendable {
        let deviceScope: String
        let sessionID: String
        let observedUnix: Double
        let acquisitionUnix: Double?
        let firmwareVersion: String?
        let sigprocVersion: String?
        let source: Source
        let sessionExpiresUnix: Double?

        enum CodingKeys: String, CodingKey {
            case deviceScope = "device_scope"
            case sessionID = "session_id"
            case observedUnix = "observed_unix"
            case acquisitionUnix = "acquisition_unix"
            case firmwareVersion = "firmware_version"
            case sigprocVersion = "sigproc_version"
            case source
            case sessionExpiresUnix = "session_expires_unix"
        }

        init?(
            deviceScope: String,
            sessionID: String,
            observedUnix: Double,
            acquisitionUnix: Double? = nil,
            firmwareVersion: String? = nil,
            sigprocVersion: String? = nil,
            source: Source,
            sessionExpiresUnix: Double? = nil
        ) {
            let scope = deviceScope.trimmingCharacters(in: .whitespacesAndNewlines)
            let session = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !scope.isEmpty, !session.isEmpty,
                  observedUnix.isFinite, observedUnix >= 0 else { return nil }
            if let acq = acquisitionUnix, !(acq.isFinite && acq >= 0) { return nil }
            if let exp = sessionExpiresUnix, !(exp.isFinite && exp >= observedUnix) { return nil }

            self.deviceScope = scope
            self.sessionID = session
            self.observedUnix = observedUnix
            self.acquisitionUnix = acquisitionUnix
            self.source = source
            self.sessionExpiresUnix = sessionExpiresUnix

            if source.isMarker {
                guard firmwareVersion == nil, sigprocVersion == nil else { return nil }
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

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let scope = try c.decode(String.self, forKey: .deviceScope)
            let session = try c.decode(String.self, forKey: .sessionID)
            let obs = try c.decode(Double.self, forKey: .observedUnix)
            let acq = try c.decodeIfPresent(Double.self, forKey: .acquisitionUnix)
            let fw = try c.decodeIfPresent(String.self, forKey: .firmwareVersion)
            let sp = try c.decodeIfPresent(String.self, forKey: .sigprocVersion)
            let src = try c.decode(Source.self, forKey: .source)
            let exp = try c.decodeIfPresent(Double.self, forKey: .sessionExpiresUnix)
            guard let valid = Entry(
                deviceScope: scope,
                sessionID: session,
                observedUnix: obs,
                acquisitionUnix: acq,
                firmwareVersion: fw,
                sigprocVersion: sp,
                source: src,
                sessionExpiresUnix: exp
            ) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Invalid firmware provenance entry")
                )
            }
            self = valid
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(deviceScope, forKey: .deviceScope)
            try c.encode(sessionID, forKey: .sessionID)
            try c.encode(observedUnix, forKey: .observedUnix)
            try c.encode(acquisitionUnix, forKey: .acquisitionUnix)
            try c.encode(firmwareVersion, forKey: .firmwareVersion)
            try c.encode(sigprocVersion, forKey: .sigprocVersion)
            try c.encode(source, forKey: .source)
            try c.encode(sessionExpiresUnix, forKey: .sessionExpiresUnix)
        }
    }

    struct Summary: Codable, Equatable, Sendable {
        let schema: String
        let retroactiveGuessing: Bool
        let entryCount: Int
        let unknownGapCount: Int
        let conflictCount: Int
        let entries: [Entry]

        enum CodingKeys: String, CodingKey {
            case schema
            case retroactiveGuessing = "retroactive_guessing"
            case entryCount = "entry_count"
            case unknownGapCount = "unknown_gap_count"
            case conflictCount = "conflict_count"
            case entries
        }
    }

    enum CodingKeys: String, CodingKey {
        case schema
        case retroactiveGuessing = "retroactive_guessing"
        case entries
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

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try c.decode(String.self, forKey: .schema)
        guard schema == Self.schemaVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .schema, in: c, debugDescription: "Unexpected firmware provenance schema: \(schema)"
            )
        }
        let retroactive = try c.decode(Bool.self, forKey: .retroactiveGuessing)
        guard retroactive == false else {
            throw DecodingError.dataCorruptedError(
                forKey: .retroactiveGuessing, in: c, debugDescription: "retroactive_guessing must be false"
            )
        }
        let rawEntries = try c.decode([Entry].self, forKey: .entries)
        self.init(entries: rawEntries)
    }

    /// Appends `entry` preserving every distinct timestamp. Collapses ONLY exact
    /// duplicates so a late `unknown_gap` at `t=200` never erases `A@300`.
    mutating func record(_ entry: Entry) {
        if entries.contains(entry) { return }
        entries.append(entry)
        entries.sort { lhs, rhs in
            if lhs.observedUnix != rhs.observedUnix { return lhs.observedUnix < rhs.observedUnix }
            if lhs.deviceScope != rhs.deviceScope { return lhs.deviceScope < rhs.deviceScope }
            if lhs.sessionID != rhs.sessionID { return lhs.sessionID < rhs.sessionID }
            return lhs.source.rawValue < rhs.source.rawValue
        }
    }

    @discardableResult
    mutating func observe(
        deviceScope: String,
        sessionID: String,
        observedUnix: Double,
        firmwareVersion: String,
        sigprocVersion: String? = nil,
        source: Source = .clientHello,
        acquisitionUnix: Double? = nil,
        sessionExpiresUnix: Double? = nil
    ) -> Entry? {
        guard !source.isMarker,
              let entry = Entry(
                  deviceScope: deviceScope,
                  sessionID: sessionID,
                  observedUnix: observedUnix,
                  acquisitionUnix: acquisitionUnix,
                  firmwareVersion: firmwareVersion,
                  sigprocVersion: sigprocVersion,
                  source: source,
                  sessionExpiresUnix: sessionExpiresUnix
              ) else { return nil }
        record(entry)
        return entry
    }

    @discardableResult
    mutating func markUnknownGap(
        deviceScope: String,
        sessionID: String,
        observedUnix: Double
    ) -> Entry? {
        guard let entry = Entry(
            deviceScope: deviceScope,
            sessionID: sessionID,
            observedUnix: observedUnix,
            source: .unknownGap
        ) else { return nil }
        record(entry)
        return entry
    }

    /// Resolves active firmware strictly for `(deviceScope, acquisitionUnix)`.
    /// Returns `nil` before first observation, inside gaps/conflicts, on
    /// same-timestamp disagreement, or after `sessionExpiresUnix`.
    func resolve(
        acquisitionUnix: Double,
        deviceScope: String,
        sessionID: String? = nil
    ) -> Entry? {
        let scope = deviceScope.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scope.isEmpty, acquisitionUnix.isFinite, acquisitionUnix >= 0 else { return nil }
        let sess = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let sess, sess.isEmpty { return nil }

        var latestTS: Double?
        var candidates: [Entry] = []
        for entry in entries {
            if entry.deviceScope != scope { continue }
            if let sess, entry.sessionID != sess { continue }
            if entry.observedUnix > acquisitionUnix { break }
            if latestTS == nil || entry.observedUnix > latestTS! {
                latestTS = entry.observedUnix
                candidates = [entry]
            } else if entry.observedUnix == latestTS {
                candidates.append(entry)
            }
        }
        guard !candidates.isEmpty else { return nil }
        if candidates.contains(where: { $0.source.isMarker }) { return nil }
        let versions = Set(candidates.map { "\($0.firmwareVersion ?? "")|\($0.sigprocVersion ?? "")" })
        guard versions.count == 1, let chosen = candidates.last else { return nil }
        if let exp = chosen.sessionExpiresUnix, acquisitionUnix > exp { return nil }
        return chosen
    }

    func summary(maxEntries: Int = 64) -> Summary {
        let cap = max(0, maxEntries)
        let tail = cap == 0 ? [] : Array(entries.suffix(cap))
        return Summary(
            schema: schema,
            retroactiveGuessing: false,
            entryCount: entries.count,
            unknownGapCount: entries.filter { $0.source == .unknownGap }.count,
            conflictCount: entries.filter { $0.source == .conflict }.count,
            entries: tail
        )
    }
}

/// Durable local persistence for `FirmwareProvenanceLedger` across app relaunch.
/// Never stores raw peripheral UUIDs, serials, or MAC addresses.
final class FirmwareProvenanceStore {
    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.strap.firmware-provenance", qos: .utility)
    private var _ledger: FirmwareProvenanceLedger

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.fileURL = root.appendingPathComponent("Strap", isDirectory: true)
                .appendingPathComponent("firmware-provenance-v2.json")
        }
        if let data = try? Data(contentsOf: self.fileURL),
           let decoded = try? JSONDecoder().decode(FirmwareProvenanceLedger.self, from: data) {
            self._ledger = decoded
        } else {
            self._ledger = FirmwareProvenanceLedger()
        }
    }

    var ledger: FirmwareProvenanceLedger {
        queue.sync { _ledger }
    }

    func observe(
        deviceScope: String,
        sessionID: String,
        observedUnix: Double,
        firmwareVersion: String,
        sigprocVersion: String? = nil,
        source: FirmwareProvenanceLedger.Source = .clientHello,
        acquisitionUnix: Double? = nil,
        sessionExpiresUnix: Double? = nil
    ) {
        queue.sync {
            _ledger.observe(
                deviceScope: deviceScope,
                sessionID: sessionID,
                observedUnix: observedUnix,
                firmwareVersion: firmwareVersion,
                sigprocVersion: sigprocVersion,
                source: source,
                acquisitionUnix: acquisitionUnix,
                sessionExpiresUnix: sessionExpiresUnix
            )
            persistLocked()
        }
    }

    func markUnknownGap(deviceScope: String, sessionID: String, observedUnix: Double) {
        queue.sync {
            _ledger.markUnknownGap(deviceScope: deviceScope, sessionID: sessionID, observedUnix: observedUnix)
            persistLocked()
        }
    }

    private func persistLocked() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(_ledger)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            // Non-fatal diagnostic persistence; never disrupt BLE sync.
        }
    }
}
