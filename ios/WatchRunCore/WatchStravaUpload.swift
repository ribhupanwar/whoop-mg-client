import Foundation
import Security

/// User-supplied STRAP-owned Strava OAuth credentials stored in Keychain.
/// No proprietary or third-party credentials are embedded in STRAP.
struct WatchStravaCredentials: Codable, Equatable {
    var clientId: String
    var clientSecret: String
    var accessToken: String
    var refreshToken: String
    var expiresAtUnix: TimeInterval

    var isConfigured: Bool {
        !clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func needsRefresh(now: Date = Date()) -> Bool {
        !refreshToken.isEmpty && !clientSecret.isEmpty && now.timeIntervalSince1970 >= expiresAtUnix - 300
    }
}

enum WatchStravaKeychain {
    private static let service = "com.ribhupanwar.strap.strava"
    private static let account = "oauth_credentials"

    static func save(_ credentials: WatchStravaCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func load() -> WatchStravaCredentials? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(WatchStravaCredentials.self, from: data)
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum WatchStravaUploadState: Codable, Equatable {
    case idle
    case notConfigured
    case queued(pendingCount: Int)
    case uploading
    case uploaded(lastId: String)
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
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="STRAP Watch" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><time>\(fmt.string(from: run.startedAt))</time></metadata>
          <trk><name>STRAP Watch Run</name><type>running</type>
        """
        for segment in run.segments where !segment.isEmpty {
            xml += "\n    <trkseg>"
            for fix in segment {
                xml += "\n      <trkpt lat=\"\(fix.latitude)\" lon=\"\(fix.longitude)\">"
                if let ele = fix.elevationMeters, ele.isFinite {
                    xml += "<ele>\(String(format: "%.1f", ele))</ele>"
                }
                xml += "<time>\(fmt.string(from: fix.date))</time></trkpt>"
            }
            xml += "\n    </trkseg>"
        }
        xml += "\n  </trk>\n</gpx>\n"
        return Data(xml.utf8)
    }
}

/// Durable Watch-side Strava upload queue with duplicate prevention & token refresh.
final class WatchStravaUploadQueue {
    private let files: WatchRunFiles
    private let session: URLSession
    private var uploadedLedgerURL: URL { files.root.appendingPathComponent("strava_uploaded.json") }
    private var queueDir: URL { files.root.appendingPathComponent("strava_queue", isDirectory: true) }
    private var acceptedURL: URL { files.root.appendingPathComponent("strava_accepted.json") }

    init(files: WatchRunFiles = WatchRunFiles(), session: URLSession = .shared) {
        self.files = files
        self.session = session
    }

    func uploadedIDs() -> Set<String> {
        (try? files.read([String].self, at: uploadedLedgerURL)).map(Set.init) ?? []
    }

    private func readAccepted() throws -> [String: Int] {
        // An unreadable existing ledger is not equivalent to an empty ledger:
        // retrying an accepted upload could create a duplicate.
        guard FileManager.default.fileExists(atPath: acceptedURL.path) else { return [:] }
        return try files.read([String: Int].self, at: acceptedURL)
    }

    private func markUploaded(_ id: String) throws {
        var ids = uploadedIDs()
        ids.insert(id)
        try files.write(Array(ids).sorted(), to: uploadedLedgerURL)
        try? FileManager.default.removeItem(at: queueDir.appendingPathComponent(id + ".json"))
        var accepted = try readAccepted()
        accepted.removeValue(forKey: id)
        try files.write(accepted, to: acceptedURL)
    }

    func enqueue(_ run: WatchRun) throws {
        let id = run.id.uuidString
        guard !uploadedIDs().contains(id) else { return }
        try files.write(run, to: queueDir.appendingPathComponent(id + ".json"))
    }

    func pendingRuns() -> [WatchRun] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: queueDir, includingPropertiesForKeys: nil)) ?? []
        let uploaded = uploadedIDs()
        return urls.compactMap { url in
            guard url.pathExtension == "json",
                  let run = try? files.read(WatchRun.self, at: url),
                  !uploaded.contains(run.id.uuidString) else { return nil }
            return run
        }
    }

    /// Attempts to flush pending runs over Watch LTE (or Wi-Fi).
    func flush(credentials: WatchStravaCredentials?) async -> WatchStravaUploadState {
        let pending = pendingRuns()
        guard let creds = credentials, creds.isConfigured else {
            return pending.isEmpty ? .notConfigured : .queued(pendingCount: pending.count)
        }
        guard !pending.isEmpty else { return .idle }

        var activeCreds = creds
        if activeCreds.needsRefresh() {
            do {
                activeCreds = try await refreshToken(activeCreds)
                try? WatchStravaKeychain.save(activeCreds)
            } catch {
                return .failed("Token refresh failed")
            }
        }

        var lastUploaded: String?
        for run in pending {
            do {
                let id = run.id.uuidString
                var accepted = try readAccepted()
                let uploadId: Int
                if let existing = accepted[id] {
                    uploadId = existing
                } else {
                    uploadId = try await upload(run: run, accessToken: activeCreds.accessToken)
                    accepted[id] = uploadId
                    // Do not proceed to confirmation until the accepted upload ID is durable.
                    // A failed write must surface as a failure, never a silent retryable success.
                    try files.write(accepted, to: acceptedURL)
                }
                guard try await confirmUpload(id: uploadId, accessToken: activeCreds.accessToken) else {
                    return .queued(pendingCount: pendingRuns().count)
                }
                try markUploaded(id)
                lastUploaded = id
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        return lastUploaded.map { .uploaded(lastId: $0) } ?? .idle
    }

    private func refreshToken(_ creds: WatchStravaCredentials) async throws -> WatchStravaCredentials {
        var req = URLRequest(url: URL(string: "https://www.strava.com/oauth/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = "client_id=\(creds.clientId)&client_secret=\(creds.clientSecret)&grant_type=refresh_token&refresh_token=\(creds.refreshToken)"
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        struct TokenResp: Decodable {
            let access_token: String
            let refresh_token: String
            let expires_at: TimeInterval
        }
        let decoded = try JSONDecoder().decode(TokenResp.self, from: data)
        var updated = creds
        updated.accessToken = decoded.access_token
        updated.refreshToken = decoded.refresh_token
        updated.expiresAtUnix = decoded.expires_at
        return updated
    }

    private struct StravaUploadResponse: Decodable {
        let id: Int?
        let activity_id: Int?
        let error: String?
        let status: String?
    }

    private func confirmUpload(id: Int, accessToken: String) async throws -> Bool {
        guard id > 0 else {
            // A conflict without a usable upload ID cannot prove processing completed.
            throw URLError(.badServerResponse)
        }
        var request = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads/\(id)")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let status = try JSONDecoder().decode(StravaUploadResponse.self, from: data)
        if let activityID = status.activity_id, activityID > 0 {
            return true
        }
        if let error = status.error, !error.isEmpty {
            throw NSError(domain: "STRAP.Strava", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
        }
        return false
    }

    private func upload(run: WatchRun, accessToken: String) async throws -> Int {
        let boundary = "STRAP-\(UUID().uuidString)"
        var req = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let gpxData = WatchStravaGPXEncoder.encode(run: run)
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField("data_type", "gpx")
        appendField("sport_type", "Run")
        appendField("name", "STRAP Watch Run")
        appendField("external_id", run.id.uuidString)

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(run.id.uuidString).gpx\"\r\n".utf8))
        body.append(Data("Content-Type: application/gpx+xml\r\n\r\n".utf8))
        body.append(gpxData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = body

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw URLError(.cannotLoadFromNetwork)
        }
        if http.statusCode == 409 {
            // Activity was already uploaded to Strava.
            if let accepted = try? JSONDecoder().decode(StravaUploadResponse.self, from: data),
               let id = accepted.id {
                return id
            }
            throw NSError(domain: "STRAP.Strava", code: 409, userInfo: [NSLocalizedDescriptionKey: "Strava reports a duplicate without an upload ID; manual reconciliation required before retry"])
        }
        guard (200...299).contains(http.statusCode) else {
            throw URLError(.cannotLoadFromNetwork)
        }
        let accepted = try JSONDecoder().decode(StravaUploadResponse.self, from: data)
        guard let id = accepted.id else { throw URLError(.badServerResponse) }
        return id
    }
}
