import Foundation
import SwiftUI

/// Public article comparison only. Never an OTA offer or proof of eligibility.
enum FirmwarePublicReleaseNotes {
    static let sourceURL = URL(string: "https://support.whoop.com/s/article/WHOOP-5-0-MG-Firmware-Release-Notes?language=en_US")
    static let maximumBytes = 2 * 1024 * 1024

    enum Failure: Error {
        case unavailable, oversized, unrecognizedArticle
    }

    struct Observation: Equatable {
        let version: String
        let checkedAt: Date
    }

    enum Comparison: Equatable {
        case newerPublicRelease, matchesPublicRelease, observedNewer, unknown
    }

    static func components(_ version: String) -> [Int]? {
        let parts = version.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "50" else { return nil }
        let values = parts.compactMap { part -> Int? in
            guard (1...3).contains(part.count),
                  part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(part)
        }
        return values.count == 4 ? values : nil
    }

    static func compare(observed: String?, published: String) -> Comparison {
        guard let observed, let local = components(observed),
              let remote = components(published) else { return .unknown }
        if local == remote { return .matchesPublicRelease }
        return local.lexicographicallyPrecedes(remote) ? .newerPublicRelease : .observedNewer
    }

    /// Require the Gen5/MG article and exactly one distinct explicitly current version.
    /// Reject loading shells, scripts, ambiguous versions and unrelated model articles.
    static func parse(_ document: String) -> String? {
        guard document.utf8.count <= maximumBytes else { return nil }
        let clean = document.replacingOccurrences(
            of: #"(?is)<!--.*?-->|<script\b[^>]*>.*?</script\s*>|<style\b[^>]*>.*?</style\s*>"#,
            with: " ", options: .regularExpression)
        let visible = clean.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#160;", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        guard visible.range(of: #"WHOOP\s+5\.0\s*/\s*MG\s+Firmware\s+Release\s+Notes"#,
                            options: [.regularExpression, .caseInsensitive]) != nil,
              let expression = try? NSRegularExpression(
                pattern: #"Firmware\s+version\s+(50\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3})\s*\(\s*Current\s+Version\s*\)"#,
                options: [.caseInsensitive]) else { return nil }
        let matches = expression.matches(in: visible, range: NSRange(visible.startIndex..., in: visible))
        let versions = Set(matches.compactMap { match -> String? in
            guard let range = Range(match.range(at: 1), in: visible) else { return nil }
            let value = String(visible[range])
            return components(value) != nil ? value : nil
        })
        return versions.count == 1 ? versions.first : nil
    }

    static func acceptsResponse(_ response: HTTPURLResponse) -> Bool {
        guard response.statusCode == 200, response.url == sourceURL,
              let type = response.mimeType?.lowercased(),
              type == "text/html" || type == "text/plain",
              response.expectedContentLength <= Int64(maximumBytes) else { return false }
        return true
    }

    /// Explicit foreground lookup. No band identity, health data or credentials
    /// in the request. No persistent cache, cookies, redirect or background poll.
    static func fetch() async throws -> Observation {
        guard let sourceURL else { throw Failure.unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: sourceURL)
        request.setValue("text/html, text/plain", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, acceptsResponse(http) else {
            throw Failure.unavailable
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw Failure.oversized }
            data.append(byte)
            if data.count % 4096 == 0 { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        guard let document = String(data: data, encoding: .utf8),
              let version = parse(document) else { throw Failure.unrecognizedArticle }
        return Observation(version: version, checkedAt: Date())
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

/// A public listing cannot enable firmware download or install.
struct FirmwarePublicReleaseCheck: View {
    let observedVersion: String?
    @State private var requestID: UUID?
    @State private var observation: FirmwarePublicReleaseNotes.Observation?
    @State private var checking = false
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Text("LATEST PUBLIC RELEASE")
                    .font(StrapTypography.body(12, weight: .medium))
                    .foregroundStyle(Color.appMuted)
                Spacer()
                Text(observation?.version ?? (checking ? "Checking" : unavailable ? "Unavailable" : "Not checked"))
                    .font(StrapTypography.body(12, weight: .semibold))
                    .foregroundStyle(Color.appFG)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.vertical, 9)
            Text(status)
                .font(StrapTypography.body(13))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("deviceSettings.firmwareAvailability")
            if let observation {
                Text("Checked " + observation.checkedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            Button {
                observation = nil
                unavailable = false
                checking = true
                requestID = UUID()
            } label: {
                HStack {
                    if checking { ProgressView() }
                    Text(checking ? "CHECKING PUBLIC RELEASE NOTES" : "CHECK PUBLIC RELEASE NOTES")
                }
                .font(StrapTypography.body(12, weight: .bold))
                .foregroundStyle(Color.appFG)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.appRaised, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .disabled(checking)
            .accessibilityIdentifier("deviceSettings.checkPublicFirmwareRelease")

            if let url = FirmwarePublicReleaseNotes.sourceURL {
                Link(destination: url) {
                    Label("VIEW OFFICIAL RELEASE NOTES", systemImage: "arrow.up.right.square")
                        .font(StrapTypography.body(12, weight: .bold))
                        .foregroundStyle(Color.appFG)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.appRaised, in: RoundedRectangle(cornerRadius: 4))
                }
                .accessibilityIdentifier("deviceSettings.firmwareReleaseNotes")
            }
            Text("Optional online public article lookup. No device identifiers or health data are sent. Installed version may be cached. Public notes cannot establish device eligibility or safe compatibility. Firmware changes may affect third-party syncing.")
                .font(StrapTypography.body(11))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: requestID) {
            guard let id = requestID else { return }
            do {
                let value = try await FirmwarePublicReleaseNotes.fetch()
                try Task.checkCancellation()
                guard requestID == id else { return }
                observation = value
                unavailable = false
                checking = false
            } catch {
                guard !Task.isCancelled, requestID == id else { return }
                observation = nil
                unavailable = true
                checking = false
            }
        }
        .onDisappear {
            requestID = nil
            observation = nil
            unavailable = false
            checking = false
        }
    }

    private var status: String {
        if checking { return "Reading the public release notes. Device-specific availability is unknown." }
        if unavailable { return "Public version could not be verified. View the official release notes instead. Device-specific availability is unknown." }
        guard let observation else { return "Public release notes not checked. Device-specific availability is unknown." }
        switch FirmwarePublicReleaseNotes.compare(observed: observedVersion, published: observation.version) {
        case .newerPublicRelease:
            return "A newer version is listed publicly. This is not an offer or recommendation to update your band."
        case .matchesPublicRelease:
            return "Observed version matches the public listing. Device-specific availability remains unknown."
        case .observedNewer:
            return "Observed version is newer than the public listing. The article may lag the rollout."
        case .unknown:
            return "Public version listed. The observed band version is missing or not comparable."
        }
    }
}
