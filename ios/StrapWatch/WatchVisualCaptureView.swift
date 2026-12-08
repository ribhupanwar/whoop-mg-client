#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import WatchKit

// This entry exists only in Debug simulator builds and requires an explicit
// capture switch plus a known fixture. It never creates the live workout owner.
struct WatchVisualCaptureConfiguration {
    enum Fixture: String, CaseIterable {
        case prestart
        case recording
        case recordingSensors = "recording-sensors"
        case staleGPS = "stale-gps"
        case staleGPSSensors = "stale-gps-sensors"
        case missingHeartRate = "missing-heart-rate"
        case pausedControls = "paused-controls"
        case lastSummary = "last-summary"
        case saveRetry = "save-retry"
    }

    let fixture: Fixture

    static let current: Self? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--watch-visual-capture") else { return nil }
        guard let index = arguments.firstIndex(of: "--watch-fixture"),
              arguments.indices.contains(index + 1),
              let fixture = Fixture(rawValue: arguments[index + 1]) else {
            fatalError("Watch visual capture requires an explicit known fixture")
        }
        return Self(fixture: fixture)
    }()
}

struct WatchVisualCaptureView: View {
    let configuration: WatchVisualCaptureConfiguration
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var batterySaver = false
    @State private var lastAction = ""

    private var fixture: WatchVisualCaptureConfiguration.Fixture { configuration.fixture }

    var body: some View {
        GeometryReader { geometry in
            NavigationStack {
                content
                    .background(WatchStyle.canvas.ignoresSafeArea())
                    .tint(WatchStyle.accent)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Text("SAMPLE")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 3))
                                .allowsHitTesting(false)
                        }
                    }
            }
            .preferredColorScheme(.dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            .transaction { $0.animation = nil }
            .task {
                // Allow native layout and the shared page's initial scroll to
                // complete. CI waits for this receipt before taking the PNG.
                try? await Task.sleep(for: .seconds(1))
                writeReadyReceipt(size: geometry.size, safeAreaInsets: geometry.safeAreaInsets)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch fixture {
        case .prestart, .lastSummary, .saveRetry:
            WatchStartPage(
                presentation: startPresentation,
                startOrRetry: { lastAction = "Sample action" },
                retryUpload: { lastAction = "Sample upload retry" },
                routePreview: { Text("Sample route destination") },
                coaching: { Text("Sample coach destination") },
                initialScrollTarget: fixture == .lastSummary ? "watch.start.summary" : nil)
        case .pausedControls, .recording, .recordingSensors, .staleGPS, .staleGPSSensors, .missingHeartRate:
            WatchRunPager(initialPage: fixture == .pausedControls ? 4 : 0) {
                WatchMetricsPage(presentation: metricsPresentation,
                                 initialScrollTarget: showsSensors ? "watch.metrics.sensors" : nil)
                    .tag(0)
                Color.clear.tag(1)
                Color.clear.tag(2)
                Color.clear.tag(3)
                WatchControlsPage(
                    presentation: WatchControlsPresentation(
                        running: false, canResume: true, batteryMode: .normal,
                        status: lastAction.isEmpty ? "Paused" : lastAction),
                    forceBatterySaver: $batterySaver,
                    pause: { lastAction = "Sample pause" },
                    resume: { lastAction = "Sample resume" },
                    finish: { lastAction = "Sample finish" })
                    .tag(4)
            }
        }
    }

    private var showsSensors: Bool {
        [.recordingSensors, .staleGPSSensors, .missingHeartRate].contains(fixture)
    }

    private var metricsPresentation: WatchMetricsPresentation {
        let stale = fixture == .staleGPS || fixture == .staleGPSSensors
        return WatchMetricsPresentation(
            paused: false, restored: false, batteryMode: .normal,
            elapsed: "24:36", distance: "4.20 km", pace: stale ? "—" : "5:51",
            averagePace: "5:51", heartRate: fixture == .missingHeartRate ? nil : "148 bpm",
            gps: stale ? .stale : .locked, dimmed: false)
    }

    private var startPresentation: WatchStartPresentation {
        let summary: WatchSummaryPresentation? = fixture == .lastSummary
            ? WatchSummaryPresentation(distance: "5.00 km", duration: "29:15",
                                       cardiacDrift: nil, personalRecords: nil,
                                       coachingNote: "Steady effort across this run.")
            : nil
        return WatchStartPresentation(
            retrySave: fixture == .saveRetry, busy: false, batteryMode: .normal,
            route: nil, spokenRoute: nil,
            status: fixture == .saveRetry ? "Save pending. Retry when ready." : "",
            summary: summary, uploadStatus: "Strava not configured", retryUpload: false)
    }

    private func writeReadyReceipt(size: CGSize, safeAreaInsets: EdgeInsets) {
        let values: [String: Any]
        switch fixture {
        case .recording, .recordingSensors, .staleGPS, .staleGPSSensors, .missingHeartRate:
            let presentation = metricsPresentation
            values = ["pace": presentation.pace, "heart_rate": presentation.heartRate ?? "Unavailable",
                      "gps": presentation.gps.label, "elapsed": presentation.elapsed,
                      "scroll_target": showsSensors ? "watch.metrics.sensors" : "top"]
        case .pausedControls:
            values = ["phase": "paused", "resume_available": true]
        case .prestart:
            values = ["primary_action": "Start Run", "route": "No GPX route loaded"]
        case .lastSummary:
            values = ["distance": "5.00 km", "duration": "29:15", "scroll_target": "watch.start.summary"]
        case .saveRetry:
            values = ["primary_action": "Retry Save", "status": "Save pending. Retry when ready."]
        }
        let receipt: [String: Any] = [
            "fixture": fixture.rawValue,
            "sample": true,
            "mode": "debug-simulator-shared-production-presentation",
            "layout_points": ["width": Double(size.width), "height": Double(size.height)],
            "screen_points": ["width": Double(WKInterfaceDevice.current().screenBounds.width),
                              "height": Double(WKInterfaceDevice.current().screenBounds.height)],
            "screen_scale": Double(WKInterfaceDevice.current().screenScale),
            "safe_area_insets": ["top": Double(safeAreaInsets.top), "leading": Double(safeAreaInsets.leading),
                                 "bottom": Double(safeAreaInsets.bottom), "trailing": Double(safeAreaInsets.trailing)],
            "dynamic_type_size": String(describing: dynamicTypeSize),
            "values": values,
        ]
        do {
            let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("STRAPWatchVisualCapture", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .prettyPrinted])
                .write(to: directory.appendingPathComponent("ready.json"), options: .atomic)
        } catch {
            assertionFailure("Unable to write Watch capture readiness: \(error)")
        }
    }
}
#endif
