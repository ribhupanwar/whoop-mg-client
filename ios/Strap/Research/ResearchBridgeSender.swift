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
        case invalidResponse
        case serverRejected(Int)
    }

    private let endpoint: URL
    private let token: String
    private let deviceID: String
    private let session: URLSession

    init(endpoint: URL, token: String, deviceID: String, session: URLSession = .shared) throws {
        guard endpoint.scheme == "https", endpoint.host != nil else {
            throw BridgeError.insecureURL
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
        let payload = Payload(device_id: deviceID, events: events)
        var request = URLRequest(url: endpoint.appendingPathComponent("ingest"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-STRAP-Token")
        request.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BridgeError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw BridgeError.serverRejected(http.statusCode) }
        let accepted = try JSONDecoder().decode(Acknowledgement.self, from: data)
        guard accepted.accepted == events.count else { throw BridgeError.invalidResponse }
        return accepted.accepted
    }

    private struct Payload: Encodable {
        let device_id: String
        let events: [Event]
    }
    private struct Acknowledgement: Decodable {
        let accepted: Int
    }
}
