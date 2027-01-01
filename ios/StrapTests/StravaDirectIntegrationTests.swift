import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif
import XCTest
@testable import Strap

// MARK: - Deterministic In-Memory HTTP Transport (Guaranteed Zero Live Network Calls)

final class MockStravaTransport: StravaHTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let (response, data) = try handler(request)
        return (data, response)
    }
}

// MARK: - Minimal FIT Binary Inspector for Round-Trip Encoder Verification

private enum FITInspector {
    struct ParsedMessage {
        let globalNum: UInt16
        let fields: [UInt8: Data]
    }

    static func parseMessages(from fit: Data) throws -> [ParsedMessage] {
        XCTAssertGreaterThanOrEqual(fit.count, 16)
        XCTAssertEqual(fit[0], 14)
        XCTAssertEqual(String(data: fit[8..<12], encoding: .ascii), ".FIT")
        let headerCRC = UInt16(fit[12]) | (UInt16(fit[13]) << 8)
        XCTAssertEqual(headerCRC, StravaActivityFileEncoder.crc16(fit.subdata(in: 0..<12)))

        let dataSize = Int(UInt32(fit[4]) | (UInt32(fit[5]) << 8) | (UInt32(fit[6]) << 16) | (UInt32(fit[7]) << 24))
        XCTAssertEqual(fit.count, 14 + dataSize + 2)
        let trailingCRC = UInt16(fit[fit.count - 2]) | (UInt16(fit[fit.count - 1]) << 8)
        XCTAssertEqual(trailingCRC, StravaActivityFileEncoder.crc16(fit.subdata(in: 0..<(fit.count - 2))))

        var defs: [UInt8: (global: UInt16, fields: [(num: UInt8, size: Int)])] = [:]
        var out: [ParsedMessage] = []
        var pos = 14
        let end = 14 + dataSize
        while pos < end {
            let hdr = fit[pos]
            pos += 1
            let local = hdr & 0x0F
            if (hdr & 0x40) != 0 {
                pos += 2 // reserved + arch
                let global = UInt16(fit[pos]) | (UInt16(fit[pos + 1]) << 8)
                pos += 2
                let count = Int(fit[pos])
                pos += 1
                var fields: [(num: UInt8, size: Int)] = []
                for _ in 0..<count {
                    let num = fit[pos]
                    let size = Int(fit[pos + 1])
                    pos += 3
                    fields.append((num, size))
                }
                defs[local] = (global, fields)
            } else {
                guard let def = defs[local] else {
                    XCTFail("Missing FIT definition for local message \(local)")
                    break
                }
                var values: [UInt8: Data] = [:]
                for f in def.fields {
                    values[f.num] = fit.subdata(in: pos..<(pos + f.size))
                    pos += f.size
                }
                out.append(ParsedMessage(globalNum: def.global, fields: values))
            }
        }
        return out
    }

    static func u16(_ data: Data?) -> UInt16? {
        guard let data, data.count == 2 else { return nil }
        return UInt16(data[data.startIndex]) | (UInt16(data[data.startIndex + 1]) << 8)
    }

    static func u32(_ data: Data?) -> UInt32? {
        guard let data, data.count == 4 else { return nil }
        return UInt32(data[data.startIndex])
            | (UInt32(data[data.startIndex + 1]) << 8)
            | (UInt32(data[data.startIndex + 2]) << 16)
            | (UInt32(data[data.startIndex + 3]) << 24)
    }
}

/// Never write synthetic OAuth tokens into the application's real Keychain.
/// Each test owns a separate store, and relaunch tests reuse that store explicitly.
private final class TestStravaCredentialStore {
    private let lock = NSLock()
    private var value: WatchStravaCredentials?
    private let rejectsSave: Bool

    init(rejectsSave: Bool = false) { self.rejectsSave = rejectsSave }

    func load() -> WatchStravaCredentials? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func save(_ credentials: WatchStravaCredentials) throws {
        if rejectsSave { throw NSError(domain: "TestStravaCredentialStore", code: 1, userInfo: nil) }
        lock.lock()
        defer { lock.unlock() }
        value = credentials
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        value = nil
    }

    var store: WatchStravaCredentialStore {
        WatchStravaCredentialStore(load: load, save: save, clear: clear)
    }
}

// MARK: - Direct Strava Test Suite

final class StravaDirectIntegrationTests: XCTestCase {
    private let baseUnix: Double = 1_780_000_000

    @MainActor
    func testBandSportRequiresUnambiguousSessionEvidenceAndPreservesPayload() throws {
        let session = ActivitySession(startUnix: 1_000, endUnix: 2_800, kind: "run", steps: 0,
            meanHR: 110, walkTicks: 0, runTicks: 1)
        typealias Hint = ContinuousActivityIntelligence.ContinuousSession
        func hint(_ from: Int, _ to: Int, _ sport: ContinuousActivityIntelligence.SportKind) -> Hint {
            .init(startUnix: from, endUnix: to, sport: sport, confidence: 0.9, provenance: .r21Primary,
                  meanHRBPM: nil, meanDynAccelG: 0, pausedSeconds: 0, orientationChanges: 0, spectralConsistencyCPM: nil)
        }
        let previous = hint(600, 1_001, .walking), exact = hint(1_000, 2_800, .rowing)
        let shifted = hint(1_010, 2_790, .cycling), other = hint(1_020, 2_789, .walking)
        let baseline = try XCTUnwrap(StravaDirectSyncManager.canonicalWorkout(from: session, heartRates: [(2_000, 110)]))
        func check(_ hints: [Hint], _ expected: StravaSportKind, line: UInt = #line) throws {
            let result = try XCTUnwrap(StravaDirectSyncManager.canonicalWorkout(
                from: session, heartRates: [(2_000, 110)], continuousCandidates: hints))
            XCTAssertEqual(result.sport, expected, line: line)
            XCTAssertEqual(result.canonicalID, baseline.canonicalID, line: line)
            XCTAssertEqual(result.samples, baseline.samples, line: line)
            XCTAssertEqual(result.startedAtUnix, baseline.startedAtUnix, line: line)
            XCTAssertEqual(result.endedAtUnix, baseline.endedAtUnix, line: line)
        }
        try check([previous], .indoorRun)
        try check([hint(900, 1_000, .walking)], .indoorRun)
        try check([hint(1_000, 1_010, .walking)], .indoorRun) // equal start alone is not identity
        try check([previous, exact, shifted], .row)
        try check([shifted, exact, previous], .row)
        try check([previous, shifted], .indoorRide)
        try check([shifted, other], .indoorRun)
        try check([other, shifted], .indoorRun)
        try check([exact, hint(1_000, 2_800, .walking)], .indoorRun)
        try check([hint(1_000, 2_800, .unknown)], .indoorRun)
    }

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("strap-strava-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeGPSWorkout(id: UUID = UUID(), startOffset: Double = 0, duration: Double = 900) -> StravaCanonicalWorkout {
        let s = baseUnix + startOffset
        var samples: [StravaWorkoutSample] = []
        var dt: Double = 0
        while dt <= duration {
            let hr: Int = 145 + Int(dt / 180.0)
            let alt: Double = 210.0 + dt * 0.01
            let dist: Double = dt * 3.2
            samples.append(StravaWorkoutSample(
                unix: s + dt,
                latitude: 28.5 + dt * 0.00001,
                longitude: 77.2 + dt * 0.00001,
                horizontalAccuracyMeters: 4.0,
                altitudeMeters: alt,
                heartRateBPM: hr,
                cadence: 86,
                distanceMeters: dist
            ))
            dt += 30.0
        }
        return StravaCanonicalWorkout(
            canonicalID: StravaCanonicalWorkout.canonicalRunID(for: id),
            source: .phoneGPSRun,
            sport: .run,
            title: "Morning Tempo Run",
            notes: "Steady threshold",
            startedAtUnix: s,
            endedAtUnix: s + duration,
            movingSeconds: Int(duration),
            distanceMeters: duration * 3.2,
            totalCalories: 240,
            isIndoor: false,
            savedToHealthKit: false,
            samples: samples,
            segments: [],
            summaryAvgHeartRateBPM: 148,
            summaryMaxHeartRateBPM: 155,
            summaryHeartRateSampleCount: samples.count
        )
    }

    private final class MockState: @unchecked Sendable {
        private let lock = NSLock()
        var sawVerifier = false
        var sawSecret = false
        var sawDeauth = false
        var postCount = 0
        var step = 0
        func record(_ block: (MockState) -> Void) {
            lock.lock()
            block(self)
            lock.unlock()
        }
        func read<T>(_ block: (MockState) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return block(self)
        }
    }

    private func bodyString(from request: URLRequest) -> String {
        if let body = request.httpBody {
            return String(data: body, encoding: .utf8) ?? ""
        }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: - 1. OAuth PKCE, Consent, No Embedded Secret & Revocation

    func testOAuthPKCEStateScopeValidationWithoutClientSecretAndRevocation() async throws {
        let pkce = StravaPKCE.generate()
        XCTAssertGreaterThanOrEqual(pkce.codeVerifier.count, 43)
        XCTAssertFalse(pkce.codeChallenge.isEmpty)
        XCTAssertNotEqual(pkce.codeChallenge, pkce.codeVerifier)

        let authURL = try StravaOAuthProtocol.authorizationURL(clientId: "123456", pkce: pkce)
        let urlStr = authURL.absoluteString
        XCTAssertTrue(urlStr.contains("client_id=123456"))
        XCTAssertTrue(urlStr.contains("code_challenge=\(pkce.codeChallenge)"))
        XCTAssertTrue(urlStr.contains("code_challenge_method=S256"))
        XCTAssertFalse(urlStr.contains("client_secret"))

        // State mismatch rejected
        let badStateURL = URL(string: "strap-strava://localhost/oauth/callback?code=abc&scope=activity:write&state=wrong")!
        XCTAssertThrowsError(try StravaOAuthProtocol.parseCallback(url: badStateURL, expectedState: pkce.state))

        // Denied authorization rejected
        let deniedURL = URL(string: "strap-strava://localhost/oauth/callback?error=access_denied&state=\(pkce.state)")!
        XCTAssertThrowsError(try StravaOAuthProtocol.parseCallback(url: deniedURL, expectedState: pkce.state))

        // Missing write scope rejected
        let readOnlyURL = URL(string: "strap-strava://localhost/oauth/callback?code=abc&scope=read&state=\(pkce.state)")!
        XCTAssertThrowsError(try StravaOAuthProtocol.parseCallback(url: readOnlyURL, expectedState: pkce.state))

        // Direct Strava endpoint without personal client_secret MUST fail closed
        let probe = MockState()
        let transport = MockStravaTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/oauth/token") {
                let bodyStr = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                probe.record {
                    $0.sawVerifier = bodyStr.contains("code_verifier=\(pkce.codeVerifier)")
                    $0.sawSecret = bodyStr.contains("client_secret=")
                }
                let payload = """
                {"access_token":"tok_1","refresh_token":"ref_1","expires_at":\(Int(Date().timeIntervalSince1970) + 7200),"athlete":{"id":42,"firstname":"Ribhu","lastname":"P"}}
                """.data(using: .utf8)!
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, payload)
            } else if path.hasSuffix("/oauth/deauthorize") {
                probe.record { $0.sawDeauth = true }
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
            }
            XCTFail("Unexpected path \(path)")
            return (HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }

        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = TestStravaCredentialStore()
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: transport, loadCredentials: false, credentialStore: storage.store)
        }
        let goodURL = URL(string: "strap-strava://localhost/oauth/callback?code=authcode99&scope=read,activity:write,activity:read_all&state=\(pkce.state)")!

        do {
            _ = try await manager.handleOAuthCallback(
                goodURL, expectedState: pkce.state, codeVerifier: pkce.codeVerifier, clientId: "123456"
            )
            XCTFail("Direct Strava token exchange without client_secret must be rejected")
        } catch let err as StravaOAuthError {
            XCTAssertEqual(err, .missingClientSecretOrBroker)
        }

        // Insecure non-HTTPS external broker URL MUST be rejected
        do {
            _ = try await manager.handleOAuthCallback(
                goodURL, expectedState: pkce.state, codeVerifier: pkce.codeVerifier, clientId: "123456",
                tokenEndpointOverride: "http://insecure.example.com/oauth/token"
            )
            XCTFail("Insecure HTTP broker URL must be rejected")
        } catch let err as StravaOAuthError {
            XCTAssertEqual(err, .insecureBrokerURL)
        }

        // Owner-hosted HTTPS broker mode succeeds WITHOUT client_secret on device (PKCE code_verifier forwarded)
        let brokerCreds = try await manager.handleOAuthCallback(
            goodURL, expectedState: pkce.state, codeVerifier: pkce.codeVerifier, clientId: "123456",
            tokenEndpointOverride: "https://broker.example.com/oauth/token"
        )
        XCTAssertTrue(probe.read(\.sawVerifier))
        XCTAssertFalse(probe.read(\.sawSecret), "Broker mode must keep client_secret off the device")
        XCTAssertTrue(brokerCreds.usesCustomTokenBroker)
        XCTAssertTrue(brokerCreds.canRefresh)
        XCTAssertTrue(brokerCreds.isConfigured)
        XCTAssertEqual(brokerCreds.athleteName, "Ribhu P")
        XCTAssertTrue(brokerCreds.consentGranted)
        XCTAssertEqual(storage.load()?.accessToken, brokerCreds.accessToken)

        // Direct personal-app mode WITH owner's Keychain client_secret succeeds
        let directCreds = try await manager.handleOAuthCallback(
            goodURL, expectedState: pkce.state, codeVerifier: pkce.codeVerifier,
            clientId: "123456", clientSecret: "owner_personal_secret"
        )
        XCTAssertTrue(probe.read(\.sawSecret), "Direct Strava mode must pass owner's personal client_secret")
        XCTAssertFalse(directCreds.usesCustomTokenBroker)
        XCTAssertTrue(directCreds.canRefresh)

        XCTAssertEqual(storage.load()?.clientSecret, directCreds.clientSecret)
        let restored = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: transport, credentialStore: storage.store)
        }
        let restoredCredentials = await MainActor.run { restored.credentials }
        XCTAssertEqual(restoredCredentials?.accessToken, directCreds.accessToken)
        await manager.revokeAuthorization()
        XCTAssertTrue(probe.read(\.sawDeauth))
        let clearedCreds = await MainActor.run { manager.credentials }
        XCTAssertNil(clearedCreds)
        XCTAssertNil(storage.load())

        // Credential description & error sanitization must never leak secrets/tokens
        XCTAssertFalse(directCreds.description.contains("owner_personal_secret"))
        XCTAssertFalse(directCreds.description.contains("tok_1"))
        XCTAssertFalse(directCreds.description.contains("ref_1"))
        XCTAssertTrue(directCreds.description.contains("[REDACTED]"))
        let redacted = WatchStravaCredentials.redact("bad token tok_1 secret owner_personal_secret", secrets: ["tok_1", "owner_personal_secret"])
        XCTAssertFalse(redacted.contains("tok_1"))
        XCTAssertFalse(redacted.contains("owner_personal_secret"))
    }

    func testOAuthStorageFailureDoesNotPublishCredentials() async throws {
        let pkce = StravaPKCE.generate()
        let url = URL(string: "strap-strava://localhost/oauth/callback?code=abc&scope=activity:write&state=\(pkce.state)")!
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = TestStravaCredentialStore(rejectsSave: true)
        let transport = MockStravaTransport { req in
            let payload = Data(#"{"access_token":"synthetic","refresh_token":"synthetic-refresh","expires_at":4102444800}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, payload)
        }
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: transport, loadCredentials: false, credentialStore: storage.store)
        }
        do {
            _ = try await manager.handleOAuthCallback(
                url, expectedState: pkce.state, codeVerifier: pkce.codeVerifier, clientId: "123456",
                tokenEndpointOverride: "https://broker.example.com/oauth/token"
            )
            XCTFail("Storage errors must not authorize the manager")
        } catch {
            XCTAssertEqual((error as NSError).domain, "TestStravaCredentialStore")
        }
        let credentials = await MainActor.run { manager.credentials }
        XCTAssertNil(credentials)
        XCTAssertNil(storage.load())
    }

    // MARK: - 2. Multi-Sport FIT & TCX Encoding, Indoor Support, Hybrid/Strength & Anti-Fabrication

    func testFITAndTCXEncodeIndoorStrengthHybridWithoutFakeGPS() throws {
        let s = baseUnix + 100
        let hrSamples = (0..<12).map { i in
            StravaWorkoutSample(unix: s + Double(i * 60), heartRateBPM: 122 + (i % 4) * 8)
        }
        let sets = [
            StravaWorkoutSegment(startUnix: s, endUnix: s + 240, label: "Sled Push", sport: .functionalFitness, distanceMeters: 50, avgHeartRateBPM: 152, maxHeartRateBPM: 164, repCount: nil),
            StravaWorkoutSegment(startUnix: s + 300, endUnix: s + 660, label: "Bench Press", sport: .strengthTraining, distanceMeters: nil, avgHeartRateBPM: 128, maxHeartRateBPM: 141, repCount: 10),
        ]
        let workout = StravaCanonicalWorkout(
            canonicalID: StravaCanonicalWorkout.canonicalBandID(startUnix: Int(s), endUnix: Int(s + 720)),
            source: .mgBandSession,
            sport: .functionalFitness,
            title: "HYROX + Strength Block",
            notes: "Strap strain 11.4",
            startedAtUnix: s,
            endedAtUnix: s + 720,
            movingSeconds: 720,
            distanceMeters: 50,
            totalCalories: nil,
            isIndoor: true,
            savedToHealthKit: false,
            samples: hrSamples,
            segments: sets,
            summaryAvgHeartRateBPM: 136,
            summaryMaxHeartRateBPM: 164,
            summaryHeartRateSampleCount: hrSamples.count
        )

        let fitData = try StravaActivityFileEncoder.encodeFIT(workout)
        let messages = try FITInspector.parseMessages(from: fitData)
        let records = messages.filter { $0.globalNum == 20 }
        let laps = messages.filter { $0.globalNum == 19 }
        let sessions = messages.filter { $0.globalNum == 18 }

        XCTAssertEqual(records.count, hrSamples.count)
        XCTAssertNil(records.first?.fields[0], "Indoor non-GPS FIT must omit position_lat rather than emitting 0,0")
        XCTAssertNil(records.first?.fields[1], "Indoor non-GPS FIT must omit position_long rather than emitting 0,0")
        XCTAssertEqual(records.first?.fields[3]?.first, 122)

        XCTAssertEqual(laps.count, 2)
        XCTAssertEqual(laps.first?.fields[15]?.first, 152)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.fields[5]?.first, 10) // training
        XCTAssertEqual(sessions.first?.fields[6]?.first, 26) // cardio_training (CrossFit / Hybrid)
        XCTAssertEqual(FITInspector.u16(sessions.first?.fields[11]), UInt16.max, "Unmeasured calories stay invalid sentinel")

        let tcxData = try StravaActivityFileEncoder.encodeTCX(workout)
        let tcxText = String(decoding: tcxData, as: UTF8.self)
        XCTAssertTrue(XMLParser(data: tcxData).parse())
        XCTAssertFalse(tcxText.contains("<Position>"))
        XCTAssertTrue(tcxText.contains("<HeartRateBpm><Value>122</Value></HeartRateBpm>"))
        XCTAssertTrue(tcxText.contains("Bench Press · 10 reps"))
        XCTAssertFalse(tcxText.contains("<Calories>"))
    }

    func testIncompleteOrFabricatedWorkoutsRejectedBeforeUpload() {
        let emptyIndoor = StravaCanonicalWorkout(
            canonicalID: "empty-1",
            source: .phoneWorkout,
            sport: .strengthTraining,
            title: "Empty",
            notes: nil,
            startedAtUnix: baseUnix,
            endedAtUnix: baseUnix + 120,
            movingSeconds: 120,
            distanceMeters: 0,
            totalCalories: nil,
            isIndoor: true,
            savedToHealthKit: false,
            samples: [],
            segments: [],
            summaryAvgHeartRateBPM: nil,
            summaryMaxHeartRateBPM: nil,
            summaryHeartRateSampleCount: nil
        )
        XCTAssertThrowsError(try StravaActivityFileEncoder.encodeFIT(emptyIndoor))

        let tooShort = makeGPSWorkout(duration: 5)
        XCTAssertThrowsError(try StravaActivityFileEncoder.encodeFIT(tooShort))

        let badHR = StravaCanonicalWorkout(
            canonicalID: "bad-hr",
            source: .phoneWorkout,
            sport: .indoorRun,
            title: "Bad HR",
            notes: nil,
            startedAtUnix: baseUnix,
            endedAtUnix: baseUnix + 300,
            movingSeconds: 300,
            distanceMeters: 500,
            totalCalories: nil,
            isIndoor: true,
            savedToHealthKit: false,
            samples: [StravaWorkoutSample(unix: baseUnix + 10, heartRateBPM: 295)],
            segments: [],
            summaryAvgHeartRateBPM: nil,
            summaryMaxHeartRateBPM: nil,
            summaryHeartRateSampleCount: 1
        )
        XCTAssertThrowsError(try StravaActivityFileEncoder.encodeTCX(badHR))
    }

    // MARK: - 3. Cross-Device Canonical Identity, HealthKit Overlap & Queue Failures

    func testWatchPhoneHealthKitDuplicatePreventionAcrossRoutes() async throws {
        let sharedID = UUID()
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir)

        let probe = MockState()
        let transport = MockStravaTransport { req in
            let path = req.url?.path ?? ""
            if path == "/api/v3/uploads", req.httpMethod == "POST" {
                probe.record { $0.postCount += 1 }
                return (HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"id":551,"activity_id":991}"#.utf8))
            }
            if path == "/api/v3/uploads/551" {
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"id":551,"activity_id":991,"error":null}"#.utf8))
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let queue = WatchStravaUploadQueue(
            files: files, credentialStore: TestStravaCredentialStore().store,
            transport: transport,
            pollIntervalSeconds: 0,
            maxPollAttempts: 2,
            healthOverlapCheck: { workout in
                workout.title.contains("AlreadyInHealthKit")
            }
        )

        let creds = WatchStravaCredentials(
            clientId: "cid", clientSecret: "owner_secret", accessToken: "tok", refreshToken: "ref",
            expiresAtUnix: Date().timeIntervalSince1970 + 3600, grantedScope: "activity:write,activity:read_all"
        )

        // Upload once with canonical phone/watch ID
        let run1 = makeGPSWorkout(id: sharedID)
        XCTAssertTrue(try queue.enqueue(run1))
        let s1 = await queue.flush(credentials: creds)
        XCTAssertEqual(s1, .uploaded)
        XCTAssertEqual(probe.read(\.postCount), 1)

        // Overlapping band session covering same workout window must be suppressed!
        let bandOverlap = StravaCanonicalWorkout(
            canonicalID: StravaCanonicalWorkout.canonicalBandID(startUnix: Int(run1.startedAtUnix + 60), endUnix: Int(run1.endedAtUnix - 30)),
            source: .mgBandSession,
            sport: .run,
            title: "Overlap Band Run",
            notes: nil,
            startedAtUnix: run1.startedAtUnix + 60,
            endedAtUnix: run1.endedAtUnix - 30,
            movingSeconds: 810,
            distanceMeters: 2400,
            totalCalories: nil,
            isIndoor: true,
            savedToHealthKit: false,
            samples: [StravaWorkoutSample(unix: run1.startedAtUnix + 120, heartRateBPM: 148)],
            segments: [],
            summaryAvgHeartRateBPM: 148,
            summaryMaxHeartRateBPM: nil,
            summaryHeartRateSampleCount: 1
        )
        XCTAssertFalse(try queue.enqueue(bandOverlap), "Overlapping window must suppress duplicate upload")

        // HealthKit-owned overlap is skipped automatically on flush
        let hkWorkout = StravaCanonicalWorkout(
            canonicalID: "session-\(UUID().uuidString.lowercased())",
            source: .phoneWorkout,
            sport: .run,
            title: "AlreadyInHealthKit",
            notes: nil,
            startedAtUnix: baseUnix + 10_000,
            endedAtUnix: baseUnix + 10_600,
            movingSeconds: 600,
            distanceMeters: 1500,
            totalCalories: nil,
            isIndoor: false,
            savedToHealthKit: false,
            samples: makeGPSWorkout(startOffset: 10_000, duration: 600).samples,
            segments: [],
            summaryAvgHeartRateBPM: 145,
            summaryMaxHeartRateBPM: 150,
            summaryHeartRateSampleCount: 20
        )
        XCTAssertTrue(try queue.enqueue(hkWorkout))
        _ = await queue.flush(credentials: creds)
        XCTAssertEqual(probe.read(\.postCount), 1, "HealthKit overlap must suppress duplicate direct upload")
    }

    func testExpiredTokenRefreshRateLimitBackoffResponseLossAndRelaunch() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir)

        var clockNow = Date(timeIntervalSince1970: baseUnix + 5_000)
        let probe = MockState()
        let workout = makeGPSWorkout(startOffset: 5_000, duration: 600)

        let transport = MockStravaTransport { req in
            let currentStep = probe.read { state -> Int in
                state.step += 1
                return state.step
            }
            let path = req.url?.path ?? ""
            if path == "/oauth/token" {
                return (
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"access_token":"fresh_tok","refresh_token":"ref_2","expires_at":1780099999}"#.utf8)
                )
            }
            if path == "/api/v3/uploads" {
                if currentStep <= 2 {
                    return (
                        HTTPURLResponse(
                            url: req.url!, statusCode: 429, httpVersion: nil,
                            headerFields: ["Retry-After": "120", "X-RateLimit-Limit": "100,1000", "X-RateLimit-Usage": "100,250"]
                        )!,
                        Data(#"{"message":"Rate Limit Exceeded"}"#.utf8)
                    )
                }
                return (HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
            }
            if path == "/api/v3/athlete/activities" {
                let iso = ISO8601DateFormatter()
                let startedISO = iso.string(from: Date(timeIntervalSince1970: workout.startedAtUnix))
                let resp = #"[{"id":777888,"external_id":"\#(workout.externalID)","start_date":"\#(startedISO)","elapsed_time":600}]"#
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(resp.utf8))
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let expiredCreds = WatchStravaCredentials(
            clientId: "cid", clientSecret: "owner_secret", accessToken: "old_tok", refreshToken: "ref_1",
            expiresAtUnix: clockNow.timeIntervalSince1970 - 60, grantedScope: "activity:write,activity:read_all"
        )

        var refreshedCredsSaved: WatchStravaCredentials?
        let storage = TestStravaCredentialStore()
        let q1 = WatchStravaUploadQueue(
            files: files, credentialStore: storage.store,
            transport: transport,
            nowProvider: { clockNow },
            sleepNanoseconds: { _ in },
            pollIntervalSeconds: 0,
            maxPollAttempts: 2,
            onCredentialsUpdated: { refreshedCredsSaved = $0 }
        )
        XCTAssertTrue(try q1.enqueue(workout))
        let state1 = await q1.flush(credentials: expiredCreds)
        XCTAssertNotNil(refreshedCredsSaved)
        XCTAssertEqual(refreshedCredsSaved?.accessToken, "fresh_tok")
        XCTAssertEqual(storage.load()?.accessToken, "fresh_tok")
        guard case .failed(let rateMsg) = state1 else { return XCTFail("Expected 429 rate-limit failure") }
        XCTAssertTrue(rateMsg.contains("429") || rateMsg.contains("rate"))

        // Relaunch within rate-limit window: must stay queued without hammering network
        let stepBeforeRelaunch = probe.read(\.step)
        let q2 = WatchStravaUploadQueue(
            files: files, credentialStore: storage.store, transport: transport, nowProvider: { clockNow.addingTimeInterval(30) },
            sleepNanoseconds: { _ in }, pollIntervalSeconds: 0, maxPollAttempts: 2
        )
        let state2 = await q2.flush(credentials: storage.load())
        guard case .failed(let blockedMsg) = state2 else { return XCTFail("Expected persisted rate-limit window") }
        XCTAssertTrue(blockedMsg.contains("rate limit"))
        XCTAssertEqual(probe.read(\.step), stepBeforeRelaunch, "Must not send HTTP traffic before Retry-After expires")

        // Simulate response loss recovery after backoff expires with persistent in_flight marker
        clockNow = clockNow.addingTimeInterval(150)
        let inFlight = WatchStravaUploadQueue.InFlightAttempt(
            storageKey: workout.canonicalID,
            canonicalID: workout.canonicalID,
            externalID: workout.externalID,
            startedAtUnix: workout.startedAtUnix,
            endedAtUnix: workout.endedAtUnix,
            payloadSHA256: "abc",
            attemptStartedUnix: clockNow.timeIntervalSince1970 - 10,
            uploadID: nil
        )
        try files.write(inFlight, to: dir.appendingPathComponent("strava_inflight.json"))
        let q3 = WatchStravaUploadQueue(
            files: files, credentialStore: storage.store, transport: transport, nowProvider: { clockNow },
            sleepNanoseconds: { _ in }, pollIntervalSeconds: 0, maxPollAttempts: 2
        )
        let state3 = await q3.flush(credentials: storage.load())
        XCTAssertEqual(state3, .uploaded)
        XCTAssertEqual(try q3.uploadedReceipts()[workout.canonicalID]?.activityID, 777888)
        XCTAssertEqual(q3.pendingJobsCount(), 0)
    }

    func testUnreadableUploadedLedgerFailsClosedWithoutDataLoss() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir)
        let q = WatchStravaUploadQueue(files: files, credentialStore: TestStravaCredentialStore().store)
        let workout = makeGPSWorkout(startOffset: 20_000)
        XCTAssertTrue(try q.enqueue(workout))

        let ledgerURL = dir.appendingPathComponent("strava_uploaded.json")
        try Data("{corrupt-json".utf8).write(to: ledgerURL)

        let creds = WatchStravaCredentials(
            clientId: "cid", clientSecret: "", accessToken: "tok", refreshToken: "ref",
            expiresAtUnix: Date().timeIntervalSince1970 + 3600, grantedScope: "activity:write"
        )
        let state = await q.flush(credentials: creds)
        guard case .failed = state else { return XCTFail("Corrupt uploaded ledger must fail closed") }
        XCTAssertEqual(try Data(contentsOf: ledgerURL), Data("{corrupt-json".utf8))
        XCTAssertEqual(q.pendingJobsCount(), 1)
    }

    func testAccountSwitchIsolationAndDisconnectPreservesQueue() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir)

        let probe = MockState()
        let transport = MockStravaTransport { req in
            let path = req.url?.path ?? ""
            if path == "/api/v3/uploads", req.httpMethod == "POST" {
                let n = probe.read { s -> Int in
                    s.postCount += 1
                    return s.postCount
                }
                return (HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"id":\#(600 + n),"activity_id":\#(900 + n)}"#.utf8))
            }
            if path.hasPrefix("/api/v3/uploads/") {
                let id = Int(path.split(separator: "/").last ?? "0") ?? 0
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"id":\#(id),"activity_id":\#(id + 300)}"#.utf8))
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let queue = WatchStravaUploadQueue(
            files: files, credentialStore: TestStravaCredentialStore().store,
            transport: transport,
            pollIntervalSeconds: 0,
            maxPollAttempts: 2
        )

        let credsA = WatchStravaCredentials(
            clientId: "cid", clientSecret: "sec", accessToken: "tokA", refreshToken: "refA",
            expiresAtUnix: Date().timeIntervalSince1970 + 3600, grantedScope: "activity:write,activity:read_all",
            athleteID: 101
        )
        let credsB = WatchStravaCredentials(
            clientId: "cid", clientSecret: "sec", accessToken: "tokB", refreshToken: "refB",
            expiresAtUnix: Date().timeIntervalSince1970 + 3600, grantedScope: "activity:write,activity:read_all",
            athleteID: 202
        )

        // Athlete A uploads workout W1
        let w1 = makeGPSWorkout(startOffset: 0, duration: 600)
        XCTAssertTrue(try queue.enqueue(w1))
        let resA = await queue.flush(credentials: credsA)
        XCTAssertEqual(resA, .uploaded)
        XCTAssertTrue(queue.uploadedIDs().contains(w1.canonicalID))

        // Disconnect clears transient in-flight state while keeping queued workout W2
        let w2 = makeGPSWorkout(startOffset: 5_000, duration: 600)
        XCTAssertTrue(try queue.enqueue(w2))
        queue.clearTransientAuthState()
        XCTAssertEqual(queue.pendingJobsCount(), 1)

        // Switch to Athlete B: A's W1 receipt must NOT leak, AND A's queued W2 must NOT
        // be uploaded to B without explicit authorization. B's own W3 uploads cleanly.
        try queue.switchAccount(to: 202)
        let w3 = makeGPSWorkout(startOffset: 9_000, duration: 600)
        XCTAssertTrue(try queue.enqueue(w3))
        let resB = await queue.flush(credentials: credsB)
        XCTAssertEqual(resB, .uploaded)
        XCTAssertFalse(queue.uploadedIDs().contains(w1.canonicalID), "Athlete A receipts must not leak to Athlete B")
        XCTAssertFalse(queue.uploadedIDs().contains(w2.canonicalID), "Athlete A queued workout must NOT upload to Athlete B without authorization")
        XCTAssertTrue(queue.uploadedIDs().contains(w3.canonicalID))

        // Switching back to Athlete A uploads A's preserved queued W2 cleanly!
        XCTAssertTrue(try queue.switchAccount(to: 101))
        XCTAssertTrue(queue.uploadedIDs().contains(w1.canonicalID))
        XCTAssertFalse(queue.uploadedIDs().contains(w3.canonicalID))
        let resA2 = await queue.flush(credentials: credsA)
        XCTAssertEqual(resA2, .uploaded)
        XCTAssertTrue(queue.uploadedIDs().contains(w2.canonicalID))
    }

    func testRoute01OutboxFileRemovedOnlyAfterPersistedReadableReceiptAndUnrelatedKept() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir)
        let queue = WatchStravaUploadQueue(files: files, credentialStore: TestStravaCredentialStore().store)

        let wMatch = makeGPSWorkout(startOffset: 100, duration: 300)
        let wOther = makeGPSWorkout(startOffset: 20_000, duration: 300)
        XCTAssertTrue(try queue.enqueue(wMatch, revision: 2, ownerAthleteID: 101))
        XCTAssertTrue(try queue.enqueue(wOther, revision: 1, ownerAthleteID: 101))

        let jobsDir = dir.appendingPathComponent("strava_jobs", isDirectory: true)
        let matchFile = jobsDir.appendingPathComponent(wMatch.canonicalID + ".json")
        let otherFile = jobsDir.appendingPathComponent(wOther.canonicalID + ".json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: matchFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFile.path))

        // Injected corrupt receipts ledger failure leaves BOTH outbox files untouched.
        let receiptsURL = dir.appendingPathComponent("strava_receipts.json")
        try Data("corrupt-receipts".utf8).write(to: receiptsURL)
        XCTAssertThrowsError(try queue.markExternallyUploaded(
            canonicalID: wMatch.canonicalID,
            activityID: 999,
            source: .phoneGPSRun,
            sport: .run,
            startedAtUnix: wMatch.startedAtUnix,
            endedAtUnix: wMatch.endedAtUnix,
            distanceMeters: wMatch.distanceMeters,
            revision: 2,
            athleteID: 101
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: matchFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFile.path))

        // With healthy ledger, matching file disappears on disk while unrelated file remains.
        try? FileManager.default.removeItem(at: receiptsURL)
        try queue.markExternallyUploaded(
            canonicalID: wMatch.canonicalID,
            activityID: 999,
            source: .phoneGPSRun,
            sport: .run,
            startedAtUnix: wMatch.startedAtUnix,
            endedAtUnix: wMatch.endedAtUnix,
            distanceMeters: wMatch.distanceMeters,
            revision: 2,
            athleteID: 101
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: matchFile.path), "Exact matching outbox file must be deleted on disk")
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFile.path), "Unrelated queued outbox file must remain untouched")

        let persisted = try XCTUnwrap(try queue.uploadedReceipts()[wMatch.canonicalID])
        XCTAssertEqual(persisted.revision, 2)
        XCTAssertEqual(persisted.athleteID, 101)

        // Relaunched queue still sees persisted receipt and single remaining pending file.
        let relaunched = WatchStravaUploadQueue(files: files, credentialStore: TestStravaCredentialStore().store)
        XCTAssertTrue(relaunched.uploadedIDs().contains(wMatch.canonicalID))
        XCTAssertEqual(relaunched.pendingJobsCount(), 1)

        // Repeated external mark is idempotent and leaves unrelated file intact.
        try relaunched.markExternallyUploaded(
            canonicalID: wMatch.canonicalID,
            activityID: 999,
            source: .phoneGPSRun,
            sport: .run,
            startedAtUnix: wMatch.startedAtUnix,
            endedAtUnix: wMatch.endedAtUnix,
            distanceMeters: wMatch.distanceMeters,
            revision: 2,
            athleteID: 101
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFile.path))
    }

    func testPermanentFailureDoesNotStarveSubsequentValidWorkout() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir)

        let probe = MockState()
        let transport = MockStravaTransport { req in
            let path = req.url?.path ?? ""
            if path == "/api/v3/uploads", req.httpMethod == "POST" {
                probe.record { $0.postCount += 1 }
                return (HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"id":801,"activity_id":901}"#.utf8))
            }
            if path == "/api/v3/uploads/801" {
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"id":801,"activity_id":901}"#.utf8))
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let queue = WatchStravaUploadQueue(
            files: files, credentialStore: TestStravaCredentialStore().store,
            transport: transport,
            pollIntervalSeconds: 0,
            maxPollAttempts: 2
        )
        let creds = WatchStravaCredentials(
            clientId: "cid", clientSecret: "sec", accessToken: "tok", refreshToken: "ref",
            expiresAtUnix: Date().timeIntervalSince1970 + 3600, grantedScope: "activity:write,activity:read_all"
        )

        // Write an invalid workout directly to jobsDir (earlier timestamp than valid workout)
        let badWorkout = StravaCanonicalWorkout(
            canonicalID: "bad-early-job",
            source: .phoneWorkout,
            sport: .strengthTraining,
            title: "Corrupt HR",
            notes: nil,
            startedAtUnix: baseUnix,
            endedAtUnix: baseUnix + 300,
            movingSeconds: 300,
            distanceMeters: 0,
            totalCalories: nil,
            isIndoor: true,
            savedToHealthKit: false,
            samples: [StravaWorkoutSample(unix: baseUnix + 10, heartRateBPM: 299)],
            segments: [],
            summaryAvgHeartRateBPM: nil,
            summaryMaxHeartRateBPM: nil,
            summaryHeartRateSampleCount: 1
        )
        let badJob = WatchStravaUploadQueue.QueuedJob(
            storageKey: badWorkout.canonicalID,
            canonicalID: badWorkout.canonicalID,
            workout: badWorkout,
            legacyWatchRun: nil,
            format: .fit,
            createdAtUnix: baseUnix
        )
        let jobsDir = dir.appendingPathComponent("strava_jobs", isDirectory: true)
        try FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        try files.write(badJob, to: jobsDir.appendingPathComponent("bad-early-job.json"))

        let goodWorkout = makeGPSWorkout(startOffset: 10_000, duration: 600)
        XCTAssertTrue(try queue.enqueue(goodWorkout))

        let state = await queue.flush(credentials: creds)
        guard case .failed = state else { return XCTFail("Expected surfaced failure for bad job") }
        XCTAssertEqual(probe.read(\.postCount), 1, "Subsequent valid workout must NOT be starved by earlier bad job")
        XCTAssertTrue(queue.uploadedIDs().contains(goodWorkout.canonicalID))
        XCTAssertEqual(queue.pendingJobsCount(), 1, "Failed job must remain preserved, never silently discarded")
    }
}
