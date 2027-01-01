import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
#if canImport(Strap)
@testable import Strap
#endif

// No real Keychain, network, account, personal location or workout data.
final class StravaAuthorizationScopeTests: XCTestCase {
    private final class Creds: @unchecked Sendable {
        var value: WatchStravaCredentials?
        var store: WatchStravaCredentialStore {
            .init(load: { self.value }, save: { self.value = $0 }, clear: { self.value = nil })
        }
    }
    private final class HTTP: StravaHTTPTransport, @unchecked Sendable {
        var requests: [(method: String, path: String, authorization: String)] = []
        var respond: ((URLRequest) throws -> (Int, String))!
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append((request.httpMethod ?? "GET", request.url!.path,
                             request.value(forHTTPHeaderField: "Authorization") ?? ""))
            let (status, body) = try respond(request)
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                                    httpVersion: nil, headerFields: nil)!)
        }
        var posts: Int { requests.filter { $0.method == "POST" && $0.path == "/api/v3/uploads" }.count }
    }
    private func credentials(_ id: Int, expires: Double = 2_000_000_000) -> WatchStravaCredentials {
        .init(clientId: "synthetic-client", clientSecret: "synthetic-secret",
              accessToken: "synthetic-token-\(id)", refreshToken: "synthetic-refresh-\(id)",
              expiresAtUnix: expires, grantedScope: "activity:write,activity:read_all", athleteID: id,
              allowHealthKitOverlapSuppression: false)
    }
    private func workout(_ offset: Double = 0) -> StravaCanonicalWorkout {
        let start = 1_780_000_000 + offset
        return StravaCanonicalWorkout(canonicalID: StravaCanonicalWorkout.canonicalRunID(for: UUID()),
            source: .phoneGPSRun, sport: .run, title: "Synthetic only", notes: nil,
            startedAtUnix: start, endedAtUnix: start + 600, movingSeconds: 600, distanceMeters: 1_200,
            totalCalories: nil, isIndoor: false, savedToHealthKit: false,
            samples: [StravaWorkoutSample(unix: start, latitude: 20, longitude: 70,
                                          horizontalAccuracyMeters: 5, distanceMeters: 0),
                      StravaWorkoutSample(unix: start + 600, latitude: 20.001, longitude: 70.001,
                                          horizontalAccuracyMeters: 5, distanceMeters: 1_200)],
            segments: [], summaryAvgHeartRateBPM: nil, summaryMaxHeartRateBPM: nil,
            summaryHeartRateSampleCount: nil)
    }
    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("strap-synthetic-scope-\(UUID())", isDirectory: true)
    }
    private func queue(_ files: WatchRunFiles, _ store: Creds, _ http: HTTP,
                       now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_790_000_000) },
                       overlap: ((StravaCanonicalWorkout) async -> Bool)? = nil) -> WatchStravaUploadQueue {
        WatchStravaUploadQueue(files: files, credentialStore: store.store, transport: http,
            nowProvider: now, pollIntervalSeconds: 0, maxPollAttempts: 1, healthOverlapCheck: overlap)
    }
    private func pendingFile(_ files: WatchRunFiles, _ workout: StravaCanonicalWorkout) -> URL {
        files.root.appendingPathComponent("strava_jobs/\(workout.canonicalID).json")
    }
    private func receipt(_ workout: StravaCanonicalWorkout, athlete: Int?, activity: Int? = 8000) -> StravaUploadedReceipt {
        .init(canonicalID: workout.canonicalID, externalID: workout.externalID, activityID: activity,
              uploadID: 7000, source: workout.source, sport: workout.sport,
              startedAtUnix: workout.startedAtUnix, endedAtUnix: workout.endedAtUnix,
              distanceMeters: workout.distanceMeters, uploadedAtUnix: 1_790_000_000,
              revision: 1, athleteID: athlete)
    }
    private func expectFailure(_ state: WatchStravaUploadState, file: StaticString = #filePath, line: UInt = #line) {
        guard case .failed = state else { return XCTFail("Expected truthful unresolved/failure, got \(state)", file: file, line: line) }
    }

    func testSwitchDuringPostRetainsOriginalMarkerAndReconcilesOnlyOriginalAccount() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), b = credentials(202), w = workout()
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        let queued = pendingFile(files, w)
        http.respond = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            try q.replaceAuthorization(b)
            return (201, #"{"id":7001,"activity_id":8001}"#)
        }
        let first = await q.flush(credentials: a); expectFailure(first)
        XCTAssertEqual(http.posts, 1); XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(auth.value, b); XCTAssertTrue(FileManager.default.fileExists(atPath: queued.path))
        XCTAssertNil(try q.uploadedReceipts()[w.canonicalID]); XCTAssertFalse(q.uploadedIDs().contains(w.canonicalID))
        let archived = dir.appendingPathComponent("strava_athletes/101/strava_inflight.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archived.path))
        try q.replaceAuthorization(a)
        http.respond = { request in
            XCTAssertEqual(request.url?.path, "/api/v3/athlete/activities")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token-101")
            return (200, #"[{"id":8001,"external_id":"\#(w.externalID)"}]"#)
        }
        let result = await q.flush(credentials: a); XCTAssertEqual(result, .uploaded)
        XCTAssertEqual(http.posts, 1); XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.athleteID, 101)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queued.path))
        try q.replaceAuthorization(b); XCTAssertNil(try q.uploadedReceipts()[w.canonicalID])
    }

    func testOldRefreshCannotReplaceNewCredentialOrSendWorkout() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101, expires: 1_789_999_999), b = credentials(202), w = workout()
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        http.respond = { request in
            XCTAssertEqual(request.url?.path, "/oauth/token")
            try q.replaceAuthorization(b)
            return (200, #"{"access_token":"synthetic-refreshed-A","refresh_token":"synthetic-new-A","expires_at":2000000000}"#)
        }
        let result = await q.flush(credentials: a); expectFailure(result)
        XCTAssertEqual(http.posts, 0); XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(auth.value, b); XCTAssertNil(try q.uploadedReceipts()[w.canonicalID])
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile(files, w).path))
    }

    func testRevokeDuringOverlapPreventsAnyUpload() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP()
        var a = credentials(101); a.allowHealthKitOverlapSuppression = true
        var q: WatchStravaUploadQueue!
        q = queue(files, auth, http, overlap: { _ in q.revokeLocalAuthorization(); return false })
        try q.replaceAuthorization(a); let w = workout(); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        http.respond = { _ in XCTFail("Revoked upload must never start"); return (500, "{}") }
        let result = await q.flush(credentials: a); expectFailure(result)
        XCTAssertNil(auth.value); XCTAssertEqual(http.requests.count, 0)
        XCTAssertNil(try q.uploadedReceipts()[w.canonicalID]); XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile(files, w).path))
        let stale = await q.flush(credentials: a); expectFailure(stale); XCTAssertEqual(http.requests.count, 0)
    }

    func testAmbiguousConflictNeverCertifiesOrBlindlyResendsAndRequiresExactExternalID() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP()
        var time = Date(timeIntervalSince1970: 1_790_000_000)
        let q = queue(files, auth, http, now: { time }); let a = credentials(101), w = workout()
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        http.respond = { _ in (409, #"{"error":"resource version conflict"}"#) }
        let first = await q.flush(credentials: a); expectFailure(first)
        XCTAssertNil(try q.uploadedReceipts()[w.canonicalID]); XCTAssertEqual(q.pendingJobsCount(), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("strava_inflight.json").path))
        time = time.addingTimeInterval(86_400)
        let sameTime = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: w.startedAtUnix))
        http.respond = { request in
            XCTAssertEqual(request.httpMethod ?? "GET", "GET")
            return (200, #"[{"id":9999,"external_id":"OTHER","start_date":"\#(sameTime)","elapsed_time":600}]"#)
        }
        let other = await q.flush(credentials: a); expectFailure(other)
        XCTAssertEqual(http.posts, 1); XCTAssertNil(try q.uploadedReceipts()[w.canonicalID]); XCTAssertEqual(q.pendingJobsCount(), 1)
        time = time.addingTimeInterval(86_400)
        http.respond = { _ in (200, #"[{"id":8001,"external_id":"\#(w.externalID)"}]"#) }
        let confirmed = await q.flush(credentials: a); XCTAssertEqual(confirmed, .uploaded)
        XCTAssertEqual(http.posts, 1); XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.activityID, 8001)
    }

    func testExternalReceiptMismatchedOrUnknownRetainedUntilKnownMatchingEvidence() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), w = workout(); try q.replaceAuthorization(a)
        XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        XCTAssertFalse(try q.receiveExternalReceipt(receipt(w, athlete: 202), legacyRunID: nil))
        XCTAssertThrowsError(try q.markExternallyUploaded(canonicalID: w.canonicalID, activityID: 8000,
            startedAtUnix: w.startedAtUnix, endedAtUnix: w.endedAtUnix, distanceMeters: w.distanceMeters, athleteID: 202))
        let legacy = receipt(w, athlete: nil)
        XCTAssertFalse(try q.receiveExternalReceipt(legacy, legacyRunID: nil))
        XCTAssertFalse(try q.receiveExternalReceipt(legacy, legacyRunID: nil))
        XCTAssertEqual(q.pendingJobsCount(), 1); XCTAssertNil(try q.uploadedReceipts()[w.canonicalID])
        let folders = try FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("strava_unresolved_receipts"), includingPropertiesForKeys: nil)
        XCTAssertEqual(folders.count, 1); XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: folders[0], includingPropertiesForKeys: nil).count, 2)
        http.respond = { _ in XCTFail("Unknown external receipt must hold the exact automatic retry"); return (500, "{}") }
        let hold = await q.flush(credentials: a); expectFailure(hold); XCTAssertEqual(http.requests.count, 0)
        let known = receipt(w, athlete: 101)
        XCTAssertTrue(try q.receiveExternalReceipt(known, legacyRunID: nil))
        XCTAssertTrue(try q.receiveExternalReceipt(known, legacyRunID: nil))
        XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.athleteID, 101)
        XCTAssertEqual(q.pendingJobsCount(), 0); XCTAssertEqual(http.posts, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingFile(files, w).path))
        XCTAssertThrowsError(try q.receiveExternalReceipt(receipt(w, athlete: 101, activity: 8999), legacyRunID: nil))
        XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.activityID, 8000)
    }

    func testRetainedReceiptReconcilesOnMatchingAccountReactivationWithoutPost() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), b = credentials(202), w = workout()
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 202))
        XCTAssertFalse(try q.receiveExternalReceipt(receipt(w, athlete: 202), legacyRunID: nil))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile(files, w).path))
        try q.replaceAuthorization(b)
        http.respond = { _ in XCTFail("Positive retained same-account receipt must prevent any POST"); return (500, "{}") }
        _ = await q.flush(credentials: b)
        XCTAssertEqual(http.requests.count, 0); XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.athleteID, 202)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingFile(files, w).path))
        try q.replaceAuthorization(a); XCTAssertNil(try q.uploadedReceipts()[w.canonicalID])
    }

    func testAutomaticPreferencePausesAutoButKeepsExplicitManualThenResumes() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        var a = credentials(101); a.autoUploadPhoneWorkouts = false
        try q.replaceAuthorization(a); let auto = workout(), manual = workout(10_000)
        XCTAssertTrue(try q.enqueue(auto, ownerAthleteID: 101, automaticallyQueued: true))
        XCTAssertTrue(try q.enqueue(manual, ownerAthleteID: 101, automaticallyQueued: false))
        http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7001}"#) : (200, #"{"id":7001,"activity_id":8001}"#) }
        _ = await q.flush(credentials: a)
        XCTAssertEqual(http.posts, 1); XCTAssertNil(try q.uploadedReceipts()[auto.canonicalID])
        XCTAssertNotNil(try q.uploadedReceipts()[manual.canonicalID]); XCTAssertEqual(q.pendingJobsCount(), 1)
        a.autoUploadPhoneWorkouts = true; try q.replaceAuthorization(a)
        http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7002}"#) : (200, #"{"id":7002,"activity_id":8002}"#) }
        let final = await q.flush(credentials: a); XCTAssertEqual(final, .uploaded)
        XCTAssertEqual(http.posts, 2); XCTAssertNotNil(try q.uploadedReceipts()[auto.canonicalID]); XCTAssertEqual(q.pendingJobsCount(), 0)
    }

    func testDisableDuringPostPreservesOriginalUnresolvedAndReenableDoesNotResend() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), w = workout(); var disabled = a; disabled.autoUploadPhoneWorkouts = false
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101, automaticallyQueued: true))
        http.respond = { _ in try q.replaceAuthorization(disabled); return (201, #"{"id":7001}"#) }
        let first = await q.flush(credentials: a); expectFailure(first)
        XCTAssertEqual(http.requests.count, 1); XCTAssertEqual(http.posts, 1)
        _ = await q.flush(credentials: disabled); XCTAssertEqual(http.requests.count, 1); XCTAssertEqual(q.pendingJobsCount(), 1)
        try q.replaceAuthorization(a)
        http.respond = { _ in (200, #"[{"id":8001,"external_id":"\#(w.externalID)"}]"#) }
        let final = await q.flush(credentials: a); XCTAssertEqual(final, .uploaded)
        XCTAssertEqual(http.posts, 1); XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.activityID, 8001)
    }

    func testCorruptReceiptLedgerDoesNotCreateFalseIDOrDeleteRawOutbox() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), w = workout(); try q.replaceAuthorization(a)
        XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        let broken = Data("corrupt synthetic receipt ledger".utf8), ledger = dir.appendingPathComponent("strava_receipts.json")
        try broken.write(to: ledger)
        XCTAssertThrowsError(try q.receiveExternalReceipt(receipt(w, athlete: 101), legacyRunID: nil))
        XCTAssertEqual(try Data(contentsOf: ledger), broken); XCTAssertFalse(q.uploadedIDs().contains(w.canonicalID))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile(files, w).path)); XCTAssertEqual(http.requests.count, 0)
    }

    func testMismatchedUploadConfirmationCannotCertifyReceiptOrRemoveOutbox() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), w = workout(); try q.replaceAuthorization(a)
        XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7001}"#) : (200, #"{"id":7002,"activity_id":8001}"#) }
        let result = await q.flush(credentials: a); expectFailure(result)
        XCTAssertEqual(http.posts, 1); XCTAssertNil(try q.uploadedReceipts()[w.canonicalID]); XCTAssertEqual(q.pendingJobsCount(), 1)
    }
}


extension StravaAuthorizationScopeTests {
    func testReviewLegacyWatchQueueOwnerAtEnqueue() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        var a = credentials(101), b = credentials(202)
        a.allowHealthKitOverlapSuppression = false; b.allowHealthKitOverlapSuppression = false
        try q.replaceAuthorization(a)
        var run = WatchRun(at: Date(timeIntervalSince1970: 1_780_000_000))
        run.phase = .finished; run.endedAt = Date(timeIntervalSince1970: 1_780_000_600); run.accumulated = 600; run.distance = 1_000
        run.segments = [[WatchFix(latitude:20, longitude:70, date:run.startedAt, accuracy:5),
                         WatchFix(latitude:20.01, longitude:70.01, date:run.endedAt!, accuracy:5)]]
        try q.enqueue(run)
        try q.replaceAuthorization(b)
        http.respond = { request in
            if request.httpMethod == "POST" { return (200, #"{"id":7000}"#) }
            return (200, #"{"id":7000,"activity_id":8000}"#)
        }
        let result = await q.flush(credentials: b)
        XCTAssertEqual(http.posts,0,"A-owned Watch run must never POST to B without explicit transfer")
        let raw = dir.appendingPathComponent("strava_queue/\(run.id.uuidString).json")
        XCTAssertEqual(try files.read(WatchRun.self, at: raw).id, run.id)
        try q.replaceAuthorization(a)
        let original = await q.flush(credentials: a)
        XCTAssertEqual(original, .uploaded); XCTAssertEqual(http.posts, 1)
        XCTAssertEqual(try q.uploadedReceipts()[StravaCanonicalWorkout.canonicalRunID(for: run.id)]?.athleteID, 101)
        XCTAssertFalse(FileManager.default.fileExists(atPath: raw.path))
    }

    func testReviewIncomingReceiptExactIdentity() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), w = workout()
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID:101))
        let inconsistent = StravaUploadedReceipt(canonicalID:w.canonicalID, externalID:"strap:wrong-external-id",
            activityID:8000, uploadID:7000, source:w.source, sport:w.sport, startedAtUnix:w.startedAtUnix,
            endedAtUnix:w.endedAtUnix,distanceMeters:w.distanceMeters,uploadedAtUnix:1_790_000_000,revision:1,athleteID:101)
        let applied = try q.receiveExternalReceipt(inconsistent, legacyRunID:nil)
        let retained = FileManager.default.fileExists(atPath:pendingFile(files,w).path)
        XCTAssertFalse(applied); XCTAssertTrue(retained)
    }

    func testReviewWrongLegacyAliasCannotRetireOtherWorkout() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root:dir), auth = Creds(), http = HTTP(), q = queue(files,auth,http)
        let a = credentials(101), w = workout()
        try q.replaceAuthorization(a)
        var run = WatchRun(at:Date(timeIntervalSince1970:1_775_000_000))
        run.phase = .finished; run.endedAt = Date(timeIntervalSince1970:1_775_000_600); run.accumulated = 600; run.distance = 1_000
        try q.enqueue(run)
        let outbox = dir.appendingPathComponent("strava_queue/\(run.id.uuidString).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath:outbox.path))
        let result = try q.receiveExternalReceipt(receipt(w, athlete:101),legacyRunID:run.id.uuidString)
        let retained = FileManager.default.fileExists(atPath:outbox.path)
        XCTAssertFalse(result)
        XCTAssertNil(try q.uploadedReceipts()[w.canonicalID])
        XCTAssertTrue(retained,"Receipt for different canonical ID must not delete local workout via alias")
    }
}

extension StravaAuthorizationScopeTests {
    func testLegacyOwnerlessWatchRunRemainsUnclaimedAfterRevokeAndRelaunch() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), b = credentials(202); try q.replaceAuthorization(a); q.revokeLocalAuthorization()
        var run = WatchRun(at: Date(timeIntervalSince1970: 1_780_000_000))
        run.phase = .finished; run.endedAt = Date(timeIntervalSince1970: 1_780_000_600); run.accumulated = 600; run.distance = 1000
        run.segments = [[WatchFix(latitude: 20, longitude: 70, date: run.startedAt, accuracy: 5),
                         WatchFix(latitude: 20.01, longitude: 70.01, date: run.endedAt!, accuracy: 5)]]
        try q.enqueue(run)
        let first = dir.appendingPathComponent("strava_queue/\(run.id.uuidString).json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: first)) as? [String: Any])
        XCTAssertNil(json["stravaOwnerAthleteID"])
        var old = WatchRun(at: Date(timeIntervalSince1970: 1_779_980_000))
        old.phase = .finished; old.endedAt = old.startedAt.addingTimeInterval(600); old.accumulated = 600; old.distance = 1000
        let oldURL = dir.appendingPathComponent("strava_queue/\(old.id.uuidString).json")
        try files.write(old, to: oldURL)
        let relaunched = queue(files, auth, http); try relaunched.replaceAuthorization(b)
        http.respond = { _ in XCTFail("Unowned automatic Watch run cannot bind to new token"); return (500, "{}") }
        let result = await relaunched.flush(credentials: b); XCTAssertEqual(result, .queued(pendingCount: 2))
        XCTAssertEqual(http.requests.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: oldURL.path))
        try relaunched.replaceAuthorization(a); _ = await relaunched.flush(credentials: a)
        XCTAssertEqual(http.requests.count, 0)
    }

    func testInterruptedCurrentArchivePreservesAcceptedAndInflightWithoutAnotherPost() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), b = credentials(202), w = workout()
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7000}"#) : (200, #"{"id":7000,"status":"Still processing"}"#) }
        _ = await q.flush(credentials: a); XCTAssertEqual(http.posts, 1)
        let fm = FileManager.default, archive = dir.appendingPathComponent("strava_athletes/101", isDirectory: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        var preserved: [URL: Data] = [:]
        for file in ["strava_uploaded.json", "strava_receipts.json", "strava_accepted.json", "strava_inflight.json", "strava_backoff.json", "strava_rate_limit.json"] {
            let src = dir.appendingPathComponent(file), dst = archive.appendingPathComponent(file)
            if fm.fileExists(atPath: src.path) { try fm.moveItem(at: src, to: dst); preserved[dst] = try Data(contentsOf: dst) }
        }
        XCTAssertNotNil(preserved[archive.appendingPathComponent("strava_inflight.json")])
        XCTAssertNotNil(preserved[archive.appendingPathComponent("strava_accepted.json")])
        let marker = dir.appendingPathComponent("strava_account.json"), oldMarker = try Data(contentsOf: marker)
        let relaunched = queue(files, auth, http, now: { Date(timeIntervalSince1970: 1_795_000_000) })
        XCTAssertThrowsError(try relaunched.replaceAuthorization(b))
        XCTAssertThrowsError(try relaunched.replaceAuthorization(a))
        let held = await relaunched.flush(credentials: a); expectFailure(held)
        // Even a fresh process must discover the on-disk inconsistency, not
        // rely solely on the in-memory invalidation from the refused switch.
        let fresh = queue(files, auth, http, now: { Date(timeIntervalSince1970: 1_795_000_000) })
        let heldAgain = await fresh.flush(credentials: a); expectFailure(heldAgain)
        XCTAssertThrowsError(try fresh.replaceAuthorization(b))
        for (url, bytes) in preserved { XCTAssertEqual(try Data(contentsOf: url), bytes) }
        XCTAssertEqual(try Data(contentsOf: marker), oldMarker)
        XCTAssertEqual(http.posts, 1); XCTAssertTrue(fm.fileExists(atPath: pendingFile(files, w).path))
    }

    func testContradictoryExplicitExternalIDOnCorrectAcceptedUploadIDCannotRetire() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP()
        var time = Date(timeIntervalSince1970: 1_790_000_000)
        let q = queue(files, auth, http, now: { time }), a = credentials(101), w = workout()
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7001}"#) : (200, #"{"id":7001,"activity_id":8001,"external_id":"strap:other"}"#) }
        let bad = await q.flush(credentials: a); expectFailure(bad)
        XCTAssertNil(try q.uploadedReceipts()[w.canonicalID]); XCTAssertEqual(http.posts, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile(files, w).path))
        time = time.addingTimeInterval(86_400)
        http.respond = { _ in (200, #"{"id":7001,"activity_id":8001,"external_id":"\#(w.externalID)"}"#) }
        let good = await q.flush(credentials: a); XCTAssertEqual(good, .uploaded)
        XCTAssertEqual(http.posts, 1); XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.activityID, 8001)
    }

    func testDisabledAutomaticOnlyDoesNotRefreshEvenExpiredToken() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        var a = credentials(101, expires: 1_789_999_999); a.autoUploadPhoneWorkouts = false
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(workout(), ownerAthleteID: 101, automaticallyQueued: true))
        http.respond = { _ in XCTFail("Disabled only queue needs no network"); return (500, "{}") }
        let held = await q.flush(credentials: a); XCTAssertEqual(held, .queued(pendingCount: 1)); XCTAssertEqual(http.requests.count, 0)
    }
}

extension StravaAuthorizationScopeTests {
    private var scopeLedgerNames: [String] {
        ["strava_uploaded.json", "strava_receipts.json", "strava_accepted.json", "strava_inflight.json", "strava_backoff.json", "strava_rate_limit.json"]
    }

    func testDurableSwitchIntentHoldsBeforeMovePartialAndAfterMarkerAndCorruption() async throws {
        struct StagedIntent: Codable {
            let fromAthleteID: Int?
            let toAthleteID: Int
            let previousActive: [String: String]
            let targetArchived: [String: String]
        }
        for phase in 0..<4 {
            let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
            let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
            let a = credentials(101), b = credentials(202), w = workout()
            try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
            http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7000}"#) : (200, #"{"id":7000,"status":"Still processing"}"#) }
            _ = await q.flush(credentials: a); XCTAssertEqual(http.posts, 1)
            let fm = FileManager.default, archive = dir.appendingPathComponent("strava_athletes/101", isDirectory: true)
            try fm.createDirectory(at: archive, withIntermediateDirectories: true)
            let pending = dir.appendingPathComponent("strava_account_switch_pending.json")
            var prior: [String: String] = [:]
            for name in scopeLedgerNames {
                let active = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: active.path) { prior[name] = StravaDigest.sha256Hex(try Data(contentsOf: active)) }
            }
            XCTAssertNotNil(prior["strava_accepted.json"]); XCTAssertNotNil(prior["strava_inflight.json"])
            try files.write(StagedIntent(fromAthleteID: 101, toAthleteID: 202, previousActive: prior, targetArchived: [:]), to: pending)
            if phase == 1 {
                let name = "strava_accepted.json"
                try fm.moveItem(at: dir.appendingPathComponent(name), to: archive.appendingPathComponent(name))
            } else if phase == 2 {
                for name in prior.keys { try fm.moveItem(at: dir.appendingPathComponent(name), to: archive.appendingPathComponent(name)) }
                try files.write(WatchStravaUploadQueue.AccountMarker(athleteID: 202), to: dir.appendingPathComponent("strava_account.json"))
                auth.value = b
            } else if phase == 3 {
                try Data("corrupt synthetic intent".utf8).write(to: pending)
            }
            let markerBytes = try Data(contentsOf: pending)
            var preserved: [URL: Data] = [:]
            for folder in [dir, archive] {
                for name in scopeLedgerNames + ["strava_account.json"] {
                    let url = folder.appendingPathComponent(name)
                    if fm.fileExists(atPath: url.path) { preserved[url] = try Data(contentsOf: url) }
                }
            }
            let fresh = queue(files, auth, http, now: { Date(timeIntervalSince1970: 1_795_000_000) })
            let pre = await fresh.flush(credentials: phase == 2 ? b : a); expectFailure(pre)
            XCTAssertTrue(fresh.hasUnreconciledUploads()); XCTAssertThrowsError(try fresh.replaceAuthorization(a)); XCTAssertThrowsError(try fresh.replaceAuthorization(b))
            XCTAssertEqual(http.posts, 1); XCTAssertEqual(try Data(contentsOf: pending), markerBytes)
            for (url, bytes) in preserved { XCTAssertEqual(try Data(contentsOf: url), bytes) }
            XCTAssertTrue(fm.fileExists(atPath: pendingFile(files, w).path))
        }
    }

    func testSuccessfulDurableSwitchRetiresIntentAfterExactAccountLedgerRestore() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), b = credentials(202), w = workout()
        try q.replaceAuthorization(a); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101))
        http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7000}"#) : (200, #"{"id":7000,"status":"Still processing"}"#) }
        _ = await q.flush(credentials: a); XCTAssertEqual(http.posts, 1)
        let fm = FileManager.default, pending = dir.appendingPathComponent("strava_account_switch_pending.json"), archive = dir.appendingPathComponent("strava_athletes/101", isDirectory: true)
        var prior: [String: Data] = [:]
        for name in scopeLedgerNames {
            let url = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { prior[name] = try Data(contentsOf: url) }
        }
        try q.replaceAuthorization(b); XCTAssertFalse(fm.fileExists(atPath: pending.path))
        for (name, bytes) in prior {
            XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(name)), bytes)
            XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent(name).path))
        }
        try q.replaceAuthorization(a); XCTAssertFalse(fm.fileExists(atPath: pending.path))
        for (name, bytes) in prior {
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(name)), bytes)
            XCTAssertFalse(fm.fileExists(atPath: archive.appendingPathComponent(name).path))
        }
        XCTAssertEqual(http.posts, 1); XCTAssertEqual(auth.value, a)
    }

    func testUnknownLedgerMigrationDoesNotAssignOldAttemptAndOnlyHoldsItsExactID() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        var unknown = credentials(101); unknown.athleteID = nil
        let b = credentials(202), c = credentials(303), old = workout(), unrelated = workout(10_000)
        try q.replaceAuthorization(unknown)
        XCTAssertTrue(try q.enqueue(old, automaticallyQueued: false))
        http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7000}"#) : (200, #"{"id":7000,"status":"Still processing"}"#) }
        _ = await q.flush(credentials: unknown); XCTAssertEqual(http.posts, 1)
        let fm = FileManager.default, archive = dir.appendingPathComponent("strava_athletes/unassociated", isDirectory: true)
        var prior: [String: Data] = [:]
        for name in scopeLedgerNames {
            let url = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { prior[name] = try Data(contentsOf: url) }
        }
        XCTAssertNotNil(prior["strava_inflight.json"]); XCTAssertNotNil(prior["strava_accepted.json"])
        try q.replaceAuthorization(b); XCTAssertNil(try q.uploadedReceipts()[old.canonicalID])
        for (name, bytes) in prior { XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(name)), bytes) }
        XCTAssertTrue(try q.enqueue(unrelated, ownerAthleteID: 202, automaticallyQueued: false))
        http.respond = { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token-202")
            return req.httpMethod == "POST" ? (201, #"{"id":7001}"#) : (200, #"{"id":7001,"activity_id":8001}"#)
        }
        _ = await q.flush(credentials: b)
        XCTAssertEqual(http.posts, 2); XCTAssertNil(try q.uploadedReceipts()[old.canonicalID])
        XCTAssertEqual(try q.uploadedReceipts()[unrelated.canonicalID]?.athleteID, 202)
        XCTAssertTrue(fm.fileExists(atPath: pendingFile(files, old).path))
        try q.replaceAuthorization(c); _ = await q.flush(credentials: c)
        try q.replaceAuthorization(b); _ = await q.flush(credentials: b)
        XCTAssertEqual(http.posts, 2)
        for (name, bytes) in prior { XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(name)), bytes) }
    }

    func testMalformedUnassociatedEvidenceCannotBeAdoptedOrTriggerNetwork() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let b = credentials(202), malformed = Data("not-json synthetic accepted ledger".utf8)
        let url = dir.appendingPathComponent("strava_accepted.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try malformed.write(to: url); XCTAssertThrowsError(try q.replaceAuthorization(b))
        XCTAssertEqual(try Data(contentsOf: url), malformed); XCTAssertNil(auth.value)
        try FileManager.default.removeItem(at: url)
        try q.replaceAuthorization(b); XCTAssertTrue(try q.enqueue(workout(), ownerAthleteID: 202, automaticallyQueued: false))
        let archive = dir.appendingPathComponent("strava_athletes/unassociated", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let archived = archive.appendingPathComponent("strava_accepted.json")
        try malformed.write(to: archived)
        http.respond = { _ in XCTFail("Malformed legacy evidence cannot be treated as empty"); return (500, "{}") }
        let result = await q.flush(credentials: b); expectFailure(result)
        XCTAssertEqual(http.requests.count, 0); XCTAssertEqual(try Data(contentsOf: archived), malformed)
    }
}

#if canImport(Strap) || STRAVA_PORTABLE_MANAGER
extension StravaAuthorizationScopeTests {
    private final class AsyncHTTP: StravaHTTPTransport, @unchecked Sendable {
        var paths: [String] = []
        var respond: ((URLRequest) async throws -> (Int, String))!
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            paths.append(request.url!.path)
            let (status, body) = try await respond(request)
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
    private final class ManagerSlot: @unchecked Sendable {
        var manager: StravaDirectSyncManager!
    }

    func testPhoneManagerOverlapAwaitCannotAdmitOldIntentToNewAccount() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let auth = Creds(), http = AsyncHTTP(), slot = ManagerSlot()
        var a = credentials(101); a.allowHealthKitOverlapSuppression = true
        let b = credentials(202)
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: http, loadCredentials: false, credentialStore: auth.store,
                externalHealthOverlapProvider: { _ in
                    do { try await slot.manager.updateCredentials(b) }
                    catch { XCTFail("Synthetic account change failed") }
                    return false
                })
        }
        slot.manager = manager
        try await manager.updateCredentials(a)
        http.respond = { _ in XCTFail("Old overlap admission must not make a request"); return (500, "{}") }
        let start = 1_780_000_000.0
        let run = GPSRunRecord(id: UUID(), startedAt: Date(timeIntervalSince1970: start),
            endedAt: Date(timeIntervalSince1970: start + 600), movingSeconds: 600, distanceMeters: 1200, splitSeconds: [],
            route: [GPSRunPoint(latitude: 20, longitude: 70, unix: start, accuracyMeters: 5),
                    GPSRunPoint(latitude: 20.01, longitude: 70.01, unix: start + 600, accuracyMeters: 5)])
        let admitted = await manager.enqueueIfPermitted(gpsRun: run)
        XCTAssertFalse(admitted); XCTAssertEqual(http.paths.count, 0); XCTAssertEqual(auth.value, b)
        let count = await manager.pendingCount; XCTAssertEqual(count, 0)
        let uploaded = await manager.uploadedCount; XCTAssertEqual(uploaded, 0)
    }

    func testPhoneManagerStaleOAuthCannotReplaceNewAuthorization() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let auth = Creds(), http = AsyncHTTP(), a = credentials(101), b = credentials(202)
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: http, loadCredentials: false, credentialStore: auth.store)
        }
        try await manager.updateCredentials(a)
        http.respond = { req in
            XCTAssertEqual(req.url?.path, "/oauth/token")
            try await manager.updateCredentials(b)
            return (200, #"{"access_token":"old-returned","refresh_token":"old-refresh","expires_at":2000000000,"athlete":{"id":101}}"#)
        }
        let callback = URL(string: "strap-strava://localhost/oauth/callback?code=synthetic&scope=activity:write&state=scope-test")!
        do {
            _ = try await manager.handleOAuthCallback(callback, expectedState: "scope-test", codeVerifier: String(repeating: "a", count: 64),
                clientId: "synthetic-client", clientSecret: "synthetic-secret")
            XCTFail("Old response may not authorize previous athlete")
        } catch let error as StravaOAuthError { XCTAssertEqual(error, .stateMismatch) }
        XCTAssertEqual(auth.value, b); XCTAssertEqual(http.paths, ["/oauth/token"])
        let current = await manager.credentials; XCTAssertEqual(current, b)
    }

    func testPhoneManagerRevocationNeverClearsNewAuthorizationOnCompletion() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let auth = Creds(), http = AsyncHTTP(), a = credentials(101), b = credentials(202)
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: http, loadCredentials: false, credentialStore: auth.store)
        }
        try await manager.updateCredentials(a)
        http.respond = { req in
            XCTAssertEqual(req.url?.path, "/oauth/deauthorize")
            XCTAssertNil(auth.value, "Local revoke must precede external await")
            try await manager.updateCredentials(b)
            return (200, "{}")
        }
        await manager.revokeAuthorization()
        XCTAssertEqual(auth.value, b); XCTAssertEqual(http.paths, ["/oauth/deauthorize"])
        let current = await manager.credentials; XCTAssertEqual(current, b)
    }

    func testPhoneManagerLegacyScopeBlocksUploadButKeepsRevocationVisible() async throws {
        for scope in [nil, "  ", "activity:read_all"] as [String?] {
            let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
            let auth = Creds(), http = HTTP()
            var legacy = credentials(101, expires: 1)
            legacy.grantedScope = scope
            auth.value = legacy
            let manager = await MainActor.run {
                StravaDirectSyncManager(storageRoot: dir, transport: http, credentialStore: auth.store)
            }

            let loaded = await manager.credentials
            let canRevoke = await manager.canRevokeAuthorization
            XCTAssertEqual(loaded, legacy)
            XCTAssertFalse(loaded?.isConfigured ?? true)
            XCTAssertTrue(canRevoke, "Stored credentials must be revocable without write scope")

            let added = try await manager.enqueueManually(workout())
            XCTAssertTrue(added)
            http.respond = { _ in
                XCTFail("Missing write scope must prevent refresh, upload and overlap lookup")
                return (500, "{}")
            }
            await manager.flushIfAuthorized()
            XCTAssertTrue(http.requests.isEmpty)
            let queuedCount = await manager.pendingCount
            let queuedState = await manager.state
            XCTAssertEqual(queuedCount, 1)
            XCTAssertEqual(queuedState, .queued(pendingCount: 1))

            http.respond = { request in
                XCTAssertEqual(request.url?.path, "/oauth/deauthorize")
                XCTAssertNil(auth.value, "Local revocation must precede the external await")
                return (200, "{}")
            }
            await manager.revokeAuthorization()
            XCTAssertNil(auth.value)
            XCTAssertEqual(http.requests.map(\.path), ["/oauth/deauthorize"])
            let after = await manager.credentials
            let revokeVisibleAfterClear = await manager.canRevokeAuthorization
            let retainedCount = await manager.pendingCount
            XCTAssertNil(after)
            XCTAssertFalse(revokeVisibleAfterClear)
            XCTAssertEqual(retainedCount, 1)
        }
    }

    func testPhoneManagerRevocationVisibilityForAbsentAndWriteCredentials() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let auth = Creds(), http = HTTP()
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: http, credentialStore: auth.store)
        }
        let absent = await manager.canRevokeAuthorization
        XCTAssertFalse(absent)
        try await manager.updateCredentials(credentials(101))
        let current = await manager.credentials
        let present = await manager.canRevokeAuthorization
        XCTAssertTrue(current?.isConfigured == true)
        XCTAssertTrue(present)
        XCTAssertTrue(http.requests.isEmpty)
    }

    func testPhoneManagerInterruptedSwitchBlocksOAuthAndExternalRevocationButClearsLocal() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let auth = Creds(), http = AsyncHTTP(), a = credentials(101)
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: http, loadCredentials: false, credentialStore: auth.store)
        }
        try await manager.updateCredentials(a)
        let marker = dir.appendingPathComponent("strava_account_switch_pending.json"), original = Data("synthetic broken intent".utf8)
        try original.write(to: marker)
        http.respond = { _ in XCTFail("Interrupted account storage may not make an external request"); return (500, "{}") }
        let callback = URL(string: "strap-strava://localhost/oauth/callback?code=synthetic&scope=activity:write&state=scope-test")!
        do {
            _ = try await manager.handleOAuthCallback(callback, expectedState: "scope-test", codeVerifier: String(repeating: "a", count: 64),
                clientId: "synthetic-client", clientSecret: "synthetic-secret")
            XCTFail("Interrupted account transition must hold OAuth")
        } catch {}
        await manager.revokeAuthorization()
        XCTAssertNil(auth.value); XCTAssertEqual(http.paths.count, 0); XCTAssertEqual(try Data(contentsOf: marker), original)
        let current = await manager.credentials; XCTAssertNil(current)
    }
}
#endif

extension StravaAuthorizationScopeTests {
    func testExistingExplicitReassociationRequiresCurrentKnownAccount() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), b = credentials(202), w = workout()
        try q.replaceAuthorization(a)
        XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101, automaticallyQueued: true))
        try q.replaceAuthorization(b)
        _ = await q.flush(credentials: b); XCTAssertEqual(http.requests.count, 0)
        XCTAssertThrowsError(try q.authorizeQueuedJob(canonicalID: w.canonicalID, forAthleteID: 101))
        XCTAssertTrue(try q.authorizeQueuedJob(canonicalID: w.canonicalID, forAthleteID: 202))
        http.respond = { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token-202")
            return req.httpMethod == "POST" ? (201, #"{"id":7001}"#) : (200, #"{"id":7001,"activity_id":8001}"#)
        }
        let result = await q.flush(credentials: b); XCTAssertEqual(result, .uploaded)
        XCTAssertEqual(http.posts, 1); XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.athleteID, 202)
    }

    func testKnownOwnerCannotBeBorrowedByUnidentifiedCredential() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let files = WatchRunFiles(root: dir), auth = Creds(), http = HTTP(), q = queue(files, auth, http)
        let a = credentials(101), w = workout()
        var unknown = credentials(202); unknown.athleteID = nil
        try q.replaceAuthorization(unknown); XCTAssertTrue(try q.enqueue(w, ownerAthleteID: 101, automaticallyQueued: true))
        http.respond = { _ in XCTFail("Unknown athlete may not borrow known owner"); return (500, "{}") }
        _ = await q.flush(credentials: unknown); XCTAssertEqual(http.requests.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile(files, w).path))
        try q.replaceAuthorization(a)
        http.respond = { req in req.httpMethod == "POST" ? (201, #"{"id":7001}"#) : (200, #"{"id":7001,"activity_id":8001}"#) }
        let final = await q.flush(credentials: a); XCTAssertEqual(final, .uploaded)
        XCTAssertEqual(http.posts, 1); XCTAssertEqual(try q.uploadedReceipts()[w.canonicalID]?.athleteID, 101)
    }
}


extension StravaAuthorizationScopeTests {
    func testWriteScopeRequiresExplicitActivityWriteGrant() {
        let base = WatchStravaCredentials(
            clientId: "synthetic-client",
            clientSecret: "",
            accessToken: "synthetic-token",
            refreshToken: "",
            expiresAtUnix: 2_000_000_000,
            grantedScope: nil
        )
        XCTAssertFalse(base.hasWriteScope)
        XCTAssertFalse(base.isConfigured)

        var empty = base
        empty.grantedScope = "  "
        XCTAssertFalse(empty.hasWriteScope)

        var readOnly = base
        readOnly.grantedScope = "activity:read_all"
        XCTAssertFalse(readOnly.hasWriteScope)

        var write = base
        write.grantedScope = "activity:write"
        XCTAssertTrue(write.hasWriteScope)
        XCTAssertTrue(write.isConfigured)

        var mixed = base
        mixed.grantedScope = "activity:read_all, activity:write"
        XCTAssertTrue(mixed.hasWriteScope)
    }
}
