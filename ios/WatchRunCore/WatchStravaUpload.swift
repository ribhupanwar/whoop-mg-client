import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

/// User-supplied STRAP-owned Strava OAuth credentials stored strictly in Keychain.
/// Never contains any embedded shared client secret.
struct WatchStravaCredentials: Codable, Equatable {
    var clientId: String
    var clientSecret: String
    var accessToken: String
    var refreshToken: String
    var expiresAtUnix: TimeInterval
    var grantedScope: String? = nil
    var athleteID: Int? = nil
    var athleteName: String? = nil
    var consentGranted: Bool = true
    var consentedAtUnix: TimeInterval? = nil
    var autoUploadPhoneWorkouts: Bool = true
    var autoUploadWatchRuns: Bool = true
    var autoUploadBandWorkouts: Bool = false
    var allowHealthKitOverlapSuppression: Bool = true
    var tokenEndpointURL: String? = nil

    init(
        clientId: String,
        clientSecret: String,
        accessToken: String,
        refreshToken: String,
        expiresAtUnix: TimeInterval,
        grantedScope: String? = nil,
        athleteID: Int? = nil,
        athleteName: String? = nil,
        consentGranted: Bool = true,
        consentedAtUnix: TimeInterval? = nil,
        autoUploadPhoneWorkouts: Bool = true,
        autoUploadWatchRuns: Bool = true,
        autoUploadBandWorkouts: Bool = false,
        allowHealthKitOverlapSuppression: Bool = true,
        tokenEndpointURL: String? = nil
    ) {
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAtUnix = expiresAtUnix
        self.grantedScope = grantedScope
        self.athleteID = athleteID
        self.athleteName = athleteName
        self.consentGranted = consentGranted
        self.consentedAtUnix = consentedAtUnix
        self.autoUploadPhoneWorkouts = autoUploadPhoneWorkouts
        self.autoUploadWatchRuns = autoUploadWatchRuns
        self.autoUploadBandWorkouts = autoUploadBandWorkouts
        self.allowHealthKitOverlapSuppression = allowHealthKitOverlapSuppression
        self.tokenEndpointURL = tokenEndpointURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientId = try c.decode(String.self, forKey: .clientId)
        clientSecret = try c.decodeIfPresent(String.self, forKey: .clientSecret) ?? ""
        accessToken = try c.decode(String.self, forKey: .accessToken)
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
        expiresAtUnix = try c.decode(TimeInterval.self, forKey: .expiresAtUnix)
        grantedScope = try c.decodeIfPresent(String.self, forKey: .grantedScope)
        athleteID = try c.decodeIfPresent(Int.self, forKey: .athleteID)
        athleteName = try c.decodeIfPresent(String.self, forKey: .athleteName)
        consentGranted = try c.decodeIfPresent(Bool.self, forKey: .consentGranted) ?? true
        consentedAtUnix = try c.decodeIfPresent(TimeInterval.self, forKey: .consentedAtUnix)
        autoUploadPhoneWorkouts = try c.decodeIfPresent(Bool.self, forKey: .autoUploadPhoneWorkouts) ?? true
        autoUploadWatchRuns = try c.decodeIfPresent(Bool.self, forKey: .autoUploadWatchRuns) ?? true
        autoUploadBandWorkouts = try c.decodeIfPresent(Bool.self, forKey: .autoUploadBandWorkouts) ?? false
        allowHealthKitOverlapSuppression = try c.decodeIfPresent(Bool.self, forKey: .allowHealthKitOverlapSuppression) ?? true
        tokenEndpointURL = try c.decodeIfPresent(String.self, forKey: .tokenEndpointURL)
    }

    var hasWriteScope: Bool {
        guard let grantedScope, !grantedScope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Direct Watch entries prior to OAuth scope persistence default-allow only if access token is configured.
            return true
        }
        let parts = grantedScope
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return parts.contains("activity:write")
    }

    var hasReadScope: Bool {
        guard let grantedScope else { return false }
        let parts = grantedScope
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return parts.contains("activity:read") || parts.contains("activity:read_all")
    }

    var isConfigured: Bool {
        consentGranted
            && !clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasWriteScope
    }

    var usesCustomTokenBroker: Bool {
        guard let raw = tokenEndpointURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = try? StravaOAuthProtocol.validateTokenEndpoint(raw) else {
            return false
        }
        return !StravaOAuthProtocol.isDirectStravaHost(url)
    }

    var canRefresh: Bool {
        guard consentGranted,
              !clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        // Strava API v3 requires client_secret when calling www.strava.com directly.
        // Secret-free refresh is permitted only with an owner-hosted HTTPS token broker.
        return usesCustomTokenBroker || !clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func needsRefresh(now: Date = Date()) -> Bool {
        canRefresh && now.timeIntervalSince1970 >= expiresAtUnix - 300
    }

    static func redact(_ message: String, secrets: [String?]) -> String {
        var out = String(message.prefix(240))
        for secret in secrets {
            guard let s = secret?.trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 4 else { continue }
            out = out.replacingOccurrences(of: s, with: "[REDACTED]")
        }
        return out
    }
}

extension WatchStravaCredentials: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "WatchStravaCredentials(clientId: \(clientId), athleteID: \(athleteID.map(String.init) ?? "nil"), broker: \(usesCustomTokenBroker), secret: \(clientSecret.isEmpty ? "none" : "[REDACTED]"), accessToken: \(accessToken.isEmpty ? "empty" : "[REDACTED]"), refreshToken: \(refreshToken.isEmpty ? "empty" : "[REDACTED]"))"
    }

    var debugDescription: String { description }
}

enum WatchStravaKeychain {
    private static let service = "com.ribhupanwar.strap.strava"
    private static let account = "oauth_credentials"

    #if !canImport(Security)
    private static var fallbackLock = NSLock()
    private static var fallbackData: Data?
    #endif

    static func save(_ credentials: WatchStravaCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "STRAP.Keychain", code: Int(status), userInfo: nil)
        }
        #else
        fallbackLock.lock()
        fallbackData = data
        fallbackLock.unlock()
        #endif
    }

    static func load() -> WatchStravaCredentials? {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(WatchStravaCredentials.self, from: data)
        #else
        fallbackLock.lock()
        let data = fallbackData
        fallbackLock.unlock()
        guard let data else { return nil }
        return try? JSONDecoder().decode(WatchStravaCredentials.self, from: data)
        #endif
    }

    static func clear() {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        #else
        fallbackLock.lock()
        fallbackData = nil
        fallbackLock.unlock()
        #endif
    }
}

/// Explicit persistence boundary for OAuth and token refresh. Production callers
/// use only the Keychain; tests may inject an isolated synthetic store.
struct WatchStravaCredentialStore {
    let load: () -> WatchStravaCredentials?
    let save: (WatchStravaCredentials) throws -> Void
    let clear: () -> Void

    static var keychain: Self {
        Self(load: WatchStravaKeychain.load, save: WatchStravaKeychain.save, clear: WatchStravaKeychain.clear)
    }
}

enum WatchStravaUploadState: Codable, Equatable {
    case idle
    case notConfigured
    case queued(pendingCount: Int)
    case uploading
    case uploaded
    case failed(String)

    var label: String {
        switch self {
        case .idle: return "Strava ready"
        case .notConfigured: return "Strava not authorized"
        case .queued(let n): return "Strava queued (\(n))"
        case .uploading: return "Uploading to Strava…"
        case .uploaded: return "Uploaded to Strava"
        case .failed(let msg): return "Strava: \(msg)"
        }
    }
}

/// Builds a GPX 1.1 document from a completed WatchRun for Strava upload.
enum WatchStravaGPXEncoder {
    static func encode(run: WatchRun) -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lines: [String] = []
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append(
            "<gpx version=\"1.1\" creator=\"STRAP Watch\" " +
            "xmlns=\"http://www.topografix.com/GPX/1/1\" " +
            "xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\">"
        )
        lines.append("  <metadata><time>\(iso.string(from: run.startedAt))</time></metadata>")
        lines.append("  <trk><name>STRAP Run</name><type>running</type>")
        let measuredHR: Int? = {
            if let mean = run.meanHeartRate, mean.isFinite, (30...240).contains(mean),
               (run.heartRateSampleCount ?? 0) >= 1 {
                return Int(mean.rounded())
            }
            return nil
        }()
        for segment in run.segments where !segment.isEmpty {
            lines.append("    <trkseg>")
            for fix in segment {
                let ts = iso.string(from: fix.date)
                let eleXML = fix.elevationMeters.map { "<ele>\($0)</ele>" } ?? ""
                if let hr = measuredHR {
                    lines.append(
                        "      <trkpt lat=\"\(fix.latitude)\" lon=\"\(fix.longitude)\">" +
                        "\(eleXML)<time>\(ts)</time>" +
                        "<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>\(hr)</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>"
                    )
                } else {
                    lines.append(
                        "      <trkpt lat=\"\(fix.latitude)\" lon=\"\(fix.longitude)\">" +
                        "\(eleXML)<time>\(ts)</time></trkpt>"
                    )
                }
            }
            lines.append("    </trkseg>")
        }
        lines.append("  </trk>")
        lines.append("</gpx>")
        return Data(lines.joined(separator: "\n").utf8)
    }

    static func canonicalWorkout(from run: WatchRun) -> StravaCanonicalWorkout {
        let gpsSegments: [[WatchFix]] = run.segments.compactMap { seg in
            let valid = seg.filter {
                $0.latitude.isFinite && (-90...90).contains($0.latitude)
                    && $0.longitude.isFinite && (-180...180).contains($0.longitude)
                    && $0.date.timeIntervalSince1970.isFinite
            }
            .sorted { $0.date < $1.date }
            return valid.isEmpty ? nil : valid
        }
        let validFixes = gpsSegments
            .flatMap { $0 }
            .sorted { $0.date < $1.date }
        let hasGPS = validFixes.count >= 2
        let summaryHR: Int? = {
            if let m = run.meanHeartRate, m.isFinite, (30...240).contains(m) {
                return Int(m.rounded())
            }
            return nil
        }()
        var samples: [StravaWorkoutSample] = []
        var lastUnix = -Double.infinity
        for fix in validFixes {
            let u = fix.date.timeIntervalSince1970
            guard u.isFinite, u > lastUnix else { continue }
            samples.append(StravaWorkoutSample(
                unix: u,
                latitude: fix.latitude,
                longitude: fix.longitude,
                horizontalAccuracyMeters: fix.accuracy,
                altitudeMeters: fix.elevationMeters,
                heartRateBPM: summaryHR,
                cadence: run.cadenceSpm.flatMap { $0.isFinite && $0 > 0 ? min(254, Int(($0 / 2.0).rounded())) : nil }
            ))
            lastUnix = u
        }
        let workoutSegments: [StravaWorkoutSegment] = gpsSegments.count >= 2
            ? gpsSegments.enumerated().compactMap { idx, seg in
                guard let first = seg.first, let last = seg.last else { return nil }
                var dist = 0.0
                for pIdx in 1..<seg.count {
                    dist += seg[pIdx - 1].distance(to: seg[pIdx])
                }
                return StravaWorkoutSegment(
                    startUnix: first.date.timeIntervalSince1970,
                    endUnix: max(first.date.timeIntervalSince1970, last.date.timeIntervalSince1970),
                    label: "Segment \(idx + 1)",
                    sport: .run,
                    distanceMeters: dist,
                    avgHeartRateBPM: summaryHR,
                    maxHeartRateBPM: nil,
                    repCount: nil
                )
            }
            : []
        let endUnix = (run.endedAt ?? run.startedAt).timeIntervalSince1970
        let sport: StravaSportKind = hasGPS ? .run : .indoorRun
        return StravaCanonicalWorkout(
            canonicalID: StravaCanonicalWorkout.canonicalRunID(for: run.id),
            source: .watchRun,
            sport: sport,
            title: hasGPS ? "STRAP Watch Run" : "STRAP Watch Indoor Run",
            notes: nil,
            startedAtUnix: run.startedAt.timeIntervalSince1970,
            endedAtUnix: endUnix,
            movingSeconds: Int(run.accumulated.rounded()),
            distanceMeters: run.distance,
            totalCalories: run.calories,
            isIndoor: !hasGPS,
            savedToHealthKit: run.healthSaved,
            samples: samples,
            segments: workoutSegments,
            summaryAvgHeartRateBPM: summaryHR,
            summaryMaxHeartRateBPM: nil,
            summaryHeartRateSampleCount: run.heartRateSampleCount
        )
    }
}

/// Durable multi-workout Strava upload queue with canonical dedup, FIT/TCX/GPX support,
/// response-loss reconciliation, HTTP 429 rate-limit backoff, 401 refresh, and fail-closed ledgers.
protocol StravaHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

#if canImport(FoundationNetworking)
extension URLSession: StravaHTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, let response {
                    continuation.resume(returning: (data, response))
                } else {
                    continuation.resume(throwing: URLError(.badServerResponse))
                }
            }.resume()
        }
    }
}
#else
extension URLSession: StravaHTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await data(for: request, delegate: nil)
    }
}
#endif

final class WatchStravaUploadQueue {
    struct QueuedJob: Codable {
        let storageKey: String
        let canonicalID: String
        let workout: StravaCanonicalWorkout
        var legacyWatchRun: WatchRun?
        var format: StravaUploadFormat
        var createdAtUnix: TimeInterval
        var revision: Int = 1
        var ownerAthleteID: Int? = nil

        init(
            storageKey: String,
            canonicalID: String,
            workout: StravaCanonicalWorkout,
            legacyWatchRun: WatchRun?,
            format: StravaUploadFormat,
            createdAtUnix: TimeInterval,
            revision: Int = 1,
            ownerAthleteID: Int? = nil
        ) {
            self.storageKey = storageKey
            self.canonicalID = canonicalID
            self.workout = workout
            self.legacyWatchRun = legacyWatchRun
            self.format = format
            self.createdAtUnix = createdAtUnix
            self.revision = revision
            self.ownerAthleteID = ownerAthleteID
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            storageKey = try c.decode(String.self, forKey: .storageKey)
            canonicalID = try c.decode(String.self, forKey: .canonicalID)
            workout = try c.decode(StravaCanonicalWorkout.self, forKey: .workout)
            legacyWatchRun = try c.decodeIfPresent(WatchRun.self, forKey: .legacyWatchRun)
            format = try c.decode(StravaUploadFormat.self, forKey: .format)
            createdAtUnix = try c.decode(TimeInterval.self, forKey: .createdAtUnix)
            revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
            ownerAthleteID = try c.decodeIfPresent(Int.self, forKey: .ownerAthleteID)
        }
    }

    struct InFlightAttempt: Codable, Equatable {
        let storageKey: String
        let canonicalID: String
        let externalID: String
        let startedAtUnix: Double
        let endedAtUnix: Double
        let payloadSHA256: String
        var attemptStartedUnix: TimeInterval
        var uploadID: Int?
    }

    struct JobBackoff: Codable, Equatable {
        var attemptCount: Int
        var nextRetryUnix: TimeInterval
        var lastError: String
        var permanentlyFailed: Bool
    }

    private let files: WatchRunFiles
    private let transport: any StravaHTTPTransport
    private let nowProvider: () -> Date
    private let sleepNanoseconds: (UInt64) async -> Void
    private let pollIntervalSeconds: TimeInterval
    private let maxPollAttempts: Int
    private let healthOverlapCheck: ((StravaCanonicalWorkout) async -> Bool)?
    private let onUploadedReceipt: ((StravaUploadedReceipt) -> Void)?
    private let credentialStore: WatchStravaCredentialStore
    private let onCredentialsUpdated: ((WatchStravaCredentials) -> Void)?
    private var isFlushing = false

    struct AccountMarker: Codable, Equatable {
        var athleteID: Int?
    }

    private var accountURL: URL { files.root.appendingPathComponent("strava_account.json") }
    private var athletesDir: URL { files.root.appendingPathComponent("strava_athletes", isDirectory: true) }
    private var uploadedLedgerURL: URL { files.root.appendingPathComponent("strava_uploaded.json") }
    private var receiptsLedgerURL: URL { files.root.appendingPathComponent("strava_receipts.json") }
    private var acceptedURL: URL { files.root.appendingPathComponent("strava_accepted.json") }
    private var inFlightURL: URL { files.root.appendingPathComponent("strava_inflight.json") }
    private var backoffURL: URL { files.root.appendingPathComponent("strava_backoff.json") }
    private var rateLimitURL: URL { files.root.appendingPathComponent("strava_rate_limit.json") }
    private var legacyQueueDir: URL { files.root.appendingPathComponent("strava_queue", isDirectory: true) }
    private var jobsDir: URL { files.root.appendingPathComponent("strava_jobs", isDirectory: true) }
    private var quarantineDir: URL { files.root.appendingPathComponent("strava_quarantine", isDirectory: true) }

    private var accountScopedFilenames: [String] {
        [
            "strava_uploaded.json",
            "strava_receipts.json",
            "strava_accepted.json",
            "strava_inflight.json",
            "strava_backoff.json",
            "strava_rate_limit.json",
        ]
    }

    /// Archives the previous athlete's ledgers and restores the target athlete's ledgers
    /// without ever discarding queued pending workouts.
    @discardableResult
    func switchAccount(to newAthleteID: Int?) throws -> Bool {
        let fm = FileManager.default
        let current = try? files.read(AccountMarker.self, at: accountURL)
        guard let target = newAthleteID else {
            return false
        }
        if let existing = current?.athleteID, existing == target {
            return false
        }
        if let existing = current?.athleteID, existing != target {
            let archiveDir = athletesDir.appendingPathComponent(String(existing), isDirectory: true)
            try fm.createDirectory(at: archiveDir, withIntermediateDirectories: true)
            for name in accountScopedFilenames {
                let active = files.root.appendingPathComponent(name)
                let archived = archiveDir.appendingPathComponent(name)
                if fm.fileExists(atPath: archived.path) {
                    try fm.removeItem(at: archived)
                }
                if fm.fileExists(atPath: active.path) {
                    try fm.moveItem(at: active, to: archived)
                }
            }
            let restoreDir = athletesDir.appendingPathComponent(String(target), isDirectory: true)
            if fm.fileExists(atPath: restoreDir.path) {
                for name in accountScopedFilenames {
                    let archived = restoreDir.appendingPathComponent(name)
                    let active = files.root.appendingPathComponent(name)
                    if fm.fileExists(atPath: archived.path) {
                        if fm.fileExists(atPath: active.path) {
                            try fm.removeItem(at: active)
                        }
                        try fm.moveItem(at: archived, to: active)
                    }
                }
            }
            try files.write(AccountMarker(athleteID: target), to: accountURL)
            return true
        }
        try files.write(AccountMarker(athleteID: target), to: accountURL)
        return false
    }

    /// Clears transient in-flight state on disconnect/revocation while preserving
    /// queued workouts, accepted upload IDs, and already-uploaded dedup receipts.
    func clearTransientAuthState() {
        try? FileManager.default.removeItem(at: inFlightURL)
    }

    func hasUnreconciledUploads() -> Bool {
        if FileManager.default.fileExists(atPath: inFlightURL.path) { return true }
        if let accepted = try? readAccepted(), !accepted.isEmpty { return true }
        return false
    }

    init(
        files: WatchRunFiles = WatchRunFiles(),
        credentialStore: WatchStravaCredentialStore = .keychain,
        session: URLSession = .shared,
        transport: (any StravaHTTPTransport)? = nil,
        nowProvider: @escaping () -> Date = Date.init,
        sleepNanoseconds: @escaping (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0) },
        pollIntervalSeconds: TimeInterval = 2,
        maxPollAttempts: Int = 5,
        healthOverlapCheck: ((StravaCanonicalWorkout) async -> Bool)? = nil,
        onUploadedReceipt: ((StravaUploadedReceipt) -> Void)? = nil,
        onCredentialsUpdated: ((WatchStravaCredentials) -> Void)? = nil
    ) {
        self.files = files
        self.credentialStore = credentialStore
        self.transport = transport ?? session
        self.nowProvider = nowProvider
        self.sleepNanoseconds = sleepNanoseconds
        self.pollIntervalSeconds = pollIntervalSeconds
        self.maxPollAttempts = max(1, maxPollAttempts)
        self.healthOverlapCheck = healthOverlapCheck
        self.onUploadedReceipt = onUploadedReceipt
        self.onCredentialsUpdated = onCredentialsUpdated
    }

    // MARK: - Fail-Closed Ledger Readers

    func uploadedIDs() -> Set<String> {
        (try? readUploadedIDs()) ?? []
    }

    private func readUploadedIDs() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: uploadedLedgerURL.path) else { return [] }
        let list = try files.read([String].self, at: uploadedLedgerURL)
        return Set(list)
    }

    func uploadedReceipts() throws -> [String: StravaUploadedReceipt] {
        guard FileManager.default.fileExists(atPath: receiptsLedgerURL.path) else { return [:] }
        return try files.read([String: StravaUploadedReceipt].self, at: receiptsLedgerURL)
    }

    private func readAccepted() throws -> [String: Int] {
        guard FileManager.default.fileExists(atPath: acceptedURL.path) else { return [:] }
        return try files.read([String: Int].self, at: acceptedURL)
    }

    private func readInFlight() throws -> InFlightAttempt? {
        guard FileManager.default.fileExists(atPath: inFlightURL.path) else { return nil }
        return try files.read(InFlightAttempt.self, at: inFlightURL)
    }

    private func readBackoffs() throws -> [String: JobBackoff] {
        guard FileManager.default.fileExists(atPath: backoffURL.path) else { return [:] }
        return try files.read([String: JobBackoff].self, at: backoffURL)
    }

    func currentRateLimitState() throws -> StravaRateLimitSnapshot {
        guard FileManager.default.fileExists(atPath: rateLimitURL.path) else { return StravaRateLimitSnapshot() }
        return try files.read(StravaRateLimitSnapshot.self, at: rateLimitURL)
    }

    private func isAlreadyUploaded(
        storageKey: String,
        canonicalID: String,
        startUnix: Double,
        endUnix: Double,
        ids: Set<String>,
        receipts: [String: StravaUploadedReceipt]
    ) -> Bool {
        if ids.contains(storageKey) || ids.contains(canonicalID)
            || ids.contains(canonicalID.replacingOccurrences(of: "run-", with: "").uppercased()) {
            return true
        }
        if receipts[canonicalID] != nil { return true }
        return receipts.values.contains { $0.overlapsWindow(startUnix: startUnix, endUnix: endUnix) }
    }

    // MARK: - Enqueue & Inspection

    func enqueue(_ run: WatchRun) throws {
        guard run.phase == .finished else { return }
        let storageKey = run.id.uuidString
        let canonicalID = StravaCanonicalWorkout.canonicalRunID(for: run.id)
        let existingIDs = (try? readUploadedIDs()) ?? []
        let receipts = (try? uploadedReceipts()) ?? [:]
        let endUnix = (run.endedAt ?? run.startedAt).timeIntervalSince1970
        guard !isAlreadyUploaded(
            storageKey: storageKey,
            canonicalID: canonicalID,
            startUnix: run.startedAt.timeIntervalSince1970,
            endUnix: endUnix,
            ids: existingIDs,
            receipts: receipts
        ) else {
            return
        }
        try FileManager.default.createDirectory(at: legacyQueueDir, withIntermediateDirectories: true)
        let url = legacyQueueDir.appendingPathComponent(storageKey + ".json")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try files.write(run, to: url)
    }

    func enqueue(
        _ workout: StravaCanonicalWorkout,
        format: StravaUploadFormat = .fit,
        revision: Int = 1,
        ownerAthleteID: Int? = nil
    ) throws -> Bool {
        try workout.validateForUpload()
        let existingIDs = try readUploadedIDs()
        let receipts = try uploadedReceipts()
        guard !isAlreadyUploaded(
            storageKey: workout.canonicalID,
            canonicalID: workout.canonicalID,
            startUnix: workout.startedAtUnix,
            endUnix: workout.endedAtUnix,
            ids: existingIDs,
            receipts: receipts
        ) else {
            return false
        }
        try FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        let sanitized = workout.canonicalID.replacingOccurrences(of: "/", with: "_")
        let url = jobsDir.appendingPathComponent(sanitized + ".json")
        if FileManager.default.fileExists(atPath: url.path) {
            return false
        }
        let resolvedOwner = ownerAthleteID ?? (try? files.read(AccountMarker.self, at: accountURL))?.athleteID
        let job = QueuedJob(
            storageKey: workout.canonicalID,
            canonicalID: workout.canonicalID,
            workout: workout,
            legacyWatchRun: nil,
            format: format,
            createdAtUnix: nowProvider().timeIntervalSince1970,
            revision: revision,
            ownerAthleteID: resolvedOwner
        )
        try files.write(job, to: url)
        return true
    }

    /// Explicitly authorizes transferring a pending workout owned by another
    /// Strava athlete to `athleteID`. Without explicit call, another account's
    /// queued workout is never uploaded on account switch.
    func authorizeQueuedJob(canonicalID: String, forAthleteID athleteID: Int) throws -> Bool {
        let sanitized = canonicalID.replacingOccurrences(of: "/", with: "_")
        let url = jobsDir.appendingPathComponent(sanitized + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var job = try files.read(QueuedJob.self, at: url)
        job.ownerAthleteID = athleteID
        try files.write(job, to: url)
        return true
    }

    func markExternallyUploaded(
        canonicalID: String,
        externalID: String? = nil,
        activityID: Int? = nil,
        uploadID: Int? = nil,
        source: StravaWorkoutSource = .phoneGPSRun,
        sport: StravaSportKind = .run,
        startedAtUnix: Double,
        endedAtUnix: Double,
        distanceMeters: Double,
        legacyRunID: String? = nil,
        revision: Int? = nil,
        athleteID: Int? = nil
    ) throws {
        if let athleteID {
            _ = try switchAccount(to: athleteID)
        }
        let activeAthleteID = athleteID ?? (try? files.read(AccountMarker.self, at: accountURL))?.athleteID

        // Locate exact matching outbox storage keys BEFORE persisting uploaded IDs
        // so matching files are actually deleted once the durable receipt succeeds.
        var matchingStorageKeys: [String] = []
        if let urls = try? FileManager.default.contentsOfDirectory(at: jobsDir, includingPropertiesForKeys: nil) {
            for url in urls where url.pathExtension == "json" {
                guard let job = try? files.read(QueuedJob.self, at: url) else { continue }
                if job.canonicalID == canonicalID || job.storageKey == canonicalID ||
                    (legacyRunID != nil && job.storageKey == legacyRunID) {
                    matchingStorageKeys.append(job.storageKey)
                }
            }
        }
        if let urls = try? FileManager.default.contentsOfDirectory(at: legacyQueueDir, includingPropertiesForKeys: nil) {
            for url in urls where url.pathExtension == "json" {
                guard let run = try? files.read(WatchRun.self, at: url) else { continue }
                let runCanonical = StravaCanonicalWorkout.canonicalRunID(for: run.id)
                if runCanonical == canonicalID || run.id.uuidString == canonicalID ||
                    (legacyRunID != nil && run.id.uuidString == legacyRunID) {
                    matchingStorageKeys.append(run.id.uuidString)
                }
            }
        }

        var ids = try readUploadedIDs()
        ids.insert(canonicalID)
        if let legacyRunID { ids.insert(legacyRunID) }
        try files.write(Array(ids).sorted(), to: uploadedLedgerURL)

        var receipts = try uploadedReceipts()
        receipts[canonicalID] = StravaUploadedReceipt(
            canonicalID: canonicalID,
            externalID: externalID ?? "strap:\(canonicalID)",
            activityID: activityID,
            uploadID: uploadID,
            source: source,
            sport: sport,
            startedAtUnix: startedAtUnix,
            endedAtUnix: endedAtUnix,
            distanceMeters: distanceMeters,
            uploadedAtUnix: nowProvider().timeIntervalSince1970,
            revision: revision,
            athleteID: activeAthleteID
        )
        try files.write(receipts, to: receiptsLedgerURL)

        // Verify durable persisted receipt is readable on disk BEFORE removing any outbox file.
        let persistedIDs = try readUploadedIDs()
        let persistedReceipts = try uploadedReceipts()
        guard persistedIDs.contains(canonicalID),
              let savedReceipt = persistedReceipts[canonicalID],
              savedReceipt.canonicalID == canonicalID,
              savedReceipt.revision == revision,
              savedReceipt.athleteID == activeAthleteID else {
            throw CocoaError(.fileWriteUnknown)
        }

        for key in Set(matchingStorageKeys) {
            removeQueuedFile(for: key)
        }
    }

    func pendingRuns() -> [WatchRun] {
        let uploaded = uploadedIDs()
        let receipts = (try? uploadedReceipts()) ?? [:]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: legacyQueueDir,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { try? files.read(WatchRun.self, at: $0) }
            .filter { run in
                let canonical = StravaCanonicalWorkout.canonicalRunID(for: run.id)
                let endU = (run.endedAt ?? run.startedAt).timeIntervalSince1970
                return !isAlreadyUploaded(
                    storageKey: run.id.uuidString,
                    canonicalID: canonical,
                    startUnix: run.startedAt.timeIntervalSince1970,
                    endUnix: endU,
                    ids: uploaded,
                    receipts: receipts
                )
            }
            .sorted { $0.startedAt < $1.startedAt }
    }

    func pendingJobsCount() -> Int {
        pendingJobs().count
    }

    private func pendingJobs(activeAthleteID: Int? = nil) -> [QueuedJob] {
        let uploaded = uploadedIDs()
        let receipts = (try? uploadedReceipts()) ?? [:]
        let currentAthleteID = activeAthleteID ?? (try? files.read(AccountMarker.self, at: accountURL))?.athleteID
        var jobsByKey: [String: QueuedJob] = [:]

        if let urls = try? FileManager.default.contentsOfDirectory(at: jobsDir, includingPropertiesForKeys: nil) {
            for url in urls where url.pathExtension == "json" {
                if let job = try? files.read(QueuedJob.self, at: url) {
                    if let owner = job.ownerAthleteID, let current = currentAthleteID, owner != current {
                        continue
                    }
                    guard !isAlreadyUploaded(
                        storageKey: job.storageKey,
                        canonicalID: job.canonicalID,
                        startUnix: job.workout.startedAtUnix,
                        endUnix: job.workout.endedAtUnix,
                        ids: uploaded,
                        receipts: receipts
                    ) else { continue }
                    jobsByKey[job.canonicalID] = job
                }
            }
        }

        if let urls = try? FileManager.default.contentsOfDirectory(at: legacyQueueDir, includingPropertiesForKeys: nil) {
            for url in urls where url.pathExtension == "json" {
                guard let run = try? files.read(WatchRun.self, at: url) else { continue }
                let canonical = StravaCanonicalWorkout.canonicalRunID(for: run.id)
                let workout = WatchStravaGPXEncoder.canonicalWorkout(from: run)
                guard !isAlreadyUploaded(
                    storageKey: run.id.uuidString,
                    canonicalID: canonical,
                    startUnix: workout.startedAtUnix,
                    endUnix: workout.endedAtUnix,
                    ids: uploaded,
                    receipts: receipts
                ) else { continue }
                if jobsByKey[canonical] == nil {
                    let hasHR = workout.summaryAvgHeartRateBPM != nil
                    jobsByKey[canonical] = QueuedJob(
                        storageKey: run.id.uuidString,
                        canonicalID: canonical,
                        workout: workout,
                        legacyWatchRun: run,
                        format: hasHR ? .fit : .gpx,
                        createdAtUnix: run.endedAt?.timeIntervalSince1970 ?? run.startedAt.timeIntervalSince1970
                    )
                }
            }
        }

        return jobsByKey.values.sorted { $0.workout.startedAtUnix < $1.workout.startedAtUnix }
    }

    private func quarantineCorruptJobFilesIfAny() -> Int {
        var count = 0
        let dirs = [jobsDir, legacyQueueDir]
        for dir in dirs {
            guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            for url in urls where url.pathExtension == "json" {
                if dir == jobsDir {
                    if (try? files.read(QueuedJob.self, at: url)) == nil {
                        quarantineFile(url)
                        count += 1
                    }
                } else {
                    if (try? files.read(WatchRun.self, at: url)) == nil {
                        quarantineFile(url)
                        count += 1
                    }
                }
            }
        }
        return count
    }

    private func quarantineFile(_ url: URL) {
        try? FileManager.default.createDirectory(at: quarantineDir, withIntermediateDirectories: true)
        let dest = quarantineDir.appendingPathComponent("\(Int(nowProvider().timeIntervalSince1970))-\(url.lastPathComponent)")
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try? FileManager.default.moveItem(at: url, to: dest)
    }

    private func removeQueuedFile(for storageKey: String) {
        let sanitized = storageKey.replacingOccurrences(of: "/", with: "_")
        try? FileManager.default.removeItem(at: jobsDir.appendingPathComponent(sanitized + ".json"))
        try? FileManager.default.removeItem(at: legacyQueueDir.appendingPathComponent(storageKey + ".json"))
    }

    private func recordUploaded(
        job: QueuedJob,
        uploadID: Int?,
        activityID: Int?
    ) throws {
        var ids = try readUploadedIDs()
        ids.insert(job.storageKey)
        ids.insert(job.canonicalID)
        try files.write(Array(ids).sorted(), to: uploadedLedgerURL)

        let activeAthleteID = (try? files.read(AccountMarker.self, at: accountURL))?.athleteID
        var receipts = try uploadedReceipts()
        let receipt = StravaUploadedReceipt(
            canonicalID: job.canonicalID,
            externalID: job.workout.externalID,
            activityID: activityID,
            uploadID: uploadID,
            source: job.workout.source,
            sport: job.workout.sport,
            startedAtUnix: job.workout.startedAtUnix,
            endedAtUnix: job.workout.endedAtUnix,
            distanceMeters: job.workout.distanceMeters,
            uploadedAtUnix: nowProvider().timeIntervalSince1970,
            revision: job.revision,
            athleteID: activeAthleteID
        )
        receipts[job.canonicalID] = receipt
        try files.write(receipts, to: receiptsLedgerURL)

        let verifiedIDs = try readUploadedIDs()
        let verifiedReceipts = try uploadedReceipts()
        guard verifiedIDs.contains(job.canonicalID),
              verifiedReceipts[job.canonicalID]?.revision == job.revision else {
            throw CocoaError(.fileWriteUnknown)
        }

        var accepted = try readAccepted()
        if accepted.removeValue(forKey: job.storageKey) != nil || accepted.removeValue(forKey: job.canonicalID) != nil {
            try files.write(accepted, to: acceptedURL)
        }
        var backoffs = try readBackoffs()
        if backoffs.removeValue(forKey: job.storageKey) != nil || backoffs.removeValue(forKey: job.canonicalID) != nil {
            try files.write(backoffs, to: backoffURL)
        }
        if let inflight = try readInFlight(), inflight.canonicalID == job.canonicalID || inflight.storageKey == job.storageKey {
            try? FileManager.default.removeItem(at: inFlightURL)
        }
        removeQueuedFile(for: job.storageKey)
        onUploadedReceipt?(receipt)
    }

    private func markAccepted(storageKey: String, uploadID: Int) throws {
        var accepted = try readAccepted()
        accepted[storageKey] = uploadID
        try files.write(accepted, to: acceptedURL)
    }

    // MARK: - Flush & Reconciliation

    func flush(credentials: WatchStravaCredentials?) async -> WatchStravaUploadState {
        guard !isFlushing else { return .uploading }
        isFlushing = true
        defer { isFlushing = false }

        // Fail closed immediately on unreadable ledgers without mutating them.
        var uploadedIDSet: Set<String>
        var receipts: [String: StravaUploadedReceipt]
        var acceptedMap: [String: Int]
        var inFlight: InFlightAttempt?
        var backoffs: [String: JobBackoff]
        var rateLimit: StravaRateLimitSnapshot
        do {
            uploadedIDSet = try readUploadedIDs()
            receipts = try uploadedReceipts()
            acceptedMap = try readAccepted()
            inFlight = try readInFlight()
            backoffs = try readBackoffs()
            rateLimit = try currentRateLimitState()
        } catch {
            return .failed("Upload ledger is unreadable — raw data preserved")
        }

        if let athleteID = credentials?.athleteID {
            do {
                if try switchAccount(to: athleteID) {
                    uploadedIDSet = try readUploadedIDs()
                    receipts = try uploadedReceipts()
                    acceptedMap = try readAccepted()
                    inFlight = try readInFlight()
                    backoffs = try readBackoffs()
                    rateLimit = try currentRateLimitState()
                }
            } catch {
                return .failed("Could not isolate account ledger: \(error.localizedDescription)")
            }
        }

        _ = quarantineCorruptJobFilesIfAny()

        let pending = pendingJobs()
        if pending.isEmpty && acceptedMap.isEmpty && inFlight == nil {
            guard let credentials, credentials.isConfigured else { return .notConfigured }
            return .idle
        }

        guard var activeCreds = credentials, activeCreds.isConfigured else {
            return pending.isEmpty ? .notConfigured : .queued(pendingCount: pending.count)
        }
        guard !pending.isEmpty || !acceptedMap.isEmpty || inFlight != nil else { return .idle }

        let now = nowProvider()
        if rateLimit.blockedUntilUnix > now.timeIntervalSince1970 {
            let remaining = Int((rateLimit.blockedUntilUnix - now.timeIntervalSince1970).rounded(.up))
            return .failed("Strava rate limit active (\(remaining)s remaining)")
        }

        if activeCreds.needsRefresh(now: now) {
            do {
                activeCreds = try await refreshToken(activeCreds)
                try? credentialStore.save(activeCreds)
                onCredentialsUpdated?(activeCreds)
            } catch let oauthErr as StravaOAuthError {
                if case .revokedOrExpiredToken = oauthErr {
                    invalidateExpiredTokens(&activeCreds)
                }
                return .failed(oauthErr.localizedDescription)
            } catch {
                return .failed("Token refresh failed: \(error.localizedDescription)")
            }
        }

        var uploadedCount = 0
        var firstFailureMessage: String?

        for job in pending {
            if let backoff = backoffs[job.storageKey] ?? backoffs[job.canonicalID] {
                if backoff.permanentlyFailed {
                    if firstFailureMessage == nil { firstFailureMessage = backoff.lastError }
                    continue
                }
                if backoff.nextRetryUnix > nowProvider().timeIntervalSince1970 {
                    continue
                }
            }

            // Re-check canonical & overlap dedup plus HealthKit external dedup before uploading.
            let latestIDs = (try? readUploadedIDs()) ?? uploadedIDSet
            let latestReceipts = (try? uploadedReceipts()) ?? receipts
            if isAlreadyUploaded(
                storageKey: job.storageKey,
                canonicalID: job.canonicalID,
                startUnix: job.workout.startedAtUnix,
                endUnix: job.workout.endedAtUnix,
                ids: latestIDs,
                receipts: latestReceipts
            ) {
                try? markExternallyUploaded(
                    canonicalID: job.canonicalID,
                    externalID: job.workout.externalID,
                    source: job.workout.source,
                    sport: job.workout.sport,
                    startedAtUnix: job.workout.startedAtUnix,
                    endedAtUnix: job.workout.endedAtUnix,
                    distanceMeters: job.workout.distanceMeters,
                    legacyRunID: job.storageKey
                )
                continue
            }

            if activeCreds.allowHealthKitOverlapSuppression {
                let hasHealthOverlap: Bool
                if job.workout.source == .phoneWorkout && job.workout.savedToHealthKit {
                    hasHealthOverlap = true
                } else if let check = healthOverlapCheck {
                    hasHealthOverlap = await check(job.workout)
                } else {
                    hasHealthOverlap = false
                }
                if hasHealthOverlap {
                    // Skip direct Strava auto-upload when HealthKit/WorkoutPort relay already owns this workout.
                    continue
                }
            }

            do {
                // First reconcile any accepted uploadId from ledger (including across app relaunch).
                if let existingID = acceptedMap[job.storageKey] ?? acceptedMap[job.canonicalID] {
                    guard existingID > 0 else {
                        return .failed("Invalid accepted upload ID \(existingID)")
                    }
                    let outcome = try await confirmUploadWithRefresh(id: existingID, creds: &activeCreds, rateLimit: &rateLimit)
                    switch outcome {
                    case .ready(let activityID):
                        try recordUploaded(job: job, uploadID: existingID, activityID: activityID)
                        acceptedMap.removeValue(forKey: job.storageKey)
                        acceptedMap.removeValue(forKey: job.canonicalID)
                        uploadedCount += 1
                    case .duplicate(let activityID):
                        try recordUploaded(job: job, uploadID: existingID, activityID: activityID)
                        acceptedMap.removeValue(forKey: job.storageKey)
                        acceptedMap.removeValue(forKey: job.canonicalID)
                    case .stillProcessing:
                        try scheduleRetryBackoff(
                            for: job,
                            backoffs: &backoffs,
                            reason: "Upload \(existingID) is still processing on Strava",
                            retryAfter: nil
                        )
                    }
                    continue
                }

                // Response-loss recovery: if app terminated after sending POST before writing accepted ledger,
                // check Strava athlete activities by external_id / time window before uploading again.
                if let previousInFlight = inFlight,
                   previousInFlight.canonicalID == job.canonicalID || previousInFlight.storageKey == job.storageKey {
                    if case .matched(let matchedActivityID) = try await reconcileResponseLoss(
                        for: previousInFlight,
                        creds: &activeCreds,
                        rateLimit: &rateLimit
                    ) {
                        try recordUploaded(job: job, uploadID: previousInFlight.uploadID, activityID: matchedActivityID)
                        uploadedCount += 1
                        continue
                    }
                }

                // Build & strictly validate upload payload without inventing data.
                let payload = try buildUploadPayload(for: job)
                let attempt = InFlightAttempt(
                    storageKey: job.storageKey,
                    canonicalID: job.canonicalID,
                    externalID: job.workout.externalID,
                    startedAtUnix: job.workout.startedAtUnix,
                    endedAtUnix: job.workout.endedAtUnix,
                    payloadSHA256: StravaDigest.sha256Hex(payload.data),
                    attemptStartedUnix: nowProvider().timeIntervalSince1970,
                    uploadID: nil
                )
                try files.write(attempt, to: inFlightURL)

                let uploadResponse = try await uploadPayloadWithRefresh(
                    payload: payload,
                    job: job,
                    creds: &activeCreds,
                    rateLimit: &rateLimit
                )
                switch uploadResponse {
                case .accepted(let uploadID):
                    guard uploadID > 0 else {
                        return .failed("Invalid accepted upload ID \(uploadID)")
                    }
                    try markAccepted(storageKey: job.storageKey, uploadID: uploadID)
                    acceptedMap[job.storageKey] = uploadID
                    var updatedAttempt = attempt
                    updatedAttempt.uploadID = uploadID
                    try? files.write(updatedAttempt, to: inFlightURL)

                    let outcome = try await confirmUploadWithRefresh(id: uploadID, creds: &activeCreds, rateLimit: &rateLimit)
                    switch outcome {
                    case .ready(let activityID):
                        try recordUploaded(job: job, uploadID: uploadID, activityID: activityID)
                        acceptedMap.removeValue(forKey: job.storageKey)
                        uploadedCount += 1
                    case .duplicate(let activityID):
                        try recordUploaded(job: job, uploadID: uploadID, activityID: activityID)
                        acceptedMap.removeValue(forKey: job.storageKey)
                    case .stillProcessing:
                        try scheduleRetryBackoff(
                            for: job,
                            backoffs: &backoffs,
                            reason: "Upload \(uploadID) accepted; confirmation pending",
                            retryAfter: nil
                        )
                    }
                case .alreadyExists(let activityID):
                    try recordUploaded(job: job, uploadID: nil, activityID: activityID)
                    uploadedCount += 1
                }
            } catch let validationError as StravaUploadValidationError {
                do {
                    try markPermanentlyFailed(for: job, backoffs: &backoffs, reason: validationError.localizedDescription)
                } catch {
                    return .failed("Could not persist failed upload state: \(error.localizedDescription)")
                }
                if firstFailureMessage == nil { firstFailureMessage = validationError.localizedDescription }
                continue
            } catch let oauthErr as StravaOAuthError {
                if case .revokedOrExpiredToken = oauthErr {
                    invalidateExpiredTokens(&activeCreds)
                }
                return .failed(oauthErr.localizedDescription)
            } catch let transportError as StravaTransportError {
                switch transportError {
                case .unauthorized:
                    invalidateExpiredTokens(&activeCreds)
                    return .failed(StravaOAuthError.revokedOrExpiredToken.localizedDescription)
                case .rateLimited(let retryAfter):
                    do {
                        try scheduleRetryBackoff(
                            for: job,
                            backoffs: &backoffs,
                            reason: "Strava rate limit reached",
                            retryAfter: retryAfter
                        )
                    } catch {
                        return .failed("Could not persist rate-limit backoff: \(error.localizedDescription)")
                    }
                    return .failed("Strava rate limit reached (HTTP 429)")
                case .permanentUploadRejection(let message):
                    do {
                        try markPermanentlyFailed(for: job, backoffs: &backoffs, reason: message)
                    } catch {
                        return .failed("Could not persist failed upload state: \(error.localizedDescription)")
                    }
                    if firstFailureMessage == nil { firstFailureMessage = message }
                    continue
                case .transient(let message, let retryAfter):
                    do {
                        try scheduleRetryBackoff(for: job, backoffs: &backoffs, reason: message, retryAfter: retryAfter)
                    } catch {
                        return .failed("Could not persist retry backoff: \(error.localizedDescription)")
                    }
                    return .failed(message)
                }
            } catch {
                do {
                    try scheduleRetryBackoff(
                        for: job,
                        backoffs: &backoffs,
                        reason: error.localizedDescription,
                        retryAfter: nil
                    )
                } catch {
                    return .failed("Could not persist retry backoff: \(error.localizedDescription)")
                }
                return .failed(error.localizedDescription)
            }
        }

        if let failure = firstFailureMessage {
            return .failed(failure)
        }
        let remainingCount = pendingJobs().count
        if remainingCount > 0 {
            return .queued(pendingCount: remainingCount)
        }
        return uploadedCount > 0 ? .uploaded : .idle
    }

    private func invalidateExpiredTokens(_ creds: inout WatchStravaCredentials) {
        creds.accessToken = ""
        creds.refreshToken = ""
        creds.expiresAtUnix = 0
        try? credentialStore.save(creds)
        onCredentialsUpdated?(creds)
    }

    // MARK: - HTTP Operations

    private enum UploadPostResult {
        case accepted(Int)
        case alreadyExists(Int?)
    }

    private enum UploadConfirmResult {
        case ready(Int?)
        case duplicate(Int?)
        case stillProcessing
    }

    private enum StravaTransportError: Error {
        case unauthorized
        case rateLimited(TimeInterval?)
        case permanentUploadRejection(String)
        case transient(String, TimeInterval?)
    }

    private struct EncodedPayload {
        let data: Data
        let format: StravaUploadFormat
        let filename: String
    }

    private func buildUploadPayload(for job: QueuedJob) throws -> EncodedPayload {
        if let legacy = job.legacyWatchRun, job.format == .gpx {
            let hasGPS = legacy.segments.contains { $0.contains { $0.latitude.isFinite && $0.longitude.isFinite } }
            if hasGPS {
                let data = WatchStravaGPXEncoder.encode(run: legacy)
                return EncodedPayload(data: data, format: .gpx, filename: "\(job.canonicalID).gpx")
            }
        }
        switch job.format {
        case .fit:
            let data = try StravaActivityFileEncoder.encodeFIT(job.workout)
            return EncodedPayload(data: data, format: .fit, filename: "\(job.canonicalID).fit")
        case .tcx:
            let data = try StravaActivityFileEncoder.encodeTCX(job.workout)
            return EncodedPayload(data: data, format: .tcx, filename: "\(job.canonicalID).tcx")
        case .gpx:
            if let legacy = job.legacyWatchRun {
                let hasGPS = legacy.segments.contains { $0.contains { $0.latitude.isFinite && $0.longitude.isFinite } }
                if hasGPS {
                    return EncodedPayload(
                        data: WatchStravaGPXEncoder.encode(run: legacy),
                        format: .gpx,
                        filename: "\(job.canonicalID).gpx"
                    )
                }
            }
            let data = try StravaActivityFileEncoder.encodeFIT(job.workout)
            return EncodedPayload(data: data, format: .fit, filename: "\(job.canonicalID).fit")
        }
    }

    private func refreshToken(_ creds: WatchStravaCredentials) async throws -> WatchStravaCredentials {
        guard creds.canRefresh else {
            throw StravaOAuthError.revokedOrExpiredToken
        }
        let tokenURL = try StravaOAuthProtocol.validateTokenEndpoint(creds.tokenEndpointURL)
        let req = try StravaOAuthProtocol.refreshRequest(
            clientId: creds.clientId,
            clientSecret: creds.clientSecret,
            refreshToken: creds.refreshToken,
            tokenURL: tokenURL
        )
        let (data, response) = try await transport.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw StravaTransportError.transient("Invalid OAuth response", nil)
        }
        if http.statusCode == 400 || http.statusCode == 401 {
            throw StravaOAuthError.revokedOrExpiredToken
        }
        guard (200..<300).contains(http.statusCode) else {
            throw StravaOAuthError.tokenExchangeFailed(http.statusCode, "Refresh rejected")
        }
        struct TokenResp: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_at: TimeInterval
        }
        let decoded = try JSONDecoder().decode(TokenResp.self, from: data)
        var updated = creds
        updated.accessToken = decoded.access_token
        if let newRefresh = decoded.refresh_token, !newRefresh.isEmpty {
            updated.refreshToken = newRefresh
        }
        updated.expiresAtUnix = decoded.expires_at
        return updated
    }

    private struct StravaUploadResponse: Decodable {
        let id: Int?
        let activity_id: Int?
        let external_id: String?
        let error: String?
        let status: String?
    }

    private func uploadPayloadWithRefresh(
        payload: EncodedPayload,
        job: QueuedJob,
        creds: inout WatchStravaCredentials,
        rateLimit: inout StravaRateLimitSnapshot
    ) async throws -> UploadPostResult {
        do {
            return try await uploadPayload(payload: payload, job: job, accessToken: creds.accessToken, rateLimit: &rateLimit)
        } catch StravaTransportError.unauthorized {
            guard creds.canRefresh else { throw StravaTransportError.unauthorized }
            creds = try await refreshToken(creds)
            try? credentialStore.save(creds)
            onCredentialsUpdated?(creds)
            return try await uploadPayload(payload: payload, job: job, accessToken: creds.accessToken, rateLimit: &rateLimit)
        }
    }

    private func uploadPayload(
        payload: EncodedPayload,
        job: QueuedJob,
        accessToken: String,
        rateLimit: inout StravaRateLimitSnapshot
    ) async throws -> UploadPostResult {
        var req = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        let boundary = "Boundary-\(UUID().uuidString)"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField("data_type", payload.format.dataType)
        appendField("external_id", job.workout.externalID)
        appendField("name", job.workout.title)
        appendField("sport_type", job.workout.sport.stravaSportType)
        if job.workout.isIndoor {
            appendField("trainer", "1")
        }
        let desc = job.workout.formattedDescription
        if !desc.isEmpty {
            appendField("description", desc)
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(payload.filename)\"\r\n".utf8))
        body.append(Data("Content-Type: \(payload.format.mimeType)\r\n\r\n".utf8))
        body.append(payload.data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = body

        let (data, response) = try await transport.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw StravaTransportError.transient("No HTTP response from Strava", nil)
        }
        rateLimit.update(from: http, now: nowProvider())
        try? files.write(rateLimit, to: rateLimitURL)

        if http.statusCode == 401 {
            throw StravaTransportError.unauthorized
        }
        if http.statusCode == 429 {
            let delay = max(5, rateLimit.blockedUntilUnix - nowProvider().timeIntervalSince1970)
            throw StravaTransportError.rateLimited(delay)
        }
        if http.statusCode == 409 {
            let accepted = try? JSONDecoder().decode(StravaUploadResponse.self, from: data)
            if let aid = accepted?.activity_id, aid > 0 {
                return .alreadyExists(aid)
            }
            if let msg = accepted?.error, msg.lowercased().contains("duplicate") {
                return .alreadyExists(extractDuplicateActivityID(from: msg))
            }
            return .alreadyExists(nil)
        }
        if http.statusCode == 400 || http.statusCode == 422 {
            let msg = (try? JSONDecoder().decode(StravaUploadResponse.self, from: data))?.error
                ?? "Strava rejected activity file (HTTP \(http.statusCode))"
            throw StravaTransportError.permanentUploadRejection(msg)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw StravaTransportError.transient("Upload rejected (HTTP \(http.statusCode))", nil)
        }
        let accepted = try JSONDecoder().decode(StravaUploadResponse.self, from: data)
        if let err = accepted.error, !err.isEmpty {
            if err.lowercased().contains("duplicate") {
                return .alreadyExists(accepted.activity_id ?? extractDuplicateActivityID(from: err))
            }
            throw StravaTransportError.permanentUploadRejection(err)
        }
        guard let id = accepted.id, id > 0 else {
            throw StravaTransportError.transient("Strava did not return a valid upload ID", nil)
        }
        return .accepted(id)
    }

    private func confirmUploadWithRefresh(
        id: Int,
        creds: inout WatchStravaCredentials,
        rateLimit: inout StravaRateLimitSnapshot
    ) async throws -> UploadConfirmResult {
        do {
            return try await confirmUpload(id: id, accessToken: creds.accessToken, rateLimit: &rateLimit)
        } catch StravaTransportError.unauthorized {
            guard creds.canRefresh else { throw StravaTransportError.unauthorized }
            creds = try await refreshToken(creds)
            try? credentialStore.save(creds)
            onCredentialsUpdated?(creds)
            return try await confirmUpload(id: id, accessToken: creds.accessToken, rateLimit: &rateLimit)
        }
    }

    private func confirmUpload(
        id: Int,
        accessToken: String,
        rateLimit: inout StravaRateLimitSnapshot
    ) async throws -> UploadConfirmResult {
        for attempt in 0..<maxPollAttempts {
            var request = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads/\(id)")!)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await transport.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw StravaTransportError.transient("Invalid Strava upload status response", nil)
            }
            rateLimit.update(from: http, now: nowProvider())
            try? files.write(rateLimit, to: rateLimitURL)

            if http.statusCode == 401 { throw StravaTransportError.unauthorized }
            if http.statusCode == 429 {
                let delay = max(5, rateLimit.blockedUntilUnix - nowProvider().timeIntervalSince1970)
                throw StravaTransportError.rateLimited(delay)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw StravaTransportError.transient("Strava upload confirmation failed (HTTP \(http.statusCode))", nil)
            }
            let status = try JSONDecoder().decode(StravaUploadResponse.self, from: data)
            if let error = status.error, !error.isEmpty {
                if error.lowercased().contains("duplicate") {
                    return .duplicate(status.activity_id ?? extractDuplicateActivityID(from: error))
                }
                throw StravaTransportError.permanentUploadRejection(error)
            }
            if let activityID = status.activity_id, activityID > 0 {
                return .ready(activityID)
            }
            if attempt < maxPollAttempts - 1, pollIntervalSeconds > 0 {
                await sleepNanoseconds(UInt64(pollIntervalSeconds * 1_000_000_000))
            }
        }
        return .stillProcessing
    }

    private enum ReconcileResult {
        case matched(Int?)
        case notFound
    }

    private func reconcileResponseLoss(
        for attempt: InFlightAttempt,
        creds: inout WatchStravaCredentials,
        rateLimit: inout StravaRateLimitSnapshot
    ) async throws -> ReconcileResult {
        if let uid = attempt.uploadID, uid > 0 {
            let confirmed = try await confirmUploadWithRefresh(id: uid, creds: &creds, rateLimit: &rateLimit)
            switch confirmed {
            case .ready(let aid), .duplicate(let aid): return .matched(aid)
            case .stillProcessing: return .notFound
            }
        }
        guard creds.hasReadScope else { return .notFound }
        let after = Int(max(0, attempt.startedAtUnix - 120))
        let before = Int(attempt.endedAtUnix + 120)
        var components = URLComponents(string: "https://www.strava.com/api/v3/athlete/activities")!
        components.queryItems = [
            URLQueryItem(name: "after", value: String(after)),
            URLQueryItem(name: "before", value: String(before)),
            URLQueryItem(name: "per_page", value: "30"),
        ]
        var req = URLRequest(url: components.url!)
        req.setValue("Bearer \(creds.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport.data(for: req)
        guard let http = response as? HTTPURLResponse else { return .notFound }
        rateLimit.update(from: http, now: nowProvider())
        try? files.write(rateLimit, to: rateLimitURL)
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw StravaTransportError.unauthorized }
            return .notFound
        }
        struct ActivitySummary: Decodable {
            let id: Int
            let external_id: String?
            let start_date: String?
            let elapsed_time: Double?
        }
        guard let list = try? JSONDecoder().decode([ActivitySummary].self, from: data) else { return .notFound }
        if let exact = list.first(where: { $0.external_id == attempt.externalID }) {
            return .matched(exact.id)
        }
        let iso = ISO8601DateFormatter()
        for act in list {
            if let s = act.start_date, let date = iso.date(from: s) {
                let actStart = date.timeIntervalSince1970
                let actEnd = actStart + (act.elapsed_time ?? 0)
                let probe = StravaUploadedReceipt(
                    canonicalID: attempt.canonicalID,
                    externalID: attempt.externalID,
                    activityID: act.id,
                    uploadID: nil,
                    source: .phoneWorkout,
                    sport: .workout,
                    startedAtUnix: actStart,
                    endedAtUnix: actEnd,
                    distanceMeters: 0,
                    uploadedAtUnix: 0
                )
                if probe.overlapsWindow(startUnix: attempt.startedAtUnix, endUnix: attempt.endedAtUnix) {
                    return .matched(act.id)
                }
            }
        }
        return .notFound
    }

    private func extractDuplicateActivityID(from errorText: String) -> Int? {
        let tokens = errorText.split { !$0.isNumber }
        return tokens.compactMap { Int($0) }.last
    }

    private func scheduleRetryBackoff(
        for job: QueuedJob,
        backoffs: inout [String: JobBackoff],
        reason: String,
        retryAfter: TimeInterval?
    ) throws {
        let prior = backoffs[job.storageKey] ?? backoffs[job.canonicalID]
        let nextAttempts = (prior?.attemptCount ?? 0) + 1
        let delay = StravaRetryPolicy.backoffSeconds(attempt: nextAttempts - 1, retryAfterSeconds: retryAfter)
        let entry = JobBackoff(
            attemptCount: nextAttempts,
            nextRetryUnix: nowProvider().timeIntervalSince1970 + delay,
            lastError: reason,
            permanentlyFailed: false
        )
        backoffs[job.storageKey] = entry
        try files.write(backoffs, to: backoffURL)
    }

    private func markPermanentlyFailed(
        for job: QueuedJob,
        backoffs: inout [String: JobBackoff],
        reason: String
    ) throws {
        let prior = backoffs[job.storageKey] ?? backoffs[job.canonicalID]
        backoffs[job.storageKey] = JobBackoff(
            attemptCount: (prior?.attemptCount ?? 0) + 1,
            nextRetryUnix: .greatestFiniteMagnitude,
            lastError: reason,
            permanentlyFailed: true
        )
        try files.write(backoffs, to: backoffURL)
    }
}
