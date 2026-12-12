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
