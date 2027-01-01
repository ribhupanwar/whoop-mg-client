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
        // Missing scope metadata is not proof of permission. Older credentials
        // must reauthorize before an upload can be attempted.
        guard let grantedScope,
              !grantedScope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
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

    static func clear() { _ = clearVerified() }

    /// A nil load alone can mean that Keychain is currently inaccessible.
    /// Confirm deletion status and the exact item's absence; never fetch a
    /// token merely to verify that it was deleted.
    static func clearVerified() -> Bool {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let deleted = SecItemDelete(query as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return false }
        var verify = query
        verify[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(verify as CFDictionary, nil) == errSecItemNotFound
        #else
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        fallbackData = nil
        return fallbackData == nil
        #endif
    }
}

/// Explicit persistence boundary for OAuth and token refresh. Production callers
/// use only the Keychain; tests may inject an isolated synthetic store.
struct WatchStravaCredentialStore {
    let load: () -> WatchStravaCredentials?
    let save: (WatchStravaCredentials) throws -> Void
    let clear: () -> Void
    private let verifiedClear: (() -> Bool)?

    init(load: @escaping () -> WatchStravaCredentials?, save: @escaping (WatchStravaCredentials) throws -> Void,
         clear: @escaping () -> Void, verifiedClear: (() -> Bool)? = nil) {
        self.load = load; self.save = save; self.clear = clear; self.verifiedClear = verifiedClear
    }

    func clearAndVerify() -> Bool {
        if let verifiedClear { return verifiedClear() }
        // Injectable stores support deterministic read-back failure tests.
        clear()
        return load() == nil
    }

    static var keychain: Self {
        Self(load: WatchStravaKeychain.load, save: WatchStravaKeychain.save, clear: WatchStravaKeychain.clear,
             verifiedClear: WatchStravaKeychain.clearVerified)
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
    enum LocalRevocationResult: Equatable {
        case verifiedCleared
        case durableHold
        case unverified

        var message: String {
            switch self {
            case .verifiedCleared: return "Strava authorization revoked locally and Keychain cleared."
            case .durableHold: return "Strava uploads blocked locally. Keychain clearance could not be verified; explicit authorization required."
            case .unverified: return "Strava uploads stopped in this session. Durable revocation and Keychain clearance could not be verified; do not rely on revocation after relaunch."
            }
        }
    }

    struct QueuedJob: Codable {
        let storageKey: String
        let canonicalID: String
        let workout: StravaCanonicalWorkout
        var legacyWatchRun: WatchRun?
        var format: StravaUploadFormat
        var createdAtUnix: TimeInterval
        var revision: Int = 1
        var ownerAthleteID: Int? = nil
        // Nil means a preexisting job whose admission origin was not recorded.
        // Preserve compatibility; do not relabel it as known manual or automatic.
        var automaticallyQueued: Bool? = nil

        init(
            storageKey: String,
            canonicalID: String,
            workout: StravaCanonicalWorkout,
            legacyWatchRun: WatchRun?,
            format: StravaUploadFormat,
            createdAtUnix: TimeInterval,
            revision: Int = 1,
            ownerAthleteID: Int? = nil,
            automaticallyQueued: Bool? = nil
        ) {
            self.storageKey = storageKey
            self.canonicalID = canonicalID
            self.workout = workout
            self.legacyWatchRun = legacyWatchRun
            self.format = format
            self.createdAtUnix = createdAtUnix
            self.revision = revision
            self.ownerAthleteID = ownerAthleteID
            self.automaticallyQueued = automaticallyQueued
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
            automaticallyQueued = try c.decodeIfPresent(Bool.self, forKey: .automaticallyQueued)
        }
    }

    // Keep the original flat WatchRun JSON decodable by earlier app versions.
    // Only new admissions with known ownership write this optional Strava field.
    private struct LegacyQueuedRun: Codable {
        let run: WatchRun
        let ownerAthleteID: Int?
        private enum CodingKeys: String, CodingKey { case ownerAthleteID = "stravaOwnerAthleteID" }

        init(run: WatchRun, ownerAthleteID: Int?) {
            self.run = run
            self.ownerAthleteID = ownerAthleteID
        }

        init(from decoder: Decoder) throws {
            run = try WatchRun(from: decoder)
            ownerAthleteID = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Int.self, forKey: .ownerAthleteID)
        }

        func encode(to encoder: Encoder) throws {
            try run.encode(to: encoder)
            var keyed = encoder.container(keyedBy: CodingKeys.self)
            try keyed.encodeIfPresent(ownerAthleteID, forKey: .ownerAthleteID)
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
    // The queue is shared by async phone/watch upload callers. Account ledger
    // selection, credential mutation and receipt writes must be one synchronous
    // scope; never hold this lock across a network or HealthKit await.
    private let authorizationLock = NSRecursiveLock()
    private var isFlushing = false
    private var authorizationEpoch = UUID()
    private var authorizationRevoked = false
    private struct RevocationHold: Codable, Equatable {
        let version: Int
        let revision: UUID
    }
    private var revocationHoldURL: URL { files.root.appendingPathComponent("strava_authorization_revoked.json") }
    private enum RevocationMarkerState { case absent, present, unreadable }
    private var revocationMarkerState: RevocationMarkerState {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: revocationHoldURL.path)
            return .present
        } catch {
            let ns = error as NSError
            // Only established absence opens the gate. A malformed regular
            // file, dangling link, directory, or inaccessible path never does.
            if ns.domain == NSPOSIXErrorDomain && ns.code == 2 { return .absent }
            if ns.domain == NSCocoaErrorDomain,
               ns.code == CocoaError.fileNoSuchFile.rawValue || ns.code == CocoaError.fileReadNoSuchFile.rawValue {
                if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
                   underlying.domain == NSPOSIXErrorDomain && underlying.code != 2 { return .unreadable }
                return .absent
            }
            return .unreadable
        }
    }
    private var hasRevocationHold: Bool { revocationMarkerState != .absent }
    private static let revocationHoldMessage = "Strava authorization revoked locally. Explicit authorization required; queued workouts retained."
    private struct FlushScope: Equatable {
        let epoch: UUID
        let id: UUID
        let athleteID: Int?
    }
    private var activeFlushScope: FlushScope?
    private var expectedStoredCredentials: WatchStravaCredentials?
    private enum AuthorizationChanged: LocalizedError {
        case invalidated, explicitAthleteRequired
        var errorDescription: String? {
            switch self {
            case .invalidated: return WatchStravaUploadQueue.authorizationChangedMessage
            case .explicitAthleteRequired: return "Strava revocation hold retained. Sign in with a verified athlete account before uploading."
            }
        }
    }
    private static let authorizationChangedMessage = "Strava authorization changed. Unconfirmed upload and local workout retained. Reconcile with the original account before retrying."

    private func accountMarker() throws -> Int? {
        guard FileManager.default.fileExists(atPath: accountURL.path) else { return nil }
        return try files.read(AccountMarker.self, at: accountURL).athleteID
    }

    // A current account's archive should contain no scoped files: they are
    // moved into the active root on successful restoration. Their presence
    // is evidence of an interrupted/ambiguous switch, not permission to erase
    // an unconfirmed POST. Preserve both sides and stop until reconciled.
    private func requireConsistentCurrentArchive(_ athleteID: Int?) throws {
        // Presence (including a malformed intent) is itself a hold. There is
        // no automatic crash recovery or permission to retry a pending POST.
        guard !FileManager.default.fileExists(atPath: switchIntentURL.path) else {
            throw AuthorizationChanged.invalidated
        }
        guard let athleteID else { return }
        let archive = athletesDir.appendingPathComponent(String(athleteID), isDirectory: true)
        guard FileManager.default.fileExists(atPath: archive.path) else { return }
        let names = try FileManager.default.contentsOfDirectory(atPath: archive.path)
        guard !names.contains(where: { accountScopedFilenames.contains($0) }) else {
            throw AuthorizationChanged.invalidated
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        authorizationLock.lock()
        defer { authorizationLock.unlock() }
        return try body()
    }

    private func withScope<T>(_ scope: FlushScope, _ body: () throws -> T) throws -> T {
        try locked {
            guard activeFlushScope == scope, authorizationEpoch == scope.epoch,
                  !authorizationRevoked, !hasRevocationHold, credentialStore.load() == expectedStoredCredentials,
                  try accountMarker() == scope.athleteID else { throw AuthorizationChanged.invalidated }
            try requireConsistentCurrentArchive(scope.athleteID)
            return try body()
        }
    }

    private func requireScope(_ scope: FlushScope) throws {
        try withScope(scope) {}
    }

    private func scopedRequest(_ request: URLRequest, scope: FlushScope) async throws -> (Data, URLResponse) {
        try requireScope(scope)
        do {
            let response = try await transport.data(for: request)
            try requireScope(scope)
            return response
        } catch {
            // An error from a stale request cannot mutate the new account's ledger or credentials.
            try requireScope(scope)
            throw error
        }
    }

    private func persistRefreshedCredentials(_ credentials: WatchStravaCredentials, scope: FlushScope) throws {
        try withScope(scope) {
            try credentialStore.save(credentials)
            expectedStoredCredentials = credentials
            onCredentialsUpdated?(credentials)
        }
    }

    /// Explicit user authorization (also on same-athlete preference/token changes).
    /// Retain the old attempt and outbox until its own account can reconcile.
    func replaceAuthorization(_ credentials: WatchStravaCredentials, explicitNewAuthorization: Bool = true) throws {
        try locked {
            let held = hasRevocationHold
            guard explicitNewAuthorization || (!authorizationRevoked && !held) else { throw AuthorizationChanged.invalidated }
            let heldBytes: Data?
            if held {
                // A new unidentified manual token cannot prove which athlete
                // is taking over after revocation, even if Keychain can save it.
                guard credentials.isConfigured, let athlete = credentials.athleteID, athlete > 0 else {
                    throw AuthorizationChanged.explicitAthleteRequired
                }
                let attributes = try FileManager.default.attributesOfItem(atPath: revocationHoldURL.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      let size = attributes[.size] as? NSNumber, size.int64Value >= 0, size.int64Value <= 4096 else {
                    throw AuthorizationChanged.invalidated
                }
                heldBytes = try Data(contentsOf: revocationHoldURL)
            } else { heldBytes = nil }
            authorizationEpoch = UUID()
            authorizationRevoked = true
            try requireConsistentCurrentArchive(try accountMarker())
            if let athlete = credentials.athleteID { _ = try switchAccountLocked(to: athlete) }
            try credentialStore.save(credentials)
            guard credentialStore.load() == credentials else { throw AuthorizationChanged.invalidated }
            if let heldBytes {
                // Retire only the exact regular marker which this explicit
                // known-account authorization began with. Never recursively
                // delete a directory or silently retire a changed marker.
                let attributes = try FileManager.default.attributesOfItem(atPath: revocationHoldURL.path)
                guard try accountMarker() == credentials.athleteID,
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      try Data(contentsOf: revocationHoldURL) == heldBytes else { throw AuthorizationChanged.invalidated }
                try FileManager.default.removeItem(at: revocationHoldURL)
                guard !hasRevocationHold else { throw AuthorizationChanged.invalidated }
            }
            authorizationRevoked = false
        }
    }

    /// Even explicit OAuth cannot borrow uncertain account-scoped storage.
    /// Local revocation remains possible; no external request is needed to hold.
    func hasConsistentAuthorizationStorage() -> Bool {
        locked {
            do {
                let current = try accountMarker()
                try requireConsistentCurrentArchive(current)
                let legacy = try unresolvedLegacyKeys(at: unassociatedArchive)
                if current == nil {
                    guard legacy.isEmpty, try scopedLedgerManifest(at: unassociatedArchive).isEmpty else { return false }
                    _ = try unresolvedLegacyKeys(at: files.root)
                }
                return true
            } catch { return false }
        }
    }

    func authorizedCredentials() -> WatchStravaCredentials? {
        locked {
            guard !authorizationRevoked, !hasRevocationHold, hasConsistentAuthorizationStorage() else { return nil }
            return credentialStore.load()
        }
    }

    func requiresExplicitAuthorization() -> Bool { locked { hasRevocationHold } }

    @discardableResult
    func revokeLocalAuthorization() -> LocalRevocationResult {
        locked {
            authorizationEpoch = UUID()
            authorizationRevoked = true
            // Write a token-free durable hold before attempting Keychain clear:
            // even a denied clear cannot revive a stale token on relaunch.
            var durable = revocationMarkerState == .present
            let existingType = (try? FileManager.default.attributesOfItem(atPath: revocationHoldURL.path))?[.type] as? FileAttributeType
            if !durable || existingType == .typeRegular {
                // Refresh an ordinary marker's revision on a new explicit
                // revoke; preserve an unexpected directory or link unchanged.
                let marker = RevocationHold(version: 1, revision: UUID())
                do {
                    try files.write(marker, to: revocationHoldURL)
                    let readBack = try files.read(RevocationHold.self, at: revocationHoldURL)
                    durable = readBack == marker || revocationMarkerState == .present
                } catch {
                    // An extant malformed marker is itself a fail-closed hold.
                    durable = revocationMarkerState == .present
                }
            }
            let cleared = credentialStore.clearAndVerify()
            if cleared { return .verifiedCleared }
            return durable ? .durableHold : .unverified
        }
    }

    struct AccountMarker: Codable, Equatable {
        var athleteID: Int?
    }

    private struct AccountSwitchIntent: Codable, Equatable {
        let fromAthleteID: Int?
        let toAthleteID: Int
        let previousActive: [String: String]
        let targetArchived: [String: String]
    }

    private var switchIntentURL: URL { files.root.appendingPathComponent("strava_account_switch_pending.json") }
    private var accountURL: URL { files.root.appendingPathComponent("strava_account.json") }
    private var athletesDir: URL { files.root.appendingPathComponent("strava_athletes", isDirectory: true) }
    private var unassociatedArchive: URL { athletesDir.appendingPathComponent("unassociated", isDirectory: true) }
    private var uploadedLedgerURL: URL { files.root.appendingPathComponent("strava_uploaded.json") }
    private var receiptsLedgerURL: URL { files.root.appendingPathComponent("strava_receipts.json") }
    private var acceptedURL: URL { files.root.appendingPathComponent("strava_accepted.json") }
    private var inFlightURL: URL { files.root.appendingPathComponent("strava_inflight.json") }
    private var backoffURL: URL { files.root.appendingPathComponent("strava_backoff.json") }
    private var rateLimitURL: URL { files.root.appendingPathComponent("strava_rate_limit.json") }
    private var legacyQueueDir: URL { files.root.appendingPathComponent("strava_queue", isDirectory: true) }
    private var jobsDir: URL { files.root.appendingPathComponent("strava_jobs", isDirectory: true) }
    private var quarantineDir: URL { files.root.appendingPathComponent("strava_quarantine", isDirectory: true) }
    private var unresolvedReceiptsDir: URL { files.root.appendingPathComponent("strava_unresolved_receipts", isDirectory: true) }

    private struct UnresolvedExternalReceipt: Codable, Equatable {
        let receipt: StravaUploadedReceipt
        let legacyRunID: String?
    }

    private func unresolvedReceiptFolder(canonicalID: String) -> URL {
        unresolvedReceiptsDir.appendingPathComponent(StravaDigest.sha256Hex(Data(canonicalID.utf8)), isDirectory: true)
    }

    /// Cross-device delivery carries its original athlete ID. Unknown or
    /// mismatched identities are not evidence to remove a local queued job.
    func receiveExternalReceipt(_ receipt: StravaUploadedReceipt, legacyRunID: String?) throws -> Bool {
        try locked {
            let unresolved = UnresolvedExternalReceipt(receipt: receipt, legacyRunID: legacyRunID)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let digest = StravaDigest.sha256Hex(try encoder.encode(unresolved))
            let destination = unresolvedReceiptFolder(canonicalID: receipt.canonicalID).appendingPathComponent(digest + ".json")
            // Preserve the original receipt before attempting any ledger mutation.
            try files.write(unresolved, to: destination)
            let credentials = credentialStore.load()
            let marker = try accountMarker()
            try requireConsistentCurrentArchive(marker)
            guard Self.receiptIdentityMatches(canonicalID: receipt.canonicalID, externalID: receipt.externalID, legacyRunID: legacyRunID),
                  let owner = receipt.athleteID, let activity = receipt.activityID, activity > 0,
                  !authorizationRevoked, !hasRevocationHold,
                  credentials?.isConfigured == true, credentials?.athleteID == owner,
                  marker == nil || marker == owner else { return false }
            try applyVerifiedExternalReceipt(unresolved)
            try FileManager.default.removeItem(at: destination)
            return true
        }
    }

    private static func receiptIdentityMatches(canonicalID: String, externalID: String?, legacyRunID: String?) -> Bool {
        guard !canonicalID.isEmpty, externalID == nil || externalID == "strap:\(canonicalID)" else { return false }
        if let legacyRunID {
            guard let uuid = UUID(uuidString: legacyRunID),
                  StravaCanonicalWorkout.canonicalRunID(for: uuid) == canonicalID else { return false }
        }
        return true
    }

    private func applyVerifiedExternalReceipt(_ pending: UnresolvedExternalReceipt) throws {
        let receipt = pending.receipt
        guard Self.receiptIdentityMatches(canonicalID: receipt.canonicalID, externalID: receipt.externalID, legacyRunID: pending.legacyRunID),
              let owner = receipt.athleteID, let activity = receipt.activityID, activity > 0 else {
            throw AuthorizationChanged.invalidated
        }
        try markExternallyUploaded(canonicalID: receipt.canonicalID, externalID: receipt.externalID,
            activityID: activity, uploadID: receipt.uploadID, source: receipt.source, sport: receipt.sport,
            startedAtUnix: receipt.startedAtUnix, endedAtUnix: receipt.endedAtUnix,
            distanceMeters: receipt.distanceMeters, legacyRunID: pending.legacyRunID,
            revision: receipt.revision, athleteID: owner)
    }

    private func reconcileRetainedExternalReceipts(scope: FlushScope) throws {
        try withScope(scope) {
            guard let athlete = scope.athleteID,
                  credentialStore.load()?.athleteID == athlete,
                  FileManager.default.fileExists(atPath: unresolvedReceiptsDir.path) else { return }
            for folder in try FileManager.default.contentsOfDirectory(at: unresolvedReceiptsDir, includingPropertiesForKeys: nil) {
                for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
                    let pending = try files.read(UnresolvedExternalReceipt.self, at: url)
                    guard pending.receipt.athleteID == athlete, (pending.receipt.activityID ?? 0) > 0 else { continue }
                    // A verified same-account receipt can settle after reactivation.
                    // Conflict remains unresolved; never remove another athlete's queued job.
                    do { try applyVerifiedExternalReceipt(pending); try FileManager.default.removeItem(at: url) }
                    catch { continue }
                }
            }
        }
    }

    private func hasUnresolvedExternalReceipt(for job: QueuedJob, athleteID: Int?) throws -> Bool {
        let folder = unresolvedReceiptFolder(canonicalID: job.canonicalID)
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return false }
        for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
            let pending = try files.read(UnresolvedExternalReceipt.self, at: url)
            guard pending.receipt.canonicalID == job.canonicalID else { throw AuthorizationChanged.invalidated }
            // A known different athlete's receipt does not claim ownership of this
            // account's job. Unknown identity, or same-account unresolved proof,
            // must not trigger another automatic POST for the exact canonical ID.
            if pending.receipt.athleteID == nil || athleteID == nil || pending.receipt.athleteID == athleteID { return true }
        }
        return false
    }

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

    private func scopedLedgerManifest(at directory: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        for name in accountScopedFilenames {
            let url = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                result[name] = StravaDigest.sha256Hex(try Data(contentsOf: url))
            }
        }
        return result
    }

    // Legacy unscoped ledger evidence may have been written by a manual token
    // without an athlete ID. Never transfer that evidence to a later account.
    // Retain the original bytes and block only the exact IDs they can name.
    private func unresolvedLegacyKeys(at archive: URL) throws -> Set<String> {
        var keys = Set<String>()
        func read<T: Decodable>(_ type: T.Type, name: String) throws -> T? {
            let url = archive.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try files.read(type, at: url)
        }
        if let ids = try read([String].self, name: "strava_uploaded.json") { keys.formUnion(ids) }
        if let receipts = try read([String: StravaUploadedReceipt].self, name: "strava_receipts.json") {
            keys.formUnion(receipts.keys)
            keys.formUnion(receipts.values.map(\.canonicalID))
        }
        if let accepted = try read([String: Int].self, name: "strava_accepted.json") { keys.formUnion(accepted.keys) }
        if let attempt = try read(InFlightAttempt.self, name: "strava_inflight.json") {
            keys.insert(attempt.storageKey); keys.insert(attempt.canonicalID)
        }
        if let backoff = try read([String: JobBackoff].self, name: "strava_backoff.json") { keys.formUnion(backoff.keys) }
        // A malformed scoped ledger is not an empty ledger.
        _ = try read(StravaRateLimitSnapshot.self, name: "strava_rate_limit.json")
        for key in Array(keys) {
            if let id = UUID(uuidString: key) {
                keys.insert(StravaCanonicalWorkout.canonicalRunID(for: id))
            }
        }
        return keys
    }

    private func legacyEvidenceHolds(_ job: QueuedJob, keys: Set<String>) -> Bool {
        if keys.contains(job.canonicalID) || keys.contains(job.storageKey) { return true }
        if job.canonicalID.hasPrefix("run-"), let id = UUID(uuidString: String(job.canonicalID.dropFirst(4))) {
            return keys.contains(id.uuidString)
        }
        return false
    }

    /// Archives the previous athlete's ledgers and restores the target athlete's ledgers
    /// without ever discarding queued pending workouts.
    @discardableResult
    func switchAccount(to newAthleteID: Int?) throws -> Bool {
        try locked {
            guard !hasRevocationHold else { throw AuthorizationChanged.invalidated }
            let changed = try switchAccountLocked(to: newAthleteID)
            if changed { authorizationRevoked = false }
            return changed
        }
    }

    private func switchAccountLocked(to newAthleteID: Int?) throws -> Bool {
        let fm = FileManager.default
        let current = try accountMarker()
        try requireConsistentCurrentArchive(current)
        guard let target = newAthleteID else {
            return false
        }
        if let existing = current, existing == target {
            return false
        }
        // Before any account-scoped file moves, retire prior asynchronous work.
        authorizationEpoch = UUID()
        let archiveDir = current.map { athletesDir.appendingPathComponent(String($0), isDirectory: true) } ?? unassociatedArchive
        let restoreDir = athletesDir.appendingPathComponent(String(target), isDirectory: true)
        let previousActive = try scopedLedgerManifest(at: files.root)
        let targetArchived = try scopedLedgerManifest(at: restoreDir)
        if current == nil {
            // A missing account marker with previous legacy archive evidence is
            // ambiguous. Never overwrite that evidence or silently assign it.
            guard try scopedLedgerManifest(at: unassociatedArchive).isEmpty else { throw AuthorizationChanged.invalidated }
            _ = try unresolvedLegacyKeys(at: files.root)
        }
        if current != nil || !previousActive.isEmpty || !targetArchived.isEmpty {
            let intent = AccountSwitchIntent(fromAthleteID: current, toAthleteID: target,
                previousActive: previousActive, targetArchived: targetArchived)
            // Persist and read back the transition BEFORE the first ledger move.
            // If any subsequent move, proof, or write fails, the intent remains
            // and all future upload/account transitions fail closed on relaunch.
            try files.write(intent, to: switchIntentURL)
            guard try files.read(AccountSwitchIntent.self, at: switchIntentURL) == intent else {
                throw AuthorizationChanged.invalidated
            }
            try fm.createDirectory(at: archiveDir, withIntermediateDirectories: true)
            for name in accountScopedFilenames {
                let active = files.root.appendingPathComponent(name)
                let archived = archiveDir.appendingPathComponent(name)
                guard !fm.fileExists(atPath: archived.path) else { throw AuthorizationChanged.invalidated }
                if let expected = intent.previousActive[name] {
                    guard fm.fileExists(atPath: active.path),
                          StravaDigest.sha256Hex(try Data(contentsOf: active)) == expected else {
                        throw AuthorizationChanged.invalidated
                    }
                    try fm.moveItem(at: active, to: archived)
                } else if fm.fileExists(atPath: active.path) {
                    throw AuthorizationChanged.invalidated
                }
            }
            for name in accountScopedFilenames {
                let archived = restoreDir.appendingPathComponent(name)
                let active = files.root.appendingPathComponent(name)
                guard !fm.fileExists(atPath: active.path) else { throw AuthorizationChanged.invalidated }
                if let expected = intent.targetArchived[name] {
                    guard fm.fileExists(atPath: archived.path),
                          StravaDigest.sha256Hex(try Data(contentsOf: archived)) == expected else {
                        throw AuthorizationChanged.invalidated
                    }
                    try fm.moveItem(at: archived, to: active)
                } else if fm.fileExists(atPath: archived.path) {
                    throw AuthorizationChanged.invalidated
                }
            }
            guard try scopedLedgerManifest(at: archiveDir) == intent.previousActive,
                  try scopedLedgerManifest(at: files.root) == intent.targetArchived,
                  try scopedLedgerManifest(at: restoreDir).isEmpty else {
                throw AuthorizationChanged.invalidated
            }
            try files.write(AccountMarker(athleteID: target), to: accountURL)
            guard try accountMarker() == target,
                  try files.read(AccountSwitchIntent.self, at: switchIntentURL) == intent else {
                throw AuthorizationChanged.invalidated
            }
            // The marker and both account manifests have been verified. Only
            // a complete transition may retire this durable hold.
            try fm.removeItem(at: switchIntentURL)
            return current != nil
        }
        // Empty first-time bootstrap needs no ledger movement.
        try files.write(AccountMarker(athleteID: target), to: accountURL)
        guard try accountMarker() == target else { throw AuthorizationChanged.invalidated }
        return false
    }

    /// Invalidate authorization on disconnect. An in-flight POST is unresolved
    /// until positively reconciled; deleting its marker could duplicate an upload.
    func clearTransientAuthState() {
        locked {
            authorizationEpoch = UUID()
            authorizationRevoked = true
        }
    }

    func hasUnreconciledUploads() -> Bool {
        if FileManager.default.fileExists(atPath: switchIntentURL.path) { return true }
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
        authorizationLock.lock(); defer { authorizationLock.unlock() }
        guard run.phase == .finished else { return }
        let storageKey = run.id.uuidString
        let canonicalID = StravaCanonicalWorkout.canonicalRunID(for: run.id)
        let existingIDs = try readUploadedIDs()
        let receipts = try uploadedReceipts()
        let marker = try accountMarker()
        let stored = credentialStore.load()
        let configuredOwner = !authorizationRevoked && !hasRevocationHold && stored?.isConfigured == true ? stored?.athleteID : nil
        guard marker == nil || configuredOwner == nil || marker == configuredOwner else { throw AuthorizationChanged.invalidated }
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
        try files.write(LegacyQueuedRun(run: run, ownerAthleteID: configuredOwner), to: url)
    }

    func enqueue(
        _ workout: StravaCanonicalWorkout,
        format: StravaUploadFormat = .fit,
        revision: Int = 1,
        ownerAthleteID: Int? = nil,
        automaticallyQueued: Bool? = nil
    ) throws -> Bool {
        authorizationLock.lock(); defer { authorizationLock.unlock() }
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
        let resolvedOwner: Int?
        if automaticallyQueued == true {
            // An explicit account snapshot from the admission caller is the
            // only known owner of a new automatic job.
            resolvedOwner = ownerAthleteID
        } else {
            resolvedOwner = try ownerAthleteID ?? accountMarker()
        }
        let job = QueuedJob(
            storageKey: workout.canonicalID,
            canonicalID: workout.canonicalID,
            workout: workout,
            legacyWatchRun: nil,
            format: format,
            createdAtUnix: nowProvider().timeIntervalSince1970,
            revision: revision,
            ownerAthleteID: resolvedOwner,
            automaticallyQueued: automaticallyQueued
        )
        try files.write(job, to: url)
        return true
    }

    /// Explicitly authorizes transferring a pending workout owned by another
    /// Strava athlete to `athleteID`. Without explicit call, another account's
    /// queued workout is never uploaded on account switch.
    func authorizeQueuedJob(canonicalID: String, forAthleteID athleteID: Int) throws -> Bool {
        authorizationLock.lock(); defer { authorizationLock.unlock() }
        let current = try accountMarker()
        try requireConsistentCurrentArchive(current)
        guard current == athleteID, !authorizationRevoked, !hasRevocationHold,
              let credentials = credentialStore.load(), credentials.isConfigured, credentials.athleteID == athleteID else {
            throw AuthorizationChanged.invalidated
        }
        let sanitized = canonicalID.replacingOccurrences(of: "/", with: "_")
        let url = jobsDir.appendingPathComponent(sanitized + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var job = try files.read(QueuedJob.self, at: url)
        guard job.canonicalID == canonicalID else { throw AuthorizationChanged.invalidated }
        if job.ownerAthleteID != athleteID {
            // Explicit reassociation also retires any captured job snapshot
            // before an awaiting flush can send or retire its old outbox.
            authorizationEpoch = UUID()
            job.ownerAthleteID = athleteID
            try files.write(job, to: url)
        }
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
        authorizationLock.lock(); defer { authorizationLock.unlock() }
        guard !authorizationRevoked, !hasRevocationHold,
              Self.receiptIdentityMatches(canonicalID: canonicalID, externalID: externalID, legacyRunID: legacyRunID),
              let activityID, activityID > 0 else { throw AuthorizationChanged.invalidated }
        try requireConsistentCurrentArchive(try accountMarker())
        if let athleteID {
            let current = try accountMarker()
            guard current == nil || current == athleteID else { throw AuthorizationChanged.invalidated }
            if current == nil { _ = try switchAccountLocked(to: athleteID) }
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
                    if let owner = job.ownerAthleteID, owner != activeAthleteID {
                        throw AuthorizationChanged.invalidated
                    }
                    matchingStorageKeys.append(job.storageKey)
                }
            }
        }
        if let urls = try? FileManager.default.contentsOfDirectory(at: legacyQueueDir, includingPropertiesForKeys: nil) {
            for url in urls where url.pathExtension == "json" {
                guard let queued = try? files.read(LegacyQueuedRun.self, at: url) else { continue }
                let run = queued.run
                let runCanonical = StravaCanonicalWorkout.canonicalRunID(for: run.id)
                if runCanonical == canonicalID || run.id.uuidString == canonicalID ||
                    (legacyRunID != nil && run.id.uuidString == legacyRunID) {
                    if let owner = queued.ownerAthleteID, owner != activeAthleteID { throw AuthorizationChanged.invalidated }
                    matchingStorageKeys.append(run.id.uuidString)
                }
            }
        }

        var ids = try readUploadedIDs()
        var receipts = try uploadedReceipts()
        if let previous = receipts[canonicalID], let old = previous.activityID, old > 0, old != activityID { throw AuthorizationChanged.invalidated }
        ids.insert(canonicalID)
        if let legacyRunID { ids.insert(legacyRunID) }
        let incomingReceipt = StravaUploadedReceipt(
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
        receipts[canonicalID] = incomingReceipt
        try files.write(receipts, to: receiptsLedgerURL)
        try files.write(Array(ids).sorted(), to: uploadedLedgerURL)

        // Verify durable persisted receipt is readable on disk BEFORE removing any outbox file.
        let persistedIDs = try readUploadedIDs()
        let persistedReceipts = try uploadedReceipts()
        guard persistedIDs.contains(canonicalID),
              let savedReceipt = persistedReceipts[canonicalID],
              savedReceipt == incomingReceipt else {
            throw CocoaError(.fileWriteUnknown)
        }

        if let owner = athleteID, owner == activeAthleteID {
            var accepted = try readAccepted()
            let exactKeys = Set(matchingStorageKeys + [canonicalID] + (legacyRunID.map { [$0] } ?? []))
            let previousCount = accepted.count
            for key in exactKeys { accepted.removeValue(forKey: key) }
            if accepted.count != previousCount { try files.write(accepted, to: acceptedURL) }
            if let pending = try readInFlight(), exactKeys.contains(pending.canonicalID) || exactKeys.contains(pending.storageKey) {
                try FileManager.default.removeItem(at: inFlightURL)
            }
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
                    if let owner = job.ownerAthleteID, owner != currentAthleteID {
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
                guard let queued = try? files.read(LegacyQueuedRun.self, at: url) else { continue }
                if let owner = queued.ownerAthleteID, owner != currentAthleteID { continue }
                let run = queued.run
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
                        createdAtUnix: run.endedAt?.timeIntervalSince1970 ?? run.startedAt.timeIntervalSince1970,
                        ownerAthleteID: queued.ownerAthleteID,
                        automaticallyQueued: true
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
                    if (try? files.read(LegacyQueuedRun.self, at: url)) == nil {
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

    private func clearDefinitivelyRejectedPost(job: QueuedJob, scope: FlushScope) throws {
        try withScope(scope) {
            guard let current = try readInFlight(), current.canonicalID == job.canonicalID,
                  current.storageKey == job.storageKey, current.uploadID == nil else { return }
            try FileManager.default.removeItem(at: inFlightURL)
        }
    }

    private func recordUploadedScoped(_ scope: FlushScope, job: QueuedJob, uploadID: Int?, activityID: Int?) throws {
        guard let activityID, activityID > 0 else {
            throw StravaTransportError.transient("Upload did not return a confirmed activity identity", nil)
        }
        try withScope(scope) { try recordUploaded(job: job, uploadID: uploadID, activityID: activityID) }
    }

    private func recordUploaded(
        job: QueuedJob,
        uploadID: Int?,
        activityID: Int?
    ) throws {
        var ids = try readUploadedIDs()
        var receipts = try uploadedReceipts()
        let activeAthleteID = try accountMarker()
        if let previous = receipts[job.canonicalID], let old = previous.activityID, let next = activityID,
           old > 0, next > 0, old != next { throw AuthorizationChanged.invalidated }
        ids.insert(job.storageKey)
        ids.insert(job.canonicalID)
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
        try files.write(Array(ids).sorted(), to: uploadedLedgerURL)

        let verifiedIDs = try readUploadedIDs()
        let verifiedReceipts = try uploadedReceipts()
        guard verifiedIDs.contains(job.canonicalID),
              verifiedReceipts[job.canonicalID] == receipt else {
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

    private func permits(_ job: QueuedJob, credentials: WatchStravaCredentials) -> Bool {
        guard job.automaticallyQueued == true else { return true }
        // Automatic Watch/phone admissions cannot infer a missing athlete from
        // a later token or account switch. Retain the job for explicit review.
        guard let owner = job.ownerAthleteID, owner == credentials.athleteID else { return false }
        switch job.workout.source {
        case .mgBandSession: return credentials.autoUploadBandWorkouts
        case .watchRun: return credentials.autoUploadWatchRuns
        case .phoneWorkout, .phoneGPSRun: return credentials.autoUploadPhoneWorkouts
        }
    }

    func flush(credentials: WatchStravaCredentials?) async -> WatchStravaUploadState {
        let reservation = locked { () -> Bool in
            guard !isFlushing else { return false }
            isFlushing = true
            return true
        }
        guard reservation else { return .uploading }
        defer { locked { isFlushing = false; activeFlushScope = nil; expectedStoredCredentials = nil } }
        // A durable local revocation is not an ordinary offline queue.
        // Even a failed Keychain clear or malformed marker must deny network.
        if locked({ hasRevocationHold }) { return .failed(Self.revocationHoldMessage) }
        // No authorization means no external work and no destructive quarantine.
        guard let supplied = credentials, supplied.isConfigured else {
            return locked { let count = pendingJobs().count; return count > 0 ? .queued(pendingCount: count) : .notConfigured }
        }
        let scope: FlushScope
        do {
            scope = try locked {
                // Test/legacy callers may supply an unsaved credential explicitly,
                // but must never replace a different stored account's credentials.
                let stored = credentialStore.load()
                if let stored, stored != supplied { throw AuthorizationChanged.invalidated }
                guard !authorizationRevoked, !hasRevocationHold else { throw AuthorizationChanged.invalidated }
                if let athlete = supplied.athleteID { _ = try switchAccountLocked(to: athlete) }
                let marker = try accountMarker()
                try requireConsistentCurrentArchive(marker)
                // A known persisted account cannot be borrowed by unknown legacy credentials.
                guard supplied.athleteID == marker else { throw AuthorizationChanged.invalidated }
                let created = FlushScope(epoch: authorizationEpoch, id: UUID(), athleteID: marker)
                activeFlushScope = created
                expectedStoredCredentials = stored
                return created
            }
        } catch {
            return .failed(Self.authorizationChangedMessage)
        }

        // Fail closed immediately on unreadable ledgers without mutating them.
        var acceptedMap: [String: Int]
        var inFlight: InFlightAttempt?
        var backoffs: [String: JobBackoff]
        var rateLimit: StravaRateLimitSnapshot
        let pending: [QueuedJob]
        let legacyKeys: Set<String>
        do {
            legacyKeys = try withScope(scope) { try unresolvedLegacyKeys(at: unassociatedArchive) }
            try reconcileRetainedExternalReceipts(scope: scope)
            (acceptedMap, inFlight, backoffs, rateLimit, pending) = try withScope(scope) {
                _ = try readUploadedIDs()
                _ = try uploadedReceipts()
                let accepted = try readAccepted()
                let inFlight = try readInFlight()
                let backoffs = try readBackoffs()
                let rateLimit = try currentRateLimitState()
                _ = quarantineCorruptJobFilesIfAny()
                return (accepted, inFlight, backoffs, rateLimit, pendingJobs(activeAthleteID: scope.athleteID))
            }
        } catch is AuthorizationChanged {
            return .failed(Self.authorizationChangedMessage)
        } catch {
            return .failed("Upload ledger is unreadable — raw data preserved")
        }
        // Integrity precedes readiness/automatic permission. A retained
        // nonpositive accepted ID is invalid evidence, not a healthy queue.
        if acceptedMap.values.contains(where: { $0 <= 0 }) {
            return .failed("Invalid accepted Strava upload identity; local workout retained.")
        }
        if pending.isEmpty && acceptedMap.isEmpty && inFlight == nil {
            guard let credentials, credentials.isConfigured else { return .notConfigured }
            return .idle
        }

        guard var activeCreds = credentials, activeCreds.isConfigured else {
            return pending.isEmpty ? .notConfigured : .queued(pendingCount: pending.count)
        }
        guard !pending.isEmpty || !acceptedMap.isEmpty || inFlight != nil else { return .idle }
        if !pending.isEmpty && !pending.contains(where: { permits($0, credentials: activeCreds) }) {
            return .queued(pendingCount: pending.count)
        }
        if !pending.isEmpty && !pending.contains(where: {
            permits($0, credentials: activeCreds) && !legacyEvidenceHolds($0, keys: legacyKeys)
        }) {
            return .failed("Legacy upload identity is not verified. Exact local workout retained.")
        }

        let now = nowProvider()
        if rateLimit.blockedUntilUnix > now.timeIntervalSince1970 {
            let remaining = Int((rateLimit.blockedUntilUnix - now.timeIntervalSince1970).rounded(.up))
            return .failed("Strava rate limit active (\(remaining)s remaining)")
        }

        if activeCreds.needsRefresh(now: now) {
            do {
                activeCreds = try await refreshToken(activeCreds, scope: scope)
                try persistRefreshedCredentials(activeCreds, scope: scope)
            } catch is AuthorizationChanged {
                return .failed(Self.authorizationChangedMessage)
            } catch let oauthErr as StravaOAuthError {
                if case .revokedOrExpiredToken = oauthErr {
                    do { try invalidateExpiredTokens(&activeCreds, scope: scope) }
                    catch { return .failed(Self.authorizationChangedMessage) }
                }
                return .failed(oauthErr.localizedDescription)
            } catch {
                return .failed("Token refresh failed: \(error.localizedDescription)")
            }
        }

        var uploadedCount = 0
        var firstFailureMessage: String?
        // Reconcile the exact unresolved job before any other can replace its marker.
        let orderedPending = pending.sorted { lhs, rhs in
            let l = inFlight.map { $0.storageKey == lhs.storageKey || $0.canonicalID == lhs.canonicalID } ?? false
            let r = inFlight.map { $0.storageKey == rhs.storageKey || $0.canonicalID == rhs.canonicalID } ?? false
            if l != r { return l }
            return lhs.workout.startedAtUnix < rhs.workout.startedAtUnix
        }

        for job in orderedPending {
            do { try requireScope(scope) } catch { return .failed(Self.authorizationChangedMessage) }
            guard permits(job, credentials: activeCreds) else { continue }
            if legacyEvidenceHolds(job, keys: legacyKeys) {
                if firstFailureMessage == nil { firstFailureMessage = "Legacy upload identity is not verified. Exact local workout retained." }
                continue
            }
            do {
                if try withScope(scope, { try hasUnresolvedExternalReceipt(for: job, athleteID: scope.athleteID) }) {
                    if firstFailureMessage == nil { firstFailureMessage = "External upload identity is not verified. Exact local workout retained." }
                    continue
                }
            } catch is AuthorizationChanged { return .failed(Self.authorizationChangedMessage) }
            catch { return .failed("Unresolved upload receipt could not be read; local workout retained") }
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
            let latestIDs: Set<String>, latestReceipts: [String: StravaUploadedReceipt]
            do {
                (latestIDs, latestReceipts) = try withScope(scope) {
                    (try readUploadedIDs(), try uploadedReceipts())
                }
            } catch is AuthorizationChanged { return .failed(Self.authorizationChangedMessage) }
            catch { return .failed("Upload ledger is unreadable — raw data preserved") }
            if isAlreadyUploaded(
                storageKey: job.storageKey,
                canonicalID: job.canonicalID,
                startUnix: job.workout.startedAtUnix,
                endUnix: job.workout.endedAtUnix,
                ids: latestIDs,
                receipts: latestReceipts
            ) {
                // The already-read durable receipts are the evidence. Do not replace
                // a confirmed receipt with a fabricated nil activity ID on a racing recheck.
                continue
            }

            if activeCreds.allowHealthKitOverlapSuppression {
                let hasHealthOverlap: Bool
                if job.workout.source == .phoneWorkout && job.workout.savedToHealthKit {
                    hasHealthOverlap = true
                } else if let check = healthOverlapCheck {
                    hasHealthOverlap = await check(job.workout)
                    do { try requireScope(scope) } catch { return .failed(Self.authorizationChangedMessage) }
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
                    let outcome = try await confirmUploadWithRefresh(id: existingID, externalID: job.workout.externalID, creds: &activeCreds, rateLimit: &rateLimit, scope: scope)
                    switch outcome {
                    case .ready(let activityID):
                        try recordUploadedScoped(scope, job: job, uploadID: existingID, activityID: activityID)
                        acceptedMap.removeValue(forKey: job.storageKey)
                        acceptedMap.removeValue(forKey: job.canonicalID)
                        if inFlight?.canonicalID == job.canonicalID { inFlight = nil }
                        uploadedCount += 1
                    case .duplicate(let activityID):
                        try recordUploadedScoped(scope, job: job, uploadID: existingID, activityID: activityID)
                        acceptedMap.removeValue(forKey: job.storageKey)
                        if inFlight?.canonicalID == job.canonicalID { inFlight = nil }
                        acceptedMap.removeValue(forKey: job.canonicalID)
                    case .stillProcessing:
                        try scheduleRetryBackoff(
                            for: job,
                            backoffs: &backoffs,
                            reason: "Upload \(existingID) is still processing on Strava",
                            retryAfter: nil, scope: scope
                        )
                    }
                    continue
                }

                // Response-loss recovery: require exact external_id or accepted upload ID;
                // a time-overlap-only result cannot certify a prior POST.
                if let previousInFlight = inFlight,
                   previousInFlight.canonicalID == job.canonicalID || previousInFlight.storageKey == job.storageKey {
                    if case .matched(let matchedActivityID) = try await reconcileResponseLoss(
                        for: previousInFlight,
                        creds: &activeCreds,
                        rateLimit: &rateLimit,
                        scope: scope
                    ) {
                        try recordUploadedScoped(scope, job: job, uploadID: previousInFlight.uploadID, activityID: matchedActivityID)
                        uploadedCount += 1
                        inFlight = nil
                        continue
                    }
                    // Empty/unreadable/not-yet-indexed response is not proof an old POST failed.
                    // Preserve the single unresolved marker, and never overwrite it with another POST.
                    return .failed("Previous Strava upload remains unconfirmed. Local workout retained; retry blocked until reconciliation.")
                }

                guard inFlight == nil else {
                    return .failed("Previous Strava upload remains unconfirmed. Local workout retained; retry blocked until reconciliation.")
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
                let armed = try withScope(scope) { () -> Bool in
                    if try hasUnresolvedExternalReceipt(for: job, athleteID: scope.athleteID) { return false }
                    if try legacyEvidenceHolds(job, keys: unresolvedLegacyKeys(at: unassociatedArchive)) { return false }
                    if isAlreadyUploaded(storageKey: job.storageKey, canonicalID: job.canonicalID,
                        startUnix: job.workout.startedAtUnix, endUnix: job.workout.endedAtUnix,
                        ids: try readUploadedIDs(), receipts: try uploadedReceipts()) { return false }
                    guard try readInFlight() == nil else { throw AuthorizationChanged.invalidated }
                    try files.write(attempt, to: inFlightURL)
                    return true
                }
                guard armed else { continue }
                inFlight = attempt

                let uploadResponse = try await uploadPayloadWithRefresh(
                    payload: payload,
                    job: job,
                    creds: &activeCreds,
                    rateLimit: &rateLimit,
                    scope: scope
                )
                switch uploadResponse {
                case .accepted(let uploadID):
                    guard uploadID > 0 else {
                        return .failed("Invalid accepted upload ID \(uploadID)")
                    }
                    var updatedAttempt = attempt
                    updatedAttempt.uploadID = uploadID
                    try withScope(scope) {
                        try markAccepted(storageKey: job.storageKey, uploadID: uploadID)
                        try files.write(updatedAttempt, to: inFlightURL)
                    }
                    acceptedMap[job.storageKey] = uploadID
                    inFlight = updatedAttempt

                    let outcome = try await confirmUploadWithRefresh(id: uploadID, externalID: job.workout.externalID, creds: &activeCreds, rateLimit: &rateLimit, scope: scope)
                    switch outcome {
                    case .ready(let activityID):
                        try recordUploadedScoped(scope, job: job, uploadID: uploadID, activityID: activityID)
                        acceptedMap.removeValue(forKey: job.storageKey)
                        if inFlight?.canonicalID == job.canonicalID { inFlight = nil }
                        uploadedCount += 1
                    case .duplicate(let activityID):
                        try recordUploadedScoped(scope, job: job, uploadID: uploadID, activityID: activityID)
                        acceptedMap.removeValue(forKey: job.storageKey)
                        if inFlight?.canonicalID == job.canonicalID { inFlight = nil }
                    case .stillProcessing:
                        try scheduleRetryBackoff(
                            for: job,
                            backoffs: &backoffs,
                            reason: "Upload \(uploadID) accepted; confirmation pending",
                            retryAfter: nil, scope: scope
                        )
                    }
                case .alreadyExists(let activityID):
                    try recordUploadedScoped(scope, job: job, uploadID: nil, activityID: activityID)
                    inFlight = nil
                    uploadedCount += 1
                }
            } catch is AuthorizationChanged {
                return .failed(Self.authorizationChangedMessage)
            } catch let validationError as StravaUploadValidationError {
                do {
                    try markPermanentlyFailed(for: job, backoffs: &backoffs, reason: validationError.localizedDescription, scope: scope)
                } catch {
                    return .failed("Could not persist failed upload state: \(error.localizedDescription)")
                }
                if firstFailureMessage == nil { firstFailureMessage = validationError.localizedDescription }
                continue
            } catch let oauthErr as StravaOAuthError {
                if case .revokedOrExpiredToken = oauthErr {
                    do { try invalidateExpiredTokens(&activeCreds, scope: scope) } catch { return .failed(Self.authorizationChangedMessage) }
                }
                return .failed(oauthErr.localizedDescription)
            } catch let transportError as StravaTransportError {
                switch transportError {
                case .unauthorized:
                    do { try invalidateExpiredTokens(&activeCreds, scope: scope) } catch { return .failed(Self.authorizationChangedMessage) }
                    return .failed(StravaOAuthError.revokedOrExpiredToken.localizedDescription)
                case .rateLimited(let retryAfter):
                    do {
                        try scheduleRetryBackoff(
                            for: job,
                            backoffs: &backoffs,
                            reason: "Strava rate limit reached",
                            retryAfter: retryAfter, scope: scope
                        )
                    } catch {
                        return .failed("Could not persist rate-limit backoff: \(error.localizedDescription)")
                    }
                    return .failed("Strava rate limit reached (HTTP 429)")
                case .permanentUploadRejection(let message):
                    do {
                        inFlight = try withScope(scope) { try readInFlight() }
                        try markPermanentlyFailed(for: job, backoffs: &backoffs, reason: message, scope: scope)
                    } catch {
                        return .failed("Could not persist failed upload state: \(error.localizedDescription)")
                    }
                    if firstFailureMessage == nil { firstFailureMessage = message }
                    continue
                case .transient(let message, let retryAfter):
                    do {
                        try scheduleRetryBackoff(for: job, backoffs: &backoffs, reason: message, retryAfter: retryAfter, scope: scope)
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
                        retryAfter: nil, scope: scope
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
        let remainingCount: Int
        do {
            remainingCount = try withScope(scope) {
                if let current = try readInFlight(), !pendingJobs(activeAthleteID: scope.athleteID).contains(where: {
                    $0.canonicalID == current.canonicalID || $0.storageKey == current.storageKey
                }) {
                    throw AuthorizationChanged.invalidated
                }
                return pendingJobs(activeAthleteID: scope.athleteID).count
            }
        }
        catch { return .failed(Self.authorizationChangedMessage) }
        if remainingCount > 0 {
            return .queued(pendingCount: remainingCount)
        }
        return uploadedCount > 0 ? .uploaded : .idle
    }

    private func invalidateExpiredTokens(_ creds: inout WatchStravaCredentials, scope: FlushScope) throws {
        var invalidated = creds
        invalidated.accessToken = ""
        invalidated.refreshToken = ""
        invalidated.expiresAtUnix = 0
        try persistRefreshedCredentials(invalidated, scope: scope)
        creds = invalidated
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

    private func refreshToken(_ creds: WatchStravaCredentials, scope: FlushScope) async throws -> WatchStravaCredentials {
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
        let (data, response) = try await scopedRequest(req, scope: scope)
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
        rateLimit: inout StravaRateLimitSnapshot,
        scope: FlushScope
    ) async throws -> UploadPostResult {
        do {
            return try await uploadPayload(payload: payload, job: job, accessToken: creds.accessToken, rateLimit: &rateLimit, scope: scope)
        } catch StravaTransportError.unauthorized {
            guard creds.canRefresh else { throw StravaTransportError.unauthorized }
            creds = try await refreshToken(creds, scope: scope)
            try persistRefreshedCredentials(creds, scope: scope)
            return try await uploadPayload(payload: payload, job: job, accessToken: creds.accessToken, rateLimit: &rateLimit, scope: scope)
        }
    }

    private func uploadPayload(
        payload: EncodedPayload,
        job: QueuedJob,
        accessToken: String,
        rateLimit: inout StravaRateLimitSnapshot,
        scope: FlushScope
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

        let (data, response) = try await scopedRequest(req, scope: scope)
        guard let http = response as? HTTPURLResponse else {
            throw StravaTransportError.transient("No HTTP response from Strava", nil)
        }
        rateLimit.update(from: http, now: nowProvider())
        try withScope(scope) { try? files.write(rateLimit, to: rateLimitURL) }

        if http.statusCode == 401 {
            throw StravaTransportError.unauthorized
        }
        if http.statusCode == 429 {
            try clearDefinitivelyRejectedPost(job: job, scope: scope)
            let delay = max(5, rateLimit.blockedUntilUnix - nowProvider().timeIntervalSince1970)
            throw StravaTransportError.rateLimited(delay)
        }
        if http.statusCode == 409 {
            // Conflict alone is not proof this exact workout exists on this athlete.
            // Retain the in-flight marker and reconcile its own external ID later.
            throw StravaTransportError.transient("Strava conflict; exact upload is unconfirmed", nil)
        }
        if http.statusCode == 400 || http.statusCode == 422 {
            let msg = (try? JSONDecoder().decode(StravaUploadResponse.self, from: data))?.error
                ?? "Strava rejected activity file (HTTP \(http.statusCode))"
            // A duplicate/ambiguous rejection still needs exact reconciliation.
            if msg.lowercased().contains("duplicate") { throw StravaTransportError.transient("Duplicate upload remains unconfirmed", nil) }
            try clearDefinitivelyRejectedPost(job: job, scope: scope)
            throw StravaTransportError.permanentUploadRejection(msg)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw StravaTransportError.transient("Upload rejected (HTTP \(http.statusCode))", nil)
        }
        let accepted = try JSONDecoder().decode(StravaUploadResponse.self, from: data)
        if let externalID = accepted.external_id, externalID != job.workout.externalID {
            throw StravaTransportError.transient("Upload response identity did not match", nil)
        }
        if let err = accepted.error, !err.isEmpty {
            if err.lowercased().contains("duplicate") {
                guard accepted.external_id == job.workout.externalID, let aid = accepted.activity_id, aid > 0 else {
                    throw StravaTransportError.transient("Duplicate upload response has no confirmed exact activity identity", nil)
                }
                return .alreadyExists(aid)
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
        externalID: String,
        creds: inout WatchStravaCredentials,
        rateLimit: inout StravaRateLimitSnapshot,
        scope: FlushScope
    ) async throws -> UploadConfirmResult {
        do {
            return try await confirmUpload(id: id, externalID: externalID, accessToken: creds.accessToken, rateLimit: &rateLimit, scope: scope)
        } catch StravaTransportError.unauthorized {
            guard creds.canRefresh else { throw StravaTransportError.unauthorized }
            creds = try await refreshToken(creds, scope: scope)
            try persistRefreshedCredentials(creds, scope: scope)
            return try await confirmUpload(id: id, externalID: externalID, accessToken: creds.accessToken, rateLimit: &rateLimit, scope: scope)
        }
    }

    private func confirmUpload(
        id: Int,
        externalID: String,
        accessToken: String,
        rateLimit: inout StravaRateLimitSnapshot,
        scope: FlushScope
    ) async throws -> UploadConfirmResult {
        for attempt in 0..<maxPollAttempts {
            var request = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads/\(id)")!)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await scopedRequest(request, scope: scope)
            guard let http = response as? HTTPURLResponse else {
                throw StravaTransportError.transient("Invalid Strava upload status response", nil)
            }
            rateLimit.update(from: http, now: nowProvider())
            try withScope(scope) { try? files.write(rateLimit, to: rateLimitURL) }

            if http.statusCode == 401 { throw StravaTransportError.unauthorized }
            if http.statusCode == 429 {
                let delay = max(5, rateLimit.blockedUntilUnix - nowProvider().timeIntervalSince1970)
                throw StravaTransportError.rateLimited(delay)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw StravaTransportError.transient("Strava upload confirmation failed (HTTP \(http.statusCode))", nil)
            }
            let status = try JSONDecoder().decode(StravaUploadResponse.self, from: data)
            guard status.id == id, status.external_id == nil || status.external_id == externalID else {
                throw StravaTransportError.transient("Upload status identity did not match", nil)
            }
            if let error = status.error, !error.isEmpty {
                if error.lowercased().contains("duplicate") {
                    guard let activityID = status.activity_id, activityID > 0 else {
                        return .stillProcessing
                    }
                    return .duplicate(activityID)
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
        rateLimit: inout StravaRateLimitSnapshot,
        scope: FlushScope
    ) async throws -> ReconcileResult {
        if let uid = attempt.uploadID, uid > 0 {
            let confirmed = try await confirmUploadWithRefresh(id: uid, externalID: attempt.externalID, creds: &creds, rateLimit: &rateLimit, scope: scope)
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
        let (data, response) = try await scopedRequest(req, scope: scope)
        guard let http = response as? HTTPURLResponse else { return .notFound }
        rateLimit.update(from: http, now: nowProvider())
        try withScope(scope) { try? files.write(rateLimit, to: rateLimitURL) }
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
        let exactIDs = Set(list.filter { $0.external_id == attempt.externalID && $0.id > 0 }.map(\.id))
        if exactIDs.count == 1, let id = exactIDs.first { return .matched(id) }
        return .notFound
    }

    private func scheduleRetryBackoff(
        for job: QueuedJob,
        backoffs: inout [String: JobBackoff],
        reason: String,
        retryAfter: TimeInterval?,
        scope: FlushScope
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
        try withScope(scope) {
            backoffs[job.storageKey] = entry
            try files.write(backoffs, to: backoffURL)
        }
    }

    private func markPermanentlyFailed(
        for job: QueuedJob,
        backoffs: inout [String: JobBackoff],
        reason: String,
        scope: FlushScope
    ) throws {
        let prior = backoffs[job.storageKey] ?? backoffs[job.canonicalID]
        try withScope(scope) {
            backoffs[job.storageKey] = JobBackoff(
                attemptCount: (prior?.attemptCount ?? 0) + 1,
                nextRetryUnix: .greatestFiniteMagnitude,
                lastError: reason,
                permanentlyFailed: true
            )
            try files.write(backoffs, to: backoffURL)
        }
    }
}
