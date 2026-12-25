import Foundation
import WatchConnectivity

final class WatchRunLink: NSObject, WCSessionDelegate {
    static let shared = WatchRunLink()
    private let files = WatchRunFiles()
    var onStravaReceiptReceived: ((StravaUploadedReceipt, String?) -> Void)?

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func sendStravaReceipt(_ receipt: StravaUploadedReceipt, legacyRunID: String? = nil) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard let data = try? JSONEncoder().encode(receipt) else { return }
        var info: [String: Any] = ["strava_receipt": data]
        if let legacyRunID { info["legacy_run_id"] = legacyRunID }
        session.transferUserInfo(info)
    }

    func flush() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let pending = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?["id"] as? String })
        for transfer in files.pendingTransfers(excluding: pending) {
            session.transferFile(transfer.url, metadata: ["id": transfer.id])
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        DispatchQueue.main.async { self.flush() }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let id = file.metadata?["id"] as? String, UUID(uuidString: id) != nil else { return }
        #if os(iOS)
        guard let run = try? files.read(WatchRun.self, at: file.fileURL),
              run.id.uuidString == id, run.phase == .finished, let end = run.endedAt else { return }
        DispatchQueue.main.async {
            do {
                let receipt = self.files.receipt(id)
                if FileManager.default.fileExists(atPath: receipt.path) {
                    session.transferUserInfo(["receipt": id])
                    return
                }
                let mappedSegments: [[GPSRunPoint]] = run.segments.compactMap { segment in
                    let points = segment.compactMap { fix -> GPSRunPoint? in
                        let unix = fix.date.timeIntervalSince1970
                        guard fix.latitude.isFinite, (-90...90).contains(fix.latitude),
                              fix.longitude.isFinite, (-180...180).contains(fix.longitude),
                              unix.isFinite else { return nil }
                        return GPSRunPoint(
                            latitude: fix.latitude,
                            longitude: fix.longitude,
                            unix: unix,
                            accuracyMeters: fix.accuracy,
                            altitudeMeters: fix.elevationMeters
                        )
                    }
                    return points.isEmpty ? nil : points
                }
                let record = GPSRunRecord(
                    id: run.id,
                    startedAt: run.startedAt,
                    endedAt: end,
                    movingSeconds: Int(run.accumulated),
                    distanceMeters: run.distance,
                    splitSeconds: run.splits,
                    route: mappedSegments.flatMap { $0 },
                    watchMetrics: .init(
                        lastHeartRate: run.heartRate,
                        activeEnergyKcal: run.calories,
                        savedToAppleHealth: run.healthSaved,
                        cadenceSpm: run.cadenceSpm,
                        qualifiedStrain: run.qualifiedStrain,
                        meanHeartRate: run.meanHeartRate,
                        heartRateSampleCount: run.heartRateSampleCount,
                        heartRateCoverageSeconds: run.heartRateCoverageSeconds
                    ),
                    routeSegments: mappedSegments.isEmpty ? nil : mappedSegments
                )
                guard GPSRunRecorder.shared.acceptWatchRun(record) else { return }
                try self.files.write(true, to: receipt)
                session.transferUserInfo(["receipt": id])
            } catch { return }
        }
        #else
        guard let route = try? files.read(WatchRoute.self, at: file.fileURL) else { return }
        DispatchQueue.main.async {
            do {
                let url = self.files.root.appendingPathComponent("route.json")
                let current = try? self.files.read(WatchRoute.self, at: url)
                if (current?.sentAt ?? .distantPast) <= (route.sentAt ?? .distantPast) {
                    try self.files.write(route, to: url)
                    NotificationCenter.default.post(name: .watchRouteReceived, object: nil)
                }
                session.transferUserInfo(["receipt": id])
            } catch { return }
        }
        #endif
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let data = userInfo["strava_receipt"] as? Data,
           let receipt = try? JSONDecoder().decode(StravaUploadedReceipt.self, from: data) {
            let legacy = userInfo["legacy_run_id"] as? String
            DispatchQueue.main.async {
                self.onStravaReceiptReceived?(receipt, legacy)
                NotificationCenter.default.post(
                    name: .watchStravaReceiptReceived,
                    object: nil,
                    userInfo: ["receipt": receipt, "legacy_run_id": legacy as Any]
                )
            }
            return
        }
        guard let id = userInfo["receipt"] as? String, UUID(uuidString: id) != nil else { return }
        DispatchQueue.main.async {
            self.files.acknowledge(id)
        }
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func sendRoute(_ route: WatchRoute) throws {
        var route = route
        route.sentAt = Date()
        try files.write(route, to: files.outbox.appendingPathComponent(UUID().uuidString + ".json"))
        flush()
    }
    #endif
}

extension Notification.Name {
    static let watchRouteReceived = Notification.Name("strap.watch.route.received")
    static let watchStravaReceiptReceived = Notification.Name("strap.watch.strava.receipt")
}
