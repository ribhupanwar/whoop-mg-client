#if DEBUG
import Foundation
import MapKit

/// Synthetic simulator fixtures with isolated storage and no live sensor or Health delivery.
enum VisualCaptureFixtures {
    enum Activity {
        static let identifier = "00000000-0000-0000-0000-000000000301"
        static let label = "SAMPLE RUN · UI FIXTURE"
        static let startUnix: TimeInterval = 1_700_000_000
        static let wallSeconds = 1_800
        static let activeSeconds = 1_500
        static let pauseSeconds = 600..<900
        static let missingHeartRateSeconds = 1_140..<1_200
        static let missingGPSSeconds = 1_230..<1_260
        static let heartRates = [132, 144, 156]
        static let provenance = "Synthetic UI fixture using WorkoutSession/WorkoutMetrics constructor patterns from GPSRunExportTests. Fixed timestamps and synthetic values; no participant or hardware data. Optional coordinates are a generated track near the public 0°, 0° origin."
    }

    /// The caller must additionally require design-preview mode. This factory
    /// independently requires an explicit opt-in and the visual-capture flag.
    /// Route is omitted by default so screenshot capture does not depend on
    /// Apple map tiles; enable it explicitly for route-presentation checks.
    static func savedActivity(captureMode: Bool, includeSyntheticRoute: Bool = false) -> WorkoutSession? {
        guard captureMode, StrapMotion.capturingFixture,
              let identifier = UUID(uuidString: Activity.identifier) else { return nil }

        let start = Date(timeIntervalSince1970: Activity.startUnix)
        let heartRate: [WorkoutExportHeartRate] = stride(from: 0, to: Activity.wallSeconds, by: 20)
            .filter { !Activity.pauseSeconds.contains($0) && !Activity.missingHeartRateSeconds.contains($0) }
            .map { offset in
                WorkoutExportHeartRate(unix: Activity.startUnix + Double(offset),
                    bpm: Activity.heartRates[(offset / 20) % Activity.heartRates.count])
            }

        let route: [WorkoutRoutePoint]
        if includeSyntheticRoute {
            route = stride(from: 0, through: Activity.wallSeconds, by: 10)
                .filter { !Activity.pauseSeconds.contains($0) && !Activity.missingGPSSeconds.contains($0) }
                .map { offset in
                    let activeOffset = offset < Activity.pauseSeconds.lowerBound
                        ? offset : offset - Activity.pauseSeconds.count
                    return WorkoutRoutePoint(latitude: 0,
                        longitude: Double(activeOffset) * 0.000018,
                        unix: Activity.startUnix + Double(offset), accuracyMeters: 4, heartRate: nil)
                }
        } else {
            route = []
        }

        return WorkoutSession(
            id: identifier,
            activityKind: "run",
            activityLabel: Activity.label,
            startedAt: start,
            endedAt: start.addingTimeInterval(Double(Activity.wallSeconds)),
            phase: .saved,
            metrics: WorkoutMetrics(
                elapsedSeconds: Activity.activeSeconds,
                distanceMeters: 3_000,
                averageHeartRate: 144,
                maximumHeartRate: 156,
                calories: 210,
                activityStrain: 8.2,
                splits: [
                    WorkoutSplit(index: 1, distanceMeters: 1_000, elapsedSeconds: 500, averageHeartRate: 144),
                    WorkoutSplit(index: 2, distanceMeters: 1_000, elapsedSeconds: 500, averageHeartRate: 144),
                    WorkoutSplit(index: 3, distanceMeters: 1_000, elapsedSeconds: 500, averageHeartRate: 144)
                ],
                steps: 4_100,
                cadenceSPM: 164,
                stepsAreEstimated: false
            ),
            route: route,
            hasGPS: includeSyntheticRoute,
            exportHeartRate: heartRate,
            exportPauses: [WorkoutExportPause(
                start: start.addingTimeInterval(Double(Activity.pauseSeconds.lowerBound)),
                end: start.addingTimeInterval(Double(Activity.pauseSeconds.upperBound))
            )]
        )
    }

    #if targetEnvironment(simulator)
    /// Read-only synthetic history for the real saved-activity sheet.
    /// The shared UUID intentionally appears in two independent archives.
    struct SavedHistory: Equatable {
        let workouts: [WorkoutSession]
        let live: [LiveActivityRecord]
        let now: Date
        let timeZone: TimeZone

        var calendar: Calendar {
            var value = Calendar(identifier: .gregorian)
            value.locale = Locale(identifier: "en_US")
            value.timeZone = timeZone
            return value
        }
    }

    static func savedHistory() -> SavedHistory {
        let process = ProcessInfo.processInfo
        let arguments = process.arguments
        precondition(StrapMotion.capturingFixture
                     && arguments.contains("--visual-capture")
                     && arguments.contains("--design-preview")
                     && arguments.contains("--preview-activity")
                     && arguments.contains("--activity-history-fixture")
                     && !arguments.contains("--no-design-preview")
                     && !arguments.contains("--activity-live-fixture")
                     && !arguments.contains("--activity-countdown-fixture"),
                     "Saved history requires an isolated visual-preview simulator")
        guard let zone = process.environment["TZ"],
              ["UTC", "Asia/Kolkata"].contains(zone),
              let timeZone = TimeZone(identifier: zone) else {
            preconditionFailure("Saved history fixture requires its explicit time zone")
        }
        let sameID = UUID(uuidString: Activity.identifier)!
        func workout(_ id: UUID, _ unix: TimeInterval, _ kind: String, _ label: String) -> WorkoutSession {
            let start = Date(timeIntervalSince1970: unix)
            return WorkoutSession(id: id, activityKind: kind, activityLabel: label,
                                  startedAt: start, endedAt: start.addingTimeInterval(1_800),
                                  phase: .saved,
                                  metrics: WorkoutMetrics(elapsedSeconds: 1_500, distanceMeters: 3_000,
                                                          averageHeartRate: 144, maximumHeartRate: 156))
        }
        // Fixed UTC instants: Sunday's 23:30 becomes Monday in Kolkata;
        // November 30 at 20:00 is December 1 in Kolkata, but not in UTC.
        let sunday: TimeInterval = 1_796_599_800
        let sharedLive = LiveActivityRecord(id: sameID, dateKey: "2026-12-06",
            startedUnix: Int(sunday), endedUnix: Int(sunday) + 900,
            meanHR: 120, maxHR: 150, beats: 180, hrv: .empty, zoneSeconds: [0, 900, 0, 0, 0])
        return SavedHistory(workouts: [
            workout(sameID, sunday, ActivityKind.run.rawValue, Activity.label),
            workout(UUID(uuidString: "00000000-0000-0000-0000-000000000302")!,
                    1_796_068_800, ActivityKind.cycling.rawValue, "Boundary ride fixture"),
            workout(UUID(uuidString: "00000000-0000-0000-0000-000000000303")!,
                    1_790_856_000, "fixture_legacy_sport", "Legacy saved sport"),
            workout(UUID(uuidString: "00000000-0000-0000-0000-000000000304")!,
                    1_733_054_400, ActivityKind.walk.rawValue, "Archived walk fixture")
        ], live: [sharedLive],
           now: Date(timeIntervalSince1970: 1_798_632_000), timeZone: timeZone)
    }

    /// Called only by the lazy StateObject initializer. Never seed ordinary
    /// defaults, the shared recorder, or an actual user's archive.
    static func savedHistoryRecorder(_ fixture: SavedHistory) -> WorkoutRecorder {
        precondition(fixture == savedHistory(), "Unexpected history fixture")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-history-fixture-" + UUID().uuidString, isDirectory: true)
        let history = WorkoutHistory(defaults: nil, directory: directory)
        for session in fixture.workouts {
            let saved = history.save(session)
            precondition(saved, "Could not seed isolated history")
        }
        precondition(history.all() == fixture.workouts, "Isolated history readback failed")
        return WorkoutRecorder(history: history, now: { fixture.now },
                               exportRunToHealth: false, notifyStrava: { _, _ in })
    }

    static var liveWorkoutRegion: MKCoordinateRegion {
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 37.7696, longitude: -122.4752),
                           latitudinalMeters: 1550, longitudinalMeters: 1550)
    }

    static func liveWorkoutRecorder() -> WorkoutRecorder {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return WorkoutRecorder(history: WorkoutHistory(defaults: nil, directory: directory),
                               now: { Date(timeIntervalSince1970: Activity.startUnix) },
                               exportRunToHealth: false)
    }

    static func startLiveWorkout(_ recorder: WorkoutRecorder, activity: ActivityKind) {
        recorder.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60,
                               sex: .male, heightCm: 180, age: 32)
        recorder.start(activity: activity, trackRoute: false)
        let start = Date(timeIntervalSince1970: Activity.startUnix)
        for second in 0...452 {
            let bpm = 150 + Int(12 * sin(Double(second) / 17) + 4 * sin(Double(second) / 5))
            recorder.addHeartRateSample(bpm, observedAt: start.addingTimeInterval(Double(second)))
        }
        recorder.setElapsedForTesting(452)
        let corners = [
            CLLocation(latitude: 37.7677, longitude: -122.4718),
            CLLocation(latitude: 37.7692, longitude: -122.4737),
            CLLocation(latitude: 37.7695, longitude: -122.4767),
            CLLocation(latitude: 37.7703, longitude: -122.4791)
        ]
        recorder.setVisualCaptureRoute(corners)
    }
    #endif
}
#endif
