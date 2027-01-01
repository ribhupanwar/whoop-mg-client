import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
#if canImport(Strap)
@testable import Strap
#endif

final class StravaRevocationDurabilityTests: XCTestCase {
    private final class Store: @unchecked Sendable {
        var value: WatchStravaCredentials?
        var denyClear = true
        var denySave = false
        var noOpSave = false
        var onSave: (() throws -> Void)?
        var verifyOverride: Bool?
        var store: WatchStravaCredentialStore {
            let verifier: (() -> Bool)? = verifyOverride.map { expected in { self.value = nil; return expected } }
            return .init(load: { self.value }, save: {
                if self.denySave { throw CocoaError(.fileWriteUnknown) }
                if !self.noOpSave { self.value = $0 }
                try self.onSave?()
            }, clear: { if !self.denyClear { self.value = nil } }, verifiedClear: verifier)
        }
    }
    private final class HTTP: StravaHTTPTransport, @unchecked Sendable {
        var paths: [String] = []
        var posts = 0
        var deauthorizationStatus = 503
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let path = request.url!.path
            paths.append(path)
            let status: Int, body: String
            if path == "/oauth/deauthorize" { status = deauthorizationStatus; body = "{}" }
            else if request.httpMethod == "POST" { posts += 1; status = 201; body = #"{"id":7000}"# }
            else { status = 200; body = #"{"id":7000,"activity_id":8000}"# }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
    private var now: Date { Date(timeIntervalSince1970: 1_790_000_000) }
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true) }
    private func credentials(_ id: Int) -> WatchStravaCredentials {
        .init(clientId: "synthetic", clientSecret: "synthetic-secret", accessToken: "synthetic-token-\(id)",
              refreshToken: "synthetic-refresh-\(id)", expiresAtUnix: 2_000_000_000,
              grantedScope: "activity:write,activity:read_all", athleteID: id,
              allowHealthKitOverlapSuppression: false)
    }
    private func queue(_ dir: URL, _ store: Store, _ http: HTTP) -> WatchStravaUploadQueue {
        WatchStravaUploadQueue(files: WatchRunFiles(root: dir), credentialStore: store.store, transport: http,
            nowProvider: { self.now }, pollIntervalSeconds: 0, maxPollAttempts: 1)
    }
    private func workout(_ offset: Double = 0) -> StravaCanonicalWorkout {
        let start = 1_780_000_000+offset
        return StravaCanonicalWorkout(canonicalID: StravaCanonicalWorkout.canonicalRunID(for: UUID()),
            source: .phoneGPSRun, sport: .run, title: "Synthetic", notes: nil, startedAtUnix: start,
            endedAtUnix: start+600, movingSeconds: 600, distanceMeters: 1200, totalCalories: nil, isIndoor: false,
            savedToHealthKit: false, samples: [.init(unix: start, latitude: 20, longitude: 70, horizontalAccuracyMeters: 5),
                .init(unix: start+600, latitude: 20.01, longitude: 70.01, horizontalAccuracyMeters: 5)],
            segments: [], summaryAvgHeartRateBPM: nil, summaryMaxHeartRateBPM: nil, summaryHeartRateSampleCount: nil)
    }
    private func failed(_ state: WatchStravaUploadState, line: UInt = #line) {
        guard case .failed = state else { return XCTFail("Expected fail-closed status, got \(state)", line: line) }
    }

    func testFailedClearMarkerColdRelaunchAndOnlyVerifiedExplicitNewConsentCanRetire() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(), http = HTTP(), a = credentials(101), b = credentials(202), w = workout()
        let old = queue(dir, store, http); try old.replaceAuthorization(a)
        XCTAssertTrue(try old.enqueue(w, ownerAthleteID: 101, automaticallyQueued: true))
        XCTAssertEqual(old.revokeLocalAuthorization(), .durableHold); XCTAssertEqual(store.value, a)
        let marker = dir.appendingPathComponent("strava_authorization_revoked.json")
        let bytes = try Data(contentsOf: marker)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(["version", "revision"]))
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("synthetic-token"))
        let fresh = queue(dir, store, http)
        XCTAssertNil(fresh.authorizedCredentials()); XCTAssertTrue(fresh.requiresExplicitAuthorization())
        let held = await fresh.flush(credentials: a); failed(held); XCTAssertTrue(http.paths.isEmpty)
        XCTAssertThrowsError(try fresh.switchAccount(to: 202))
        XCTAssertThrowsError(try fresh.replaceAuthorization(a, explicitNewAuthorization: false))
        var unknown = b; unknown.athleteID = nil
        XCTAssertThrowsError(try fresh.replaceAuthorization(unknown))
        XCTAssertEqual(try Data(contentsOf: marker), bytes)
        let receipt = StravaUploadedReceipt(canonicalID: w.canonicalID, externalID: w.externalID, activityID: 8000,
            uploadID: 7000, source: w.source, sport: w.sport, startedAtUnix: w.startedAtUnix, endedAtUnix: w.endedAtUnix,
            distanceMeters: w.distanceMeters, uploadedAtUnix: now.timeIntervalSince1970, revision: 1, athleteID: 101)
        XCTAssertFalse(try fresh.receiveExternalReceipt(receipt, legacyRunID: nil))
        XCTAssertNil(try fresh.uploadedReceipts()[w.canonicalID])
        store.denySave = true; XCTAssertThrowsError(try fresh.replaceAuthorization(b))
        XCTAssertEqual(try Data(contentsOf: marker), bytes); XCTAssertNil(fresh.authorizedCredentials())
        store.denySave = false; store.noOpSave = true
        XCTAssertThrowsError(try fresh.replaceAuthorization(b))
        XCTAssertEqual(try Data(contentsOf: marker), bytes); XCTAssertNil(fresh.authorizedCredentials())
        let stillHeld = await fresh.flush(credentials: a); failed(stillHeld); XCTAssertTrue(http.paths.isEmpty)
        store.noOpSave = false
        try fresh.replaceAuthorization(b)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path)); XCTAssertEqual(fresh.authorizedCredentials(), b)
        let new = workout(10_000); XCTAssertTrue(try fresh.enqueue(new, ownerAthleteID: 202, automaticallyQueued: false))
        let result = await fresh.flush(credentials: b); XCTAssertEqual(result, .uploaded); XCTAssertEqual(http.posts, 1)
        XCTAssertNil(try fresh.uploadedReceipts()[w.canonicalID])
        XCTAssertEqual(try fresh.uploadedReceipts()[new.canonicalID]?.athleteID, 202)
    }

    func testVerifiedClearAndExplicitProductionVerificationFailureAreDistinct() throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(), http = HTTP(), q = queue(dir, store, http), a = credentials(101)
        try q.replaceAuthorization(a); store.denyClear = false
        XCTAssertEqual(q.revokeLocalAuthorization(), .verifiedCleared)
        XCTAssertNil(store.value); XCTAssertTrue(q.requiresExplicitAuthorization())
        try q.replaceAuthorization(a)
        // Simulate a production read-back returning nil while the explicit
        // deletion/absence status could not certify the Keychain operation.
        store.verifyOverride = false
        let fresh = queue(dir, store, http)
        XCTAssertEqual(fresh.revokeLocalAuthorization(), .durableHold)
        XCTAssertNil(store.value); XCTAssertTrue(fresh.requiresExplicitAuthorization())
        XCTAssertTrue(http.paths.isEmpty)
    }

    func testMalformedAndDirectoryMarkerAlwaysHoldUntilSafeExplicitRemoval() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(), http = HTTP(), a = credentials(101), b = credentials(202), q = queue(dir, store, http)
        try q.replaceAuthorization(a)
        let marker = dir.appendingPathComponent("strava_authorization_revoked.json")
        let malformed = Data("bad synthetic marker".utf8); try malformed.write(to: marker)
        let fresh = queue(dir, store, http)
        XCTAssertNil(fresh.authorizedCredentials()); failed(await fresh.flush(credentials: a))
        XCTAssertEqual(try Data(contentsOf: marker), malformed); XCTAssertTrue(http.paths.isEmpty)
        try fresh.replaceAuthorization(b); XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
        let sentinel = marker.appendingPathComponent("preserve"); try Data("synthetic".utf8).write(to: sentinel)
        let other = queue(dir, store, http)
        XCTAssertThrowsError(try other.replaceAuthorization(a))
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("synthetic".utf8))
        XCTAssertNil(other.authorizedCredentials()); failed(await other.flush(credentials: a))
        XCTAssertTrue(http.paths.isEmpty)
    }

    func testMarkerWriteAndClearFailureIsNotClaimedAsDurableRevocation() async throws {
        let blocker = root(); defer { try? FileManager.default.removeItem(at: blocker) }
        try Data("synthetic non-directory blocker".utf8).write(to: blocker)
        let store = Store(), http = HTTP(), a = credentials(101)
        store.value = a
        let q = queue(blocker, store, http)
        let outcome = q.revokeLocalAuthorization()
        XCTAssertEqual(outcome, .unverified)
        XCTAssertTrue(outcome.message.contains("could not be verified"))
        XCTAssertEqual(store.value, a); failed(await q.flush(credentials: a)); XCTAssertTrue(http.paths.isEmpty)
        XCTAssertEqual(try Data(contentsOf: blocker), Data("synthetic non-directory blocker".utf8))
    }

    func testChangedRevocationMarkerDuringCredentialSaveCannotBeRetired() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(), http = HTTP(), q = queue(dir, store, http)
        try q.replaceAuthorization(credentials(101))
        XCTAssertEqual(q.revokeLocalAuthorization(), .durableHold)
        let marker = dir.appendingPathComponent("strava_authorization_revoked.json")
        // A newer explicit revocation can be observed while another queue
        // instance is returning from credential save. Preserve its exact file.
        let newer = Data(#"{"version":1,"revision":"11111111-2222-3333-4444-555555555555"}"#.utf8)
        store.onSave = { try newer.write(to: marker, options: .atomic) }
        let b = credentials(202)
        XCTAssertThrowsError(try q.replaceAuthorization(b))
        XCTAssertEqual(try Data(contentsOf: marker), newer)
        let fresh = queue(dir, store, http)
        XCTAssertNil(fresh.authorizedCredentials()); failed(await fresh.flush(credentials: b))
        XCTAssertTrue(http.paths.isEmpty)
        store.onSave = nil
        try fresh.replaceAuthorization(b)
        XCTAssertEqual(fresh.authorizedCredentials(), b)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testInitialUnknownOnlyLegacyManualScopeCannotRetireRevocation() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(), http = HTTP(), q = queue(dir, store, http)
        var unknown = credentials(101); unknown.athleteID = nil
        try q.replaceAuthorization(unknown)
        XCTAssertEqual(q.authorizedCredentials(), unknown) // existing non-revoked manual flow
        XCTAssertEqual(q.revokeLocalAuthorization(), .durableHold)
        let marker = dir.appendingPathComponent("strava_authorization_revoked.json")
        let bytes = try Data(contentsOf: marker)
        let fresh = queue(dir, store, http)
        XCTAssertThrowsError(try fresh.replaceAuthorization(unknown))
        XCTAssertEqual(try Data(contentsOf: marker), bytes)
        XCTAssertNil(fresh.authorizedCredentials()); failed(await fresh.flush(credentials: unknown))
        XCTAssertTrue(http.paths.isEmpty)
        let known = credentials(202); try fresh.replaceAuthorization(known)
        XCTAssertEqual(fresh.authorizedCredentials(), known)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testOwnerlessAutomaticHoldDoesNotMaskInvalidAcceptedID() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(), http = HTTP(), q = queue(dir, store, http)
        var unknown = credentials(101); unknown.athleteID = nil
        try q.replaceAuthorization(unknown)
        var run = WatchRun(at: Date(timeIntervalSince1970: 1_780_000_000)); run.finish(at: Date(timeIntervalSince1970: 1_780_000_600))
        try q.enqueue(run)
        let url = dir.appendingPathComponent("strava_accepted.json"), files = WatchRunFiles(root: dir)
        try files.write([run.id.uuidString: -1], to: url); let bytes = try Data(contentsOf: url)
        failed(await q.flush(credentials: unknown))
        XCTAssertEqual(q.pendingRuns().count, 1); XCTAssertTrue(q.uploadedIDs().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes); XCTAssertTrue(http.paths.isEmpty)
    }
}

#if canImport(Strap) || STRAVA_PORTABLE_MANAGER
extension StravaRevocationDurabilityTests {
    func testPhoneManagerClearFailureAndRemote503ColdRelaunchCannotReopenAuthorization() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(), http = HTTP(), a = credentials(101), b = credentials(202), w = workout()
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: http, loadCredentials: false, credentialStore: store.store,
                nowProvider: { self.now }, pollIntervalSeconds: 0, maxPollAttempts: 1)
        }
        try await manager.updateCredentials(a)
        let added = try await manager.enqueueManually(w)
        XCTAssertTrue(added)
        await manager.revokeAuthorization()
        let message = await manager.lastAuthMessage
        XCTAssertTrue(message?.contains("clearance could not be verified") == true)
        XCTAssertTrue(message?.contains("External revocation could not be confirmed") == true)
        XCTAssertEqual(http.paths, ["/oauth/deauthorize"]); XCTAssertEqual(store.value, a)
        let fresh = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: http, credentialStore: store.store,
                nowProvider: { self.now }, pollIntervalSeconds: 0, maxPollAttempts: 1)
        }
        let cold = await fresh.credentials; XCTAssertNil(cold)
        await fresh.handleAppBecameActive()
        try await fresh.setUploadPreferences(autoPhoneWorkouts: true)
        let stillCold = await fresh.credentials; XCTAssertNil(stillCold)
        XCTAssertEqual(http.posts, 0); XCTAssertEqual(http.paths, ["/oauth/deauthorize"])
        let marker = dir.appendingPathComponent("strava_authorization_revoked.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        try await fresh.updateCredentials(b)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        let current = await fresh.credentials; XCTAssertEqual(current, b)
    }
}
#endif
