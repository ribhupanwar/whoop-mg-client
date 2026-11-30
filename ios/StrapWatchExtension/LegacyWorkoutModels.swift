import Foundation
import CoreLocation

// Shared by the research route store and legacy workout manager.
enum WatchWorkoutPhase: String, Codable, Equatable, CaseIterable {
    case idle
    case preparing
    case recording
    case paused
    case saving
    case saved
    case discarded
    case restoring
}

struct WatchWorkoutMetrics: Codable, Equatable {
    var elapsedSeconds: Int = 0
    var distanceMeters: Double = 0
    var averageHeartRate: Int?
    var maximumHeartRate: Int?
    var calories: Int?
    var activityStrain: Double?
    var currentPace: Double? // seconds per kilometer
    var averagePace: Double?
    var cadence: Int? // steps per minute
    var splits: [WatchWorkoutSplit] = []
}

struct WatchWorkoutSplit: Codable, Equatable {
    let index: Int
    let distanceMeters: Double
    let elapsedSeconds: Int
    let averageHeartRate: Int?
    let averagePace: Double?
}

struct WatchRoutePoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let unix: TimeInterval
    let accuracyMeters: Double
    let heartRate: Int?
    let pace: Double?
    let elevation: Double?
    
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct WatchWorkoutSession: Codable, Identifiable, Equatable {
    let id: UUID
    let activityKind: String
    let activityLabel: String
    let startedAt: Date
    var endedAt: Date?
    var phase: WatchWorkoutPhase = .idle
    var metrics: WatchWorkoutMetrics = WatchWorkoutMetrics()
    var route: [WatchRoutePoint] = []
    var hasGPS: Bool = false
    var importedRoute: [WatchRoutePoint]? = nil
    var raceGhost: WatchRaceGhost? = nil
    var exportHeartRate: [WatchExportHeartRate]? = nil
    var exportPauses: [WatchExportPause]? = nil
    
    var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return endedAt.timeIntervalSince(startedAt)
    }
}

struct WatchExportHeartRate: Codable, Equatable {
    let unix: TimeInterval
    let bpm: Int
}

struct WatchExportPause: Codable, Equatable {
    let start: Date
    let end: Date
}

struct WatchRaceGhost: Codable, Equatable {
    let targetDistanceMeters: Double
    let targetDurationSeconds: Int
    let route: [WatchRoutePoint]?
    var currentProgress: Double = 0 // 0-1
    var projectedFinishTime: Date?
    var isAhead: Bool = false
    var timeDeltaSeconds: Int = 0
}

struct WatchTurnGuidance: Codable, Equatable {
    let location: WatchRoutePoint
    let direction: TurnDirection
    let angle: Double
    let distanceFromStart: Double
}

enum TurnDirection: String, Codable, Equatable {
    case left
    case right
    case straight
    case uturn
    
    var icon: String {
        switch self {
        case .left: return "arrow.turn.up.left"
        case .right: return "arrow.turn.up.right"
        case .straight: return "arrow.up"
        case .uturn: return "arrow.uturn.up"
        }
    }
}

