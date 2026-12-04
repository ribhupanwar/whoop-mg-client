import Foundation

/// Opt-in research transport. No sensor collection is performed by this type.
/// The caller must explicitly choose which already-decoded records to export.
/// HTTPS is required for health data; never put the pairing token in a URL.
actor ResearchBridgeSender {
    struct Event: Encodable {
        let timestamp_ms: Int64
        let type: String
        let heart_rate_bpm: Int?
        let rr_intervals_ms: [Int]?
    }

    enum BridgeError: Error {
        case insecureURL
        case invalidCredentials
        case batchTooLarge
        case invalidResponse
        case serverRejected(Int)
    }

    private let endpoint: URL
    private let token: String
    private let deviceID: String
    private let session: URLSession

    init(endpoint: URL, token: String, deviceID: String, session: URLSession = .shared) throws {
        guard endpoint.scheme == "https", endpoint.host != nil,
              endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil else {
            throw BridgeError.insecureURL
        }
        guard !token.isEmpty, token.utf8.count <= 4096,
              !token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !deviceID.isEmpty, deviceID.utf8.count <= 128 else {
            throw BridgeError.invalidCredentials
        }
        self.endpoint = endpoint
        self.token = token
        self.deviceID = deviceID
        self.session = session
    }

    /// Sends only explicitly provided events. Call from a user-enabled export
    /// pipeline after consent, batching and durable retry are implemented.
    func send(_ events: [Event]) async throws -> Int {
        guard !events.isEmpty else { return 0 }
        guard events.count <= 256 else { throw BridgeError.batchTooLarge }
        let payload = Payload(device_id: deviceID, events: events)
        var request = URLRequest(url: endpoint.appendingPathComponent("ingest"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-STRAP-Token")
        request.timeoutInterval = 15
        let body = try JSONEncoder().encode(payload)
        guard body.count <= 256 * 1024 else { throw BridgeError.batchTooLarge }
        request.httpBody = body
        // Reject all redirects: the collector token must never be forwarded
        // to a different host, path, or HTTP downgrade.
        let (data, response) = try await session.data(for: request, delegate: NoRedirectDelegate())
        guard let http = response as? HTTPURLResponse else { throw BridgeError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw BridgeError.serverRejected(http.statusCode) }
        let accepted = try JSONDecoder().decode(Acknowledgement.self, from: data)
        guard accepted.accepted == events.count else { throw BridgeError.invalidResponse }
        return accepted.accepted
    }

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct Payload: Encodable {
        let device_id: String
        let events: [Event]
    }
    private struct Acknowledgement: Decodable {
        let accepted: Int
    }
}
