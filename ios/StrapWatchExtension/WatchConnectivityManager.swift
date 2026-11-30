import Foundation
import CoreLocation
import WatchConnectivity
import Combine

/// WatchConnectivity manager for iPhone <-> Watch communication.
/// Handles live state sync, workout data transfer, and reliable message delivery.
final class WatchConnectivityManager: NSObject, ObservableObject {
    static let shared = WatchConnectivityManager()
    
    @Published private(set) var isReachable = false
    @Published private(set) var isWatchAppInstalled = false
    @Published private(set) var lastMessageReceived: Date?
    
    private let session: WCSession
    private var pendingMessages: [String: Any] = [:]
    private var messageQueue: [(String, [String: Any], ((Error?) -> Void)?)] = []
    private let queue = DispatchQueue(label: "watch.connectivity.queue", qos: .utility)
    
    override private init() {
        self.session = WCSession.default
        super.init()
        
        if WCSession.isSupported() {
            session.delegate = self
            session.activate()
        }
    }
    
    // MARK: - Public API
    
    /// Send a message to the watch immediately if reachable, otherwise queue it.
    func sendMessage(_ message: [String: Any], identifier: String? = nil, replyHandler: (([String: Any]) -> Void)? = nil, errorHandler: ((Error) -> Void)? = nil) {
        guard session.activationState == .activated else {
            queueMessage(message, identifier: identifier, replyHandler: replyHandler, errorHandler: errorHandler)
            return
        }
        
        if session.isReachable {
            session.sendMessage(message, replyHandler: replyHandler, errorHandler: errorHandler)
        } else {
            queueMessage(message, identifier: identifier, replyHandler: replyHandler, errorHandler: errorHandler)
        }
    }
    
    /// Transfer user info (guaranteed delivery, queued by system).
    func transferUserInfo(_ userInfo: [String: Any], identifier: String? = nil) -> WCSessionUserInfoTransfer? {
        guard session.activationState == .activated else { return nil }
        return session.transferUserInfo(userInfo)
    }
    
    /// Transfer file (for workout routes, GPX, etc.).
    func transferFile(_ url: URL, metadata: [String: Any]? = nil) -> WCSessionFileTransfer? {
        guard session.activationState == .activated else { return nil }
        return session.transferFile(url, metadata: metadata)
    }
    
    /// Update application context (latest state only, overwrites previous).
    func updateApplicationContext(_ context: [String: Any]) throws {
        try session.updateApplicationContext(context)
    }
    
    /// Send live workout data (HR, GPS, pace) to watch.
    func sendLiveWorkoutData(_ data: LiveWorkoutData) {
        let message: [String: Any] = [
            "type": "liveWorkoutData",
            "elapsedSeconds": data.elapsedSeconds,
            "distanceMeters": data.distanceMeters,
            "currentPace": data.currentPace ?? "",
            "currentHR": data.currentHR ?? 0,
            "avgHR": data.avgHR ?? 0,
            "calories": data.calories ?? 0,
            "cadence": data.cadence ?? 0,
            "activityStrain": data.activityStrain ?? 0,
            "hasGPS": data.hasGPS,
            "gpsAccuracy": data.gpsAccuracy ?? 0,
            "timestamp": Date().timeIntervalSince1970
        ]
        sendMessage(message, identifier: "liveWorkoutData")
    }
    
    /// Send workout completed notification.
    func sendWorkoutCompleted(_ workout: CompletedWorkoutData) {
        let message: [String: Any] = [
            "type": "workoutCompleted",
            "workoutID": workout.id.uuidString,
            "startedAt": workout.startedAt.timeIntervalSince1970,
            "endedAt": workout.endedAt.timeIntervalSince1970,
            "distanceMeters": workout.distanceMeters,
            "elapsedSeconds": workout.elapsedSeconds,
            "averageHeartRate": workout.averageHeartRate ?? 0,
            "maxHeartRate": workout.maxHeartRate ?? 0,
            "calories": workout.calories ?? 0,
            "activityStrain": workout.activityStrain ?? 0,
            "splits": workout.splits.map { [
                "index": $0.index,
                "distanceMeters": $0.distanceMeters,
                "elapsedSeconds": $0.elapsedSeconds,
                "averageHeartRate": $0.averageHeartRate ?? 0
            ]},
            "route": workout.route.map { [
                "latitude": $0.coordinate.latitude,
                "longitude": $0.coordinate.longitude,
                "altitude": $0.altitude,
                "timestamp": $0.timestamp.timeIntervalSince1970
            ]}
        ]
        sendMessage(message, identifier: "workoutCompleted")
    }
    
    /// Request current state from counterpart.
    func requestState() {
        sendMessage(["type": "requestState"], identifier: "requestState") { reply in
            // Handle reply
        } errorHandler: { error in
            print("State request failed: \(error)")
        }
    }
    
    // MARK: - Private
    
    private func queueMessage(_ message: [String: Any], identifier: String?, replyHandler: (([String: Any]) -> Void)?, errorHandler: ((Error) -> Void)?) {
        if let identifier = identifier {
            pendingMessages[identifier] = message
        }
        messageQueue.append((identifier ?? UUID().uuidString, message, errorHandler))
    }
    
    private func flushQueue() {
        guard session.isReachable, !messageQueue.isEmpty else { return }
        
        for (identifier, message, errorHandler) in messageQueue {
            session.sendMessage(message, replyHandler: nil) { error in
                errorHandler?(error)
            }
        }
        messageQueue.removeAll()
    }
}

// MARK: - Data Models

struct LiveWorkoutData {
    let elapsedSeconds: Int
    let distanceMeters: Double
    let currentPace: String?
    let currentHR: Int?
    let avgHR: Int?
    let calories: Int?
    let cadence: Int?
    let activityStrain: Double?
    let hasGPS: Bool
    let gpsAccuracy: Double?
}

struct CompletedWorkoutData {
    let id: UUID
    let startedAt: Date
    let endedAt: Date
    let distanceMeters: Double
    let elapsedSeconds: Int
    let averageHeartRate: Int?
    let maxHeartRate: Int?
    let calories: Int?
    let activityStrain: Double?
    let splits: [CompletedSplit]
    let route: [CLLocation]
}

struct CompletedSplit {
    let index: Int
    let distanceMeters: Double
    let elapsedSeconds: Int
    let averageHeartRate: Int?
}

// MARK: - WCSessionDelegate

extension WatchConnectivityManager: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async {
            self.isReachable = session.isReachable
            #if os(iOS)
            self.isWatchAppInstalled = session.isWatchAppInstalled
            #elseif os(watchOS)
            self.isWatchAppInstalled = session.isCompanionAppInstalled
            #endif
        }
        
        if activationState == .activated {
            flushQueue()
        }
        
        if let error = error {
            print("WCSession activation failed: \(error)")
        }
    }
    
    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            self.isReachable = session.isReachable
        }
        
        if session.isReachable {
            flushQueue()
        }
    }
    
    #if os(iOS)
    func sessionWatchStateDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            self.isWatchAppInstalled = session.isWatchAppInstalled
        }
    }
    #endif
    
    func session(_ session: WCSession, didReceiveMessage message: [String : Any], replyHandler: @escaping ([String : Any]) -> Void) {
        lastMessageReceived = Date()
        handleMessage(message, replyHandler: replyHandler)
    }
    
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String : Any]) {
        lastMessageReceived = Date()
        handleApplicationContext(applicationContext)
    }
    
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String : Any] = [:]) {
        lastMessageReceived = Date()
        handleUserInfo(userInfo)
    }
    
    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        if let error = error {
            print("File transfer failed: \(error)")
        }
    }
    
    // iOS only
    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
    #endif
    
    private func handleMessage(_ message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard let type = message["type"] as? String else {
            replyHandler(["error": "Unknown message type"])
            return
        }
        
        switch type {
        case "requestState":
            // Reply with current iPhone state
            replyHandler([
                "type": "stateResponse",
                "isConnected": true, // Would come from BandLink
                "batteryPercent": 85, // Would come from BandLink
                "timestamp": Date().timeIntervalSince1970
            ])
            
        case "startWorkout":
            // iPhone receives request to start workout from watch
            // Forward to WorkoutRecorder
            replyHandler(["success": true])
            
        case "pauseWorkout":
            replyHandler(["success": true])
            
        case "resumeWorkout":
            replyHandler(["success": true])
            
        case "stopWorkout":
            replyHandler(["success": true])
            
        case "importRoute":
            // Watch requests GPX route import
            if let routeData = message["routeData"] as? Data {
                // Process GPX
                replyHandler(["success": true])
            } else {
                replyHandler(["error": "No route data"])
            }
            
        default:
            replyHandler(["error": "Unknown type: \(type)"])
        }
    }
    
    private func handleApplicationContext(_ context: [String: Any]) {
        // Handle application context updates from watch
        // e.g., watch settings changes, workout preferences
    }
    
    private func handleUserInfo(_ userInfo: [String: Any]) {
        // Handle user info transfers (guaranteed delivery)
        // e.g., completed workouts, route imports
    }
}