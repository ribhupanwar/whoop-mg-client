import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(HealthKit)
import HealthKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Coordinates iPhone Strava OAuth (PKCE without any embedded shared client secret),
/// explicit user consent/revocation, automatic completed-activity queuing across Phone,
/// Watch, and settled MG Band workouts, and duplicate suppression against HealthKit/Watch.
@MainActor
final class StravaDirectSyncManager: NSObject, ObservableObject {
    static let shared = StravaDirectSyncManager(
        externalHealthOverlapProvider: { workout in
            await StravaDirectSyncManager.hasDefaultHealthKitConflict(for: workout)
        }
    )

    @Published private(set) var credentials: WatchStravaCredentials?
    @Published private(set) var state: WatchStravaUploadState = .notConfigured
    @Published private(set) var pendingCount: Int = 0
    @Published private(set) var uploadedCount: Int = 0
    @Published private(set) var rateLimit: StravaRateLimitSnapshot = StravaRateLimitSnapshot()
    @Published private(set) var isAuthorizing = false
    @Published private(set) var lastAuthMessage: String?

    /// Revoking stored credentials is allowed even when upload readiness fails.
    /// Legacy scope metadata must never be inferred merely to expose this action.
    var canRevokeAuthorization: Bool { credentials != nil }

    private let files: WatchRunFiles
    private let credentialStore: WatchStravaCredentialStore
    private let transport: any StravaHTTPTransport
    private let queue: WatchStravaUploadQueue
    private let externalHealthOverlapProvider: ((StravaCanonicalWorkout) async -> Bool)?
    private let watchReceiptSender: ((StravaUploadedReceipt, String?) -> Void)?
    private var authorizationGeneration = UUID()

    init(
        storageRoot: URL? = nil,
        session: URLSession = .shared,
        transport: (any StravaHTTPTransport)? = nil,
        loadCredentials: Bool = true,
        credentialStore: WatchStravaCredentialStore = .keychain,
        nowProvider: @escaping () -> Date = Date.init,
        sleepNanoseconds: @escaping (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0) },
        pollIntervalSeconds: TimeInterval = 2,
        maxPollAttempts: Int = 5,
        externalHealthOverlapProvider: ((StravaCanonicalWorkout) async -> Bool)? = nil,
        watchReceiptSender: ((StravaUploadedReceipt, String?) -> Void)? = nil
    ) {
        let root: URL = storageRoot ?? {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            return support.appendingPathComponent("StrapStrava", isDirectory: true)
        }()
        let resolvedTransport = transport ?? session
        self.files = WatchRunFiles(root: root)
        self.credentialStore = credentialStore
        self.transport = resolvedTransport
        self.externalHealthOverlapProvider = externalHealthOverlapProvider
        self.watchReceiptSender = watchReceiptSender

        var receiptCallback: ((StravaUploadedReceipt) -> Void)?
        var credsCallback: ((WatchStravaCredentials) -> Void)?
        self.queue = WatchStravaUploadQueue(
            files: files,
            credentialStore: credentialStore,
            session: session,
            transport: resolvedTransport,
            nowProvider: nowProvider,
            sleepNanoseconds: sleepNanoseconds,
            pollIntervalSeconds: pollIntervalSeconds,
            maxPollAttempts: maxPollAttempts,
            healthOverlapCheck: externalHealthOverlapProvider,
            onUploadedReceipt: { receipt in receiptCallback?(receipt) },
            onCredentialsUpdated: { updated in credsCallback?(updated) }
        )
        super.init()

        receiptCallback = { [weak self] receipt in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshCounters()
                let legacyRunID: String? = receipt.canonicalID.hasPrefix("run-")
                    ? String(receipt.canonicalID.dropFirst(4)).uppercased()
                    : nil
                if let sender = self.watchReceiptSender {
                    sender(receipt, legacyRunID)
                } else {
                    #if canImport(WatchConnectivity)
                    WatchRunLink.shared.sendStravaReceipt(receipt, legacyRunID: legacyRunID)
                    #endif
                }
            }
        }
        credsCallback = { [weak self] updated in
            Task { @MainActor [weak self] in
                guard let self, self.queue.authorizedCredentials() == updated else { return }
                self.credentials = updated
            }
        }

        if loadCredentials {
            self.credentials = queue.authorizedCredentials()
        }
        refreshCounters()
        refreshStateSummary()
    }

    // MARK: - Authorization, Consent & Revocation (No Embedded Client Secret)

    func updateCredentials(_ credentials: WatchStravaCredentials, explicitNewAuthorization: Bool = true) throws {
        authorizationGeneration = UUID()
        try queue.replaceAuthorization(credentials, explicitNewAuthorization: explicitNewAuthorization)
        self.credentials = credentials
        self.lastAuthMessage = credentials.isConfigured ? "Strava authorized." : "Strava authorization incomplete."
        refreshStateSummary()
    }

    func setUploadPreferences(
        autoPhoneWorkouts: Bool? = nil,
        autoWatchRuns: Bool? = nil,
        autoBandWorkouts: Bool? = nil,
        suppressHealthKitOverlaps: Bool? = nil
    ) throws {
        guard var current = queue.authorizedCredentials() else { return }
        if let v = autoPhoneWorkouts { current.autoUploadPhoneWorkouts = v }
        if let v = autoWatchRuns { current.autoUploadWatchRuns = v }
        if let v = autoBandWorkouts { current.autoUploadBandWorkouts = v }
        if let v = suppressHealthKitOverlaps { current.allowHealthKitOverlapSuppression = v }
        try updateCredentials(current, explicitNewAuthorization: false)
    }

    func handleOAuthCallback(
        _ callbackURL: URL,
        expectedState: String,
        codeVerifier: String,
        clientId: String,
        clientSecret: String? = nil,
        redirectURI: String = StravaOAuthProtocol.defaultRedirectURI,
        tokenURL: URL = StravaOAuthProtocol.tokenEndpoint,
        tokenEndpointOverride: String? = nil,
        requestGeneration: UUID? = nil
    ) async throws -> WatchStravaCredentials {
        let resolvedTokenURL: URL
        let normalizedOverride: String?
        if let rawOverride = tokenEndpointOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !rawOverride.isEmpty {
            resolvedTokenURL = try StravaOAuthProtocol.validateTokenEndpoint(rawOverride)
            normalizedOverride = rawOverride
        } else {
            resolvedTokenURL = tokenURL
            normalizedOverride = StravaOAuthProtocol.isDirectStravaHost(tokenURL) ? nil : tokenURL.absoluteString
        }
        let auth = try StravaOAuthProtocol.parseCallback(url: callbackURL, expectedState: expectedState)
        let generation = requestGeneration ?? UUID()
        if let requestGeneration, authorizationGeneration != requestGeneration { throw StravaOAuthError.stateMismatch }
        guard queue.hasConsistentAuthorizationStorage() else {
            throw StravaOAuthError.tokenExchangeFailed(-1, "Previous account transition is unresolved; local data retained.")
        }
        authorizationGeneration = generation
        let req = try StravaOAuthProtocol.tokenExchangeRequest(
            clientId: clientId,
            clientSecret: clientSecret,
            code: auth.code,
            codeVerifier: codeVerifier,
            redirectURI: redirectURI,
            tokenURL: resolvedTokenURL
        )
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: req)
        } catch {
            guard authorizationGeneration == generation else { throw StravaOAuthError.stateMismatch }
            throw error
        }
        guard authorizationGeneration == generation, queue.hasConsistentAuthorizationStorage() else { throw StravaOAuthError.stateMismatch }
        guard let http = response as? HTTPURLResponse else {
            throw StravaOAuthError.tokenExchangeFailed(-1, "Invalid network response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let raw = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            let sanitized = WatchStravaCredentials.redact(
                raw,
                secrets: [clientSecret, codeVerifier, auth.code]
            )
            throw StravaOAuthError.tokenExchangeFailed(http.statusCode, sanitized)
        }
        struct ExchangeResp: Decodable {
            struct Athlete: Decodable {
                let id: Int?
                let firstname: String?
                let lastname: String?
            }
            let access_token: String
            let refresh_token: String?
            let expires_at: TimeInterval
            let athlete: Athlete?
        }
        let decoded = try JSONDecoder().decode(ExchangeResp.self, from: data)
        let athleteFullName = [decoded.athlete?.firstname, decoded.athlete?.lastname]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let prior = queue.authorizedCredentials()
        let saved = WatchStravaCredentials(
            clientId: clientId.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            accessToken: decoded.access_token,
            refreshToken: decoded.refresh_token ?? "",
            expiresAtUnix: decoded.expires_at,
            grantedScope: auth.grantedScopes.joined(separator: ","),
            athleteID: decoded.athlete?.id,
            athleteName: athleteFullName.isEmpty ? nil : athleteFullName,
            consentGranted: true,
            consentedAtUnix: Date().timeIntervalSince1970,
            autoUploadPhoneWorkouts: prior?.autoUploadPhoneWorkouts ?? true,
            autoUploadWatchRuns: prior?.autoUploadWatchRuns ?? true,
            autoUploadBandWorkouts: prior?.autoUploadBandWorkouts ?? false,
            allowHealthKitOverlapSuppression: prior?.allowHealthKitOverlapSuppression ?? true,
            tokenEndpointURL: normalizedOverride
        )
        guard authorizationGeneration == generation else { throw StravaOAuthError.stateMismatch }
        try queue.replaceAuthorization(saved)
        self.credentials = saved
        self.lastAuthMessage = athleteFullName.isEmpty
            ? "Connected to Strava."
            : "Connected to Strava as \(athleteFullName)."
        refreshStateSummary()
        return saved
    }

    func revokeAuthorization(deauthorizeURL: URL = StravaOAuthProtocol.deauthorizeEndpoint) async {
        let token = queue.authorizedCredentials()?.accessToken
        let canContactOriginal = queue.hasConsistentAuthorizationStorage()
        let generation = UUID()
        authorizationGeneration = generation
        // Persist local revocation authority before any external await.
        let outcome = queue.revokeLocalAuthorization()
        credentials = nil
        lastAuthMessage = outcome.message
        refreshStateSummary()
        if !canContactOriginal {
            lastAuthMessage = outcome.message + " External revocation not attempted because previous account storage is unresolved."
        } else if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let req = StravaOAuthProtocol.deauthorizeRequest(accessToken: token, deauthorizeURL: deauthorizeURL)
            let response = try? await transport.data(for: req)
            guard authorizationGeneration == generation else { return }
            let accepted = (response?.1 as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } == true
            lastAuthMessage = outcome.message + (accepted
                ? " Strava accepted external revocation."
                : " External revocation could not be confirmed.")
        }
    }

    #if canImport(AuthenticationServices) && canImport(UIKit)
    func startInteractiveOAuth(
        clientId: String,
        clientSecret: String? = nil,
        tokenEndpointOverride: String? = nil,
        redirectURI: String = StravaOAuthProtocol.defaultRedirectURI
    ) async {
        guard !isAuthorizing else { return }
        guard queue.hasConsistentAuthorizationStorage() else {
            lastAuthMessage = "Previous account transition is unresolved; local data retained."
            return
        }
        let pkce = StravaPKCE.generate()
        let authURL: URL
        let resolvedTokenURL: URL
        do {
            resolvedTokenURL = try StravaOAuthProtocol.validateTokenEndpoint(tokenEndpointOverride)
            let secretTrimmed = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if StravaOAuthProtocol.isDirectStravaHost(resolvedTokenURL) && secretTrimmed.isEmpty {
                throw StravaOAuthError.missingClientSecretOrBroker
            }
            authURL = try StravaOAuthProtocol.authorizationURL(
                clientId: clientId,
                redirectURI: redirectURI,
                pkce: pkce,
                forceApprovalPrompt: true
            )
        } catch {
            lastAuthMessage = error.localizedDescription
            return
        }
        isAuthorizing = true
        let interactiveGeneration = UUID()
        authorizationGeneration = interactiveGeneration
        defer { isAuthorizing = false }
        let scheme = URL(string: redirectURI)?.scheme ?? StravaOAuthProtocol.defaultRedirectScheme
        do {
            let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
                let authSession = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { url, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let url {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: StravaOAuthError.invalidCallbackURL)
                    }
                }
                authSession.presentationContextProvider = self
                authSession.prefersEphemeralWebBrowserSession = false
                if !authSession.start() {
                    continuation.resume(throwing: StravaOAuthError.invalidCallbackURL)
                }
            }
            guard authorizationGeneration == interactiveGeneration else { return }
            _ = try await handleOAuthCallback(
                callbackURL,
                expectedState: pkce.state,
                codeVerifier: pkce.codeVerifier,
                clientId: clientId,
                clientSecret: clientSecret,
                redirectURI: redirectURI,
                tokenURL: resolvedTokenURL,
                tokenEndpointOverride: tokenEndpointOverride,
                requestGeneration: interactiveGeneration
            )
            await flushIfAuthorized()
        } catch {
            // Do not let an abandoned authorization session overwrite the
            // state/message of a newer explicit sign-in or revocation.
            if authorizationGeneration == interactiveGeneration { lastAuthMessage = error.localizedDescription }
        }
    }
    #endif

    // MARK: - Canonical Converters & Auto-Queue Hooks

    // Pure value conversion also used by the synchronous manual FIT exporter.
    // Keep the OAuth, queue and published state on the main actor.
    nonisolated static func canonicalWorkout(from session: WorkoutSession, savedToHealthKit: Bool = false) -> StravaCanonicalWorkout? {
        guard session.phase == .saved, let end = session.endedAt, end > session.startedAt else { return nil }
        let sport = StravaSportKind(strapActivityKind: session.activityKind, hasGPS: session.hasGPS && !session.route.isEmpty)
        let startU = session.startedAt.timeIntervalSince1970
        let endU = end.timeIntervalSince1970

        var samplesByUnix: [Double: StravaWorkoutSample] = [:]
        for pt in session.route where pt.unix.isFinite && pt.unix >= startU && pt.unix <= endU
            && pt.latitude.isFinite && pt.longitude.isFinite
            && (-90...90).contains(pt.latitude) && (-180...180).contains(pt.longitude) {
            var existing = samplesByUnix[pt.unix] ?? StravaWorkoutSample(unix: pt.unix)
            existing.latitude = pt.latitude
            existing.longitude = pt.longitude
            existing.horizontalAccuracyMeters = pt.accuracyMeters
            if let hr = pt.heartRate, (30...240).contains(hr) {
                existing.heartRateBPM = hr
            }
            samplesByUnix[pt.unix] = existing
        }
        for hrSample in session.exportHeartRate ?? []
            where hrSample.unix.isFinite && hrSample.unix >= startU && hrSample.unix <= endU
                && (30...240).contains(hrSample.bpm) {
            var existing = samplesByUnix[hrSample.unix] ?? StravaWorkoutSample(unix: hrSample.unix)
            if existing.heartRateBPM == nil {
                existing.heartRateBPM = hrSample.bpm
            }
            samplesByUnix[hrSample.unix] = existing
        }
        let sortedSamples = samplesByUnix.values.sorted { $0.unix < $1.unix }
        let summaryHR = session.metrics.averageHeartRate.flatMap {
            (30...240).contains($0) ? $0 : nil
        }
        let summaryMaxHR = session.metrics.maximumHeartRate.flatMap {
            (30...240).contains($0) ? $0 : nil
        }

        // Split workout into active lap segments around recorded pauses when available.
        var lapSegments: [StravaWorkoutSegment] = []
        let pauses = (session.exportPauses ?? [])
            .filter { $0.end > $0.start && $0.start >= session.startedAt && $0.end <= end }
            .sorted { $0.start < $1.start }
        if !pauses.isEmpty {
            var cursor = startU
            for pause in pauses {
                let ps = pause.start.timeIntervalSince1970
                let pe = pause.end.timeIntervalSince1970
                if ps - cursor >= 5 {
                    lapSegments.append(StravaWorkoutSegment(
                        startUnix: cursor, endUnix: ps, label: session.activityLabel, sport: sport
                    ))
                }
                cursor = max(cursor, pe)
            }
            if endU - cursor >= 5 {
                lapSegments.append(StravaWorkoutSegment(
                    startUnix: cursor, endUnix: endU, label: session.activityLabel, sport: sport
                ))
            }
        }

        let isIndoor = !session.hasGPS || session.route.count < 2
            || sport == .indoorRun || sport == .indoorRide || sport == .strengthTraining
            || sport == .functionalFitness || sport == .hiit || sport == .elliptical
            || sport == .stairStepper || sport == .yoga || sport == .row

        return StravaCanonicalWorkout(
            canonicalID: StravaCanonicalWorkout.canonicalSessionID(for: session.id),
            source: .phoneWorkout,
            sport: sport,
            title: session.activityLabel.isEmpty ? "STRAP \(sport.stravaSportType)" : session.activityLabel,
            notes: nil,
            startedAtUnix: startU,
            endedAtUnix: endU,
            movingSeconds: session.metrics.elapsedSeconds,
            distanceMeters: max(0, session.metrics.distanceMeters),
            totalCalories: session.metrics.calories.flatMap { $0 > 0 ? Double($0) : nil },
            isIndoor: isIndoor,
            savedToHealthKit: savedToHealthKit,
            samples: sortedSamples,
            segments: lapSegments,
            summaryAvgHeartRateBPM: summaryHR,
            summaryMaxHeartRateBPM: summaryMaxHR,
            summaryHeartRateSampleCount: session.exportHeartRate?.count ?? sortedSamples.filter { $0.heartRateBPM != nil }.count
        )
    }

    nonisolated static func canonicalWorkout(
        from run: GPSRunRecord,
        bandHeartRates: [(unix: Int, bpm: Int)] = []
    ) -> StravaCanonicalWorkout {
        let hasGPS = run.route.count >= 2
        let sport: StravaSportKind = hasGPS ? .run : .indoorRun
        let startU = run.startedAt.timeIntervalSince1970
        let endU = run.endedAt.timeIntervalSince1970

        var hrBySecond: [Int: Int] = [:]
        for pair in bandHeartRates where (30...240).contains(pair.bpm) {
            hrBySecond[pair.unix] = pair.bpm
        }

        var samplesByUnix: [Double: StravaWorkoutSample] = [:]
        for pt in run.route where pt.unix.isFinite && pt.latitude.isFinite && pt.longitude.isFinite
            && (-90...90).contains(pt.latitude) && (-180...180).contains(pt.longitude) {
            let hr = hrBySecond[Int(pt.unix.rounded())]
            samplesByUnix[pt.unix] = StravaWorkoutSample(
                unix: pt.unix,
                latitude: pt.latitude,
                longitude: pt.longitude,
                horizontalAccuracyMeters: pt.accuracyMeters,
                altitudeMeters: pt.altitudeMeters,
                verticalAccuracyMeters: pt.verticalAccuracyMeters,
                heartRateBPM: hr,
                cadence: run.watchMetrics?.cadenceSpm.flatMap { $0.isFinite && $0 > 0 ? min(254, Int(($0 / 2.0).rounded())) : nil }
            )
        }
        for (unixInt, bpm) in hrBySecond {
            let u = Double(unixInt)
            if u >= startU && u <= endU && samplesByUnix[u] == nil {
                samplesByUnix[u] = StravaWorkoutSample(unix: u, heartRateBPM: bpm)
            }
        }
        let sorted = samplesByUnix.values.sorted { $0.unix < $1.unix }
        let summaryHR = run.watchMetrics?.meanHeartRate.flatMap {
            $0.isFinite && (30...240).contains(Int($0.rounded())) ? Int($0.rounded()) : nil
        }
        let rawSegments = run.effectiveRouteSegments
        let workoutSegments: [StravaWorkoutSegment] = rawSegments.count >= 2
            ? rawSegments.enumerated().compactMap { idx, seg in
                let validPts = seg.filter {
                    $0.unix.isFinite && $0.latitude.isFinite && (-90...90).contains($0.latitude)
                        && $0.longitude.isFinite && (-180...180).contains($0.longitude)
                }.sorted { $0.unix < $1.unix }
                guard let first = validPts.first, let last = validPts.last else { return nil }
                var dist = 0.0
                for pIdx in 1..<validPts.count {
                    let a = validPts[pIdx - 1], b = validPts[pIdx]
                    let lat1 = a.latitude * .pi / 180.0
                    let lat2 = b.latitude * .pi / 180.0
                    let dLat = (b.latitude - a.latitude) * .pi / 180.0
                    let dLon = (b.longitude - a.longitude) * .pi / 180.0
                    let sLat = sin(dLat / 2.0), sLon = sin(dLon / 2.0)
                    let h = sLat * sLat + cos(lat1) * cos(lat2) * sLon * sLon
                    dist += 2.0 * 6_371_000.0 * atan2(sqrt(h), sqrt(max(0.0, 1.0 - h)))
                }
                let segHRs = validPts.compactMap { hrBySecond[Int($0.unix.rounded())] }
                let segAvg = segHRs.isEmpty ? nil : Int((Double(segHRs.reduce(0, +)) / Double(segHRs.count)).rounded())
                return StravaWorkoutSegment(
                    startUnix: first.unix,
                    endUnix: max(first.unix, last.unix),
                    label: "Segment \(idx + 1)",
                    sport: sport,
                    distanceMeters: dist,
                    avgHeartRateBPM: segAvg ?? summaryHR,
                    maxHeartRateBPM: segHRs.max(),
                    repCount: nil
                )
            }
            : []
        return StravaCanonicalWorkout(
            canonicalID: StravaCanonicalWorkout.canonicalRunID(for: run.id),
            source: run.watchMetrics != nil ? .watchRun : .phoneGPSRun,
            sport: sport,
            title: run.watchMetrics != nil ? "STRAP Watch Run" : "STRAP GPS Run",
            notes: nil,
            startedAtUnix: startU,
            endedAtUnix: endU,
            movingSeconds: run.movingSeconds,
            distanceMeters: run.distanceMeters,
            totalCalories: run.watchMetrics?.activeEnergyKcal,
            isIndoor: !hasGPS,
            savedToHealthKit: run.watchMetrics?.savedToAppleHealth ?? false,
            samples: sorted,
            segments: workoutSegments,
            summaryAvgHeartRateBPM: summaryHR,
            summaryMaxHeartRateBPM: nil,
            summaryHeartRateSampleCount: run.watchMetrics?.heartRateSampleCount
        )
    }

    /// The two stores share timestamps, not a device-generated workout UUID.
    /// Both record types derive their ID from startUnix alone. An exact interval
    /// wins; otherwise both records must describe a majority of the same time.
    /// Conflicting plausible sports are ambiguous, regardless of SQL row order.
    nonisolated static func matchedBandSport(
        session: ActivitySession, candidates: [ContinuousActivityIntelligence.ContinuousSession]
    ) -> String {
        let start = session.startUnix, end = session.endUnix
        guard end > start else { return session.kind }
        var exact = Set<String>(), plausible = Set<String>()
        for c in candidates where c.endUnix > c.startUnix {
            if c.startUnix == start && c.endUnix == end { exact.insert(c.sport.rawValue); continue }
            let overlap = Double(min(end, c.endUnix)) - Double(max(start, c.startUnix))
            let union = Double(max(end, c.endUnix)) - Double(min(start, c.startUnix))
            if overlap > union / 2 { plausible.insert(c.sport.rawValue) }
        }
        let kinds = exact.isEmpty ? plausible : exact
        guard kinds.count == 1, let kind = kinds.first,
              kind != ContinuousActivityIntelligence.SportKind.unknown.rawValue,
              kind != ContinuousActivityIntelligence.SportKind.stationaryRest.rawValue else { return session.kind }
        return kind
    }

    static func canonicalWorkout(
        from bandSession: ActivitySession,
        heartRates: [(unix: Int, bpm: Int)],
        gymSets: [GymExerciseIntelligence.ExerciseSetSegment] = [],
        continuousCandidates: [ContinuousActivityIntelligence.ContinuousSession] = []
    ) -> StravaCanonicalWorkout? {
        guard bandSession.endUnix > bandSession.startUnix, bandSession.durationS >= 60 else { return nil }
        let startU = Double(bandSession.startUnix)
        let endU = Double(bandSession.endUnix)
        let effectiveKindRaw = matchedBandSport(session: bandSession, candidates: continuousCandidates)
        let sport = StravaSportKind(strapActivityKind: effectiveKindRaw, hasGPS: false)

        var byUnix: [Int: Int] = [:]
        for item in heartRates where item.unix >= bandSession.startUnix && item.unix <= bandSession.endUnix
            && (30...240).contains(item.bpm) {
            byUnix[item.unix] = item.bpm
        }
        let samples = byUnix.keys.sorted().map { u in
            StravaWorkoutSample(unix: Double(u), heartRateBPM: byUnix[u])
        }
        let avgHR = bandSession.meanHR.flatMap { (30...240).contains(Int($0.rounded())) ? Int($0.rounded()) : nil }
        let segments: [StravaWorkoutSegment] = gymSets
            .filter { $0.endUnix > $0.startUnix && Int($0.startUnix) >= bandSession.startUnix - 15 && Int($0.endUnix) <= bandSession.endUnix + 15 }
            .sorted { $0.startUnix < $1.startUnix }
            .map { set in
                let setHRs = byUnix.filter { Double($0.key) >= set.startUnix && Double($0.key) <= set.endUnix }.values
                let avg = setHRs.isEmpty ? nil : Int((Double(setHRs.reduce(0, +)) / Double(setHRs.count)).rounded())
                return StravaWorkoutSegment(
                    startUnix: set.startUnix,
                    endUnix: set.endUnix,
                    label: set.exercise.rawValue.replacingOccurrences(of: "_", with: " ").capitalized,
                    sport: .strengthTraining,
                    distanceMeters: nil,
                    avgHeartRateBPM: avg,
                    maxHeartRateBPM: setHRs.max(),
                    repCount: set.repCount
                )
            }

        return StravaCanonicalWorkout(
            canonicalID: StravaCanonicalWorkout.canonicalBandID(startUnix: bandSession.startUnix, endUnix: bandSession.endUnix),
            source: .mgBandSession,
            sport: sport,
            title: "STRAP \(sport.stravaSportType)",
            notes: bandSession.strain.map { String(format: "STRAP Exertion %.1f", $0) },
            startedAtUnix: startU,
            endedAtUnix: endU,
            movingSeconds: bandSession.durationS,
            distanceMeters: 0,
            totalCalories: nil,
            isIndoor: true,
            savedToHealthKit: false,
            samples: samples,
            segments: segments,
            summaryAvgHeartRateBPM: avgHR,
            summaryMaxHeartRateBPM: bandSession.maxHR,
            summaryHeartRateSampleCount: samples.count
        )
    }

    // MARK: - Enqueue, Deduplicate & Flush

    @discardableResult
    func enqueueIfPermitted(workoutSession: WorkoutSession, savedToHealthKit: Bool = false) async -> Bool {
        guard let creds = credentials, creds.isConfigured, creds.autoUploadPhoneWorkouts else { return false }
        guard let workout = Self.canonicalWorkout(from: workoutSession, savedToHealthKit: savedToHealthKit) else { return false }
        return await enqueueAndFlush(workout, format: .fit, authorizedBy: creds)
    }

    @discardableResult
    func enqueueIfPermitted(gpsRun: GPSRunRecord, bandHeartRates: [(unix: Int, bpm: Int)] = []) async -> Bool {
        guard let creds = credentials, creds.isConfigured else { return false }
        let isWatch = gpsRun.watchMetrics != nil
        guard isWatch ? creds.autoUploadWatchRuns : creds.autoUploadPhoneWorkouts else { return false }
        let workout = Self.canonicalWorkout(from: gpsRun, bandHeartRates: bandHeartRates)
        return await enqueueAndFlush(workout, format: .fit, authorizedBy: creds)
    }

    @discardableResult
    func enqueueIfPermitted(
        bandSession: ActivitySession,
        heartRates: [(unix: Int, bpm: Int)],
        gymSets: [GymExerciseIntelligence.ExerciseSetSegment] = [],
        continuousCandidates: [ContinuousActivityIntelligence.ContinuousSession] = [],
        now: Date = Date(),
        admissionStillValid: @MainActor () -> Bool = { true }
    ) async -> Bool {
        guard let creds = credentials, creds.isConfigured, creds.autoUploadBandWorkouts,
              admissionStillValid() else { return false }
        // Only auto-upload settled sessions (>= 5 min past endUnix) so an ongoing activity is not split.
        guard now.timeIntervalSince1970 - Double(bandSession.endUnix) >= 300 else { return false }
        guard let workout = Self.canonicalWorkout(
            from: bandSession,
            heartRates: heartRates,
            gymSets: gymSets,
            continuousCandidates: continuousCandidates
        ) else { return false }
        return await enqueueAndFlush(workout, format: .fit, authorizedBy: creds,
                                     admissionStillValid: admissionStillValid)
    }

    @discardableResult
    func enqueueManually(_ workout: StravaCanonicalWorkout, format: StravaUploadFormat = .fit) throws -> Bool {
        let added = try queue.enqueue(workout, format: format, automaticallyQueued: false)
        refreshCounters()
        refreshStateSummary()
        return added
    }

    private func enqueueAndFlush(_ workout: StravaCanonicalWorkout, format: StravaUploadFormat,
                                 authorizedBy creds: WatchStravaCredentials,
                                 admissionStillValid: @MainActor () -> Bool = { true }) async -> Bool {
        let generation = authorizationGeneration
        guard credentials == creds, queue.authorizedCredentials() == creds, admissionStillValid() else { return false }
        do {
            if creds.allowHealthKitOverlapSuppression {
                if workout.source == .phoneWorkout && workout.savedToHealthKit {
                    return false
                }
                if await externalHealthOverlapProvider?(workout) == true {
                    return false
                }
            }
            // The HealthKit overlap check may suspend while authorization, account
            // or upload preferences change. Never bind that old intent to the new athlete.
            // The local activity may have been deleted or superseded during
            // the same asynchronous overlap query. Check its current authority
            // again before creating an automatic outbox job.
            guard authorizationGeneration == generation, credentials == creds,
                  queue.authorizedCredentials() == creds, admissionStillValid() else { return false }
            let added = try queue.enqueue(workout, format: format, ownerAthleteID: creds.athleteID, automaticallyQueued: true)
            refreshCounters()
            if added {
                await flushIfAuthorized()
            } else {
                refreshStateSummary()
            }
            return added
        } catch {
            state = .failed(error.localizedDescription)
            return false
        }
    }

    func receiveExternalReceipt(_ receipt: StravaUploadedReceipt, legacyRunID: String?) {
        do {
            let verified = try queue.receiveExternalReceipt(receipt, legacyRunID: legacyRunID)
            if !verified { lastAuthMessage = "An unverified account upload receipt was retained separately. Local workout preserved." }
        } catch {
            lastAuthMessage = "Could not reconcile an external upload receipt. Local workout preserved."
        }
        refreshCounters()
        refreshStateSummary()
    }

    func markExternallyUploaded(
        canonicalID: String,
        externalID: String? = nil,
        activityID: Int? = nil,
        uploadID: Int? = nil,
        source: StravaWorkoutSource = .watchRun,
        sport: StravaSportKind = .run,
        startedAtUnix: Double,
        endedAtUnix: Double,
        distanceMeters: Double,
        legacyRunID: String? = nil
    ) {
        try? queue.markExternallyUploaded(
            canonicalID: canonicalID,
            externalID: externalID,
            activityID: activityID,
            uploadID: uploadID,
            source: source,
            sport: sport,
            startedAtUnix: startedAtUnix,
            endedAtUnix: endedAtUnix,
            distanceMeters: distanceMeters,
            legacyRunID: legacyRunID
        )
        refreshCounters()
        refreshStateSummary()
    }

    func flushIfAuthorized() async {
        let generation = authorizationGeneration
        let activeCreds = queue.authorizedCredentials()
        credentials = activeCreds
        state = .uploading
        let result = await queue.flush(credentials: activeCreds)
        guard authorizationGeneration == generation else { return }
        credentials = queue.authorizedCredentials()
        state = result
        refreshCounters()
    }

    func handleAppBecameActive() async {
        credentials = queue.authorizedCredentials()
        refreshCounters()
        guard credentials?.isConfigured == true else { refreshStateSummary(); return }
        if pendingCount > 0 || queue.hasUnreconciledUploads() {
            await flushIfAuthorized()
        } else {
            refreshStateSummary()
        }
    }

    func uploadedIDs() -> Set<String> {
        queue.uploadedIDs()
    }

    static func hasDefaultHealthKitConflict(for workout: StravaCanonicalWorkout) async -> Bool {
        if workout.canonicalID.hasPrefix("session-"),
           let uuid = UUID(uuidString: String(workout.canonicalID.dropFirst(8))),
           RecordedRunHealthRelay.shared.hasCompletedOrPartialExport(sessionID: uuid) {
            return true
        }
        let healthRelayActive = UserDefaults.standard.bool(forKey: RecordedRunHealthRelay.enabledKey)
        #if canImport(HealthKit)
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        let store = HKHealthStore()
        let start = Date(timeIntervalSince1970: workout.startedAtUnix - 120)
        let end = Date(timeIntervalSince1970: workout.endedAtUnix + 120)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let ownBundle = Bundle.main.bundleIdentifier
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: 16,
                sortDescriptors: nil
            ) { _, samples, _ in
                let workouts = (samples as? [HKWorkout]) ?? []
                let hasConflict = workouts.contains { hk in
                    let candidate = StravaUploadedReceipt(
                        canonicalID: hk.uuid.uuidString,
                        externalID: hk.uuid.uuidString,
                        activityID: nil,
                        uploadID: nil,
                        source: .phoneWorkout,
                        sport: .workout,
                        startedAtUnix: hk.startDate.timeIntervalSince1970,
                        endedAtUnix: hk.endDate.timeIntervalSince1970,
                        distanceMeters: 0,
                        uploadedAtUnix: 0
                    )
                    guard candidate.overlapsWindow(
                        startUnix: workout.startedAtUnix,
                        endUnix: workout.endedAtUnix
                    ) else { return false }
                    let bundleID = hk.sourceRevision.source.bundleIdentifier
                    if let ownBundle, bundleID == ownBundle {
                        // Only suppress STRAP's own HealthKit records when HealthKit relay (WorkoutPort)
                        // is actively syncing STRAP workouts to Strava.
                        return healthRelayActive
                    }
                    // External imports (e.g. Strava app, Apple Workout) overlapping this window always suppress.
                    return true
                }
                continuation.resume(returning: hasConflict)
            }
            store.execute(query)
        }
        #else
        return false
        #endif
    }

    private func refreshCounters() {
        pendingCount = queue.pendingJobsCount()
        uploadedCount = queue.uploadedIDs().count
        if let rl = try? queue.currentRateLimitState() {
            rateLimit = rl
        }
    }

    private func refreshStateSummary() {
        refreshCounters()
        if queue.requiresExplicitAuthorization() {
            state = .failed("Strava authorization held locally. Explicit sign-in required; queued workouts retained.")
            return
        }
        guard let creds = credentials, creds.isConfigured else {
            state = pendingCount > 0 ? .queued(pendingCount: pendingCount) : .notConfigured
            return
        }
        if pendingCount > 0 {
            state = .queued(pendingCount: pendingCount)
        } else {
            state = .idle
        }
    }
}

#if canImport(AuthenticationServices) && canImport(UIKit)
extension StravaDirectSyncManager: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }
}
#endif
