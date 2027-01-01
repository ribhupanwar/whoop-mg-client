import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
#if canImport(Strap)
@testable import Strap
#endif

// Exact settled automatic admission boundaries, all local and synthetic.
final class StravaDetectedAdmissionTests: XCTestCase {
    private final class State: @unchecked Sendable {
        var credentials: WatchStravaCredentials?
        var current = true
        var invalidateOnOverlap = true
        var overlapCalls = 0
        var requests: [String] = []
    }
    private final class Transport: StravaHTTPTransport, @unchecked Sendable {
        let state: State
        init(_ state: State) { self.state = state }
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            state.requests.append(request.httpMethod ?? "GET")
            let body = request.httpMethod == "POST"
                ? #"{"id":7000}"# : #"{"id":7000,"activity_id":8000}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testDetectedAdmissionRechecksAfterOverlapAndKeepsValidAndManualPaths() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = State()
        let credentials = WatchStravaCredentials(clientId: "synthetic", clientSecret: "synthetic-secret",
            accessToken: "synthetic-account", refreshToken: "synthetic-refresh", expiresAtUnix: 2_000_000_000,
            grantedScope: "activity:write,activity:read_all", athleteID: 101,
            autoUploadBandWorkouts: true, allowHealthKitOverlapSuppression: true)
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let manager = await MainActor.run {
            StravaDirectSyncManager(storageRoot: dir, transport: Transport(state), loadCredentials: false,
                credentialStore: .init(load: { state.credentials }, save: { state.credentials = $0 }, clear: { state.credentials = nil }),
                nowProvider: { now }, pollIntervalSeconds: 0, maxPollAttempts: 1,
                externalHealthOverlapProvider: { _ in
                    state.overlapCalls += 1
                    if state.invalidateOnOverlap { state.current = false }
                    return false
                })
        }
        try await manager.updateCredentials(credentials)
        let session = ActivitySession(startUnix: 1_780_000_000, endUnix: 1_780_000_600, kind: "workout", steps: 0,
            meanHR: 130, walkTicks: 0, runTicks: 0)
        let hr = [(unix: session.startUnix, bpm: 130)]
        let key = StravaCanonicalWorkout.canonicalBandID(startUnix: session.startUnix, endUnix: session.endUnix)
        let outbox = dir.appendingPathComponent("strava_jobs/\(key).json")

        state.current = false
        let staleBefore = await manager.enqueueIfPermitted(bandSession: session, heartRates: hr, now: now,
            admissionStillValid: { state.current })
        XCTAssertFalse(staleBefore); XCTAssertEqual(state.overlapCalls, 0); XCTAssertTrue(state.requests.isEmpty)

        state.current = true
        let staleAfter = await manager.enqueueIfPermitted(bandSession: session, heartRates: hr, now: now,
            admissionStillValid: { state.current })
        XCTAssertFalse(staleAfter); XCTAssertEqual(state.overlapCalls, 1); XCTAssertTrue(state.requests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outbox.path))

        // Current unchanged session still admits and uploads through ordinary path.
        state.current = true; state.invalidateOnOverlap = false
        let valid = await manager.enqueueIfPermitted(bandSession: session, heartRates: hr, now: now,
            admissionStillValid: { state.current })
        XCTAssertTrue(valid); XCTAssertEqual(state.requests, ["POST", "GET"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: outbox.path))

        // Explicit manual action is not coupled to a removed automatic callback.
        state.current = false
        let other = ActivitySession(startUnix: session.startUnix+10_000, endUnix: session.endUnix+10_000,
            kind: "workout", steps: 0, meanHR: 130, walkTicks: 0, runTicks: 0)
        let canonical = await MainActor.run {
            StravaDirectSyncManager.canonicalWorkout(from: other, heartRates: [(other.startUnix, 130)])
        }
        let manual = try await manager.enqueueManually(XCTUnwrap(canonical))
        XCTAssertTrue(manual)
        let pending = await manager.pendingCount
        XCTAssertEqual(pending, 1)
    }
}
