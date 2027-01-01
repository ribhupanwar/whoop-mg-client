import MapKit
import SwiftUI
import WatchKit

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() {
        #if DEBUG && targetEnvironment(simulator)
        guard WatchVisualCaptureConfiguration.current == nil else { return }
        #endif
        DispatchQueue.main.async { WatchWorkout.shared.recover() }
    }
}

@main
struct StrapWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup { root }
    }

    @ViewBuilder private var root: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let configuration = WatchVisualCaptureConfiguration.current {
            WatchVisualCaptureView(configuration: configuration)
        } else {
            liveRoot
        }
        #else
        liveRoot
        #endif
    }

    private var liveRoot: some View {
        NavigationStack { WatchRunView(workout: .shared) }
            .task { WatchWorkout.shared.activate() }
            .onReceive(NotificationCenter.default.publisher(for: .watchRouteReceived)) { _ in
                WatchWorkout.shared.reloadRoute()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { WatchWorkout.shared.activate() }
            }
    }
}

struct WatchRunView: View {
    @ObservedObject var workout: WatchWorkout
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var confirmingFinish = false
    @State private var selectedTargetDistance = WatchFinishPrediction.raceDistances[0]
    @State private var showCachedBasemap = false

    @AppStorage("watch.coach.splits") private var speakSplits = true
    @AppStorage("watch.coach.splitFrequency") private var splitFrequencyRaw = WatchVoiceCoachPolicy.SplitFrequency.every1km.rawValue
    @AppStorage("watch.coach.navigation") private var speakNavigation = true
    @AppStorage("watch.coach.pace") private var targetPace = 360
    @AppStorage("watch.coach.paceAlerts") private var speakPace = false
    @AppStorage("watch.coach.zoneAlerts") private var speakZones = false
    @AppStorage("watch.coach.finishPrediction") private var speakFinishPrediction = true
    @AppStorage("watch.coach.fuelMinutes") private var fuelIntervalMinutes = 0
    @AppStorage("watch.coach.intervalWork") private var intervalWorkSeconds = 0
    @AppStorage("watch.coach.intervalRest") private var intervalRestSeconds = 0
    @AppStorage("watch.coach.quietMode") private var quietMode = false
    @AppStorage("watch.coach.readiness") private var readinessRaw = WatchReadinessTier.unspecified.rawValue
    @AppStorage("watch.coach.maximumHR") private var maximumHR = 0
    @AppStorage("watch.coach.restingHR") private var restingHR = 0
    @AppStorage("watch.coach.language") private var language = "en-US"
    @AppStorage("watch.ui.batterySaver") private var forceBatterySaver = false
    @State private var stravaClientId = WatchWorkout.shared.authorizedStravaCredentials()?.clientId ?? ""
    @State private var stravaClientSecret = WatchWorkout.shared.authorizedStravaCredentials()?.clientSecret ?? ""
    @State private var stravaAccessToken = WatchWorkout.shared.authorizedStravaCredentials()?.accessToken ?? ""
    @State private var stravaRefreshToken = WatchWorkout.shared.authorizedStravaCredentials()?.refreshToken ?? ""

    var body: some View {
        Group {
            if let run = workout.run, run.phase != .finished {
                WatchRunPager {
                    metricsPage(run).tag(0)
                    physiologyPage(run).tag(1)
                    navigationPage(run).tag(2)
                    pacingAndGhostPage(run).tag(3)
                    controlsPage(run).tag(4)
                }
                .confirmationDialog("Save this run?", isPresented: $confirmingFinish) {
                    Button("Finish and Save") { workout.finish() }
                    Button("Cancel", role: .cancel) {}
                }
            } else {
                startPage
            }
        }
        .background((isLuminanceReduced ? Color.black : WatchStyle.canvas).ignoresSafeArea())
        .tint(WatchStyle.accent)
        .onChange(of: isLuminanceReduced) { _, reduced in
            workout.refreshBatteryPolicy(isLuminanceReduced: reduced)
        }
        .onChange(of: forceBatterySaver) { _, _ in
            workout.refreshBatteryPolicy(isLuminanceReduced: isLuminanceReduced)
        }
    }

    private var startPage: some View {
        let routeText = workout.route.map { route in
            let elevation = route.hasElevation ? " · +\(Int(route.elevationGainMeters))m" : ""
            return String(format: "%.1f km%@", route.totalDistanceMeters / 1000, elevation)
        }
        let spokenRoute = workout.route.map { route in
            let elevation = route.hasElevation ? " · +\(Int(route.elevationGainMeters))m" : ""
            return String(format: "Route, %.1f kilometers%@", route.totalDistanceMeters / 1000, elevation)
        }
        let summary = workout.lastSummary.map { summary in
            WatchSummaryPresentation(
                distance: String(format: "%.2f km", summary.distanceMeters / 1000),
                duration: clock(summary.elapsedSeconds),
                cardiacDrift: summary.cardiacDriftPercent.map { String(format: "Cardiac drift: %.1f%%", $0) },
                personalRecords: summary.brokenPRs.isEmpty ? nil : "New PRs: \(summary.brokenPRs.joined(separator: ", "))",
                coachingNote: summary.coachingNote)
        }
        let retryUpload: Bool
        if case .failed = workout.stravaState { retryUpload = true } else { retryUpload = false }
        return TimelineView(.periodic(from: .now, by: 5)) { context in
            let gps = WatchGPSReadiness.evaluate(fix: workout.signalFix, now: context.date)
            WatchStartPage(
            presentation: WatchStartPresentation(
                retrySave: workout.run != nil, busy: workout.busy,
                batteryMode: workout.batteryPolicy.mode, route: routeText, spokenRoute: spokenRoute,
                status: workout.status, summary: summary,
                uploadStatus: workout.stravaState.label, retryUpload: retryUpload,
                gpsLabel: workout.gpsIssue ?? (workout.preparingGPS ? "Searching GPS" : gps.label),
                gpsReady: workout.gpsIssue == nil && gps == .locked,
                preparingGPS: workout.preparingGPS),
            startOrRetry: { if workout.run != nil { workout.deliver() } else { workout.start() } },
            retryUpload: { workout.retryStravaUpload() },
            routePreview: { navigationPage(nil) }, coaching: { coachingSettings },
            prepareGPS: { workout.prepareGPS() })
        }
    }

    private var coachingSettings: some View {
        Form {
            Section("AirPods & Audio") {
                Text(workout.airPodsConnected ? "AirPods / BT Audio Connected" : "Watch Speaker (pair AirPods)")
                    .font(WatchTypography.caption).foregroundStyle(workout.airPodsConnected ? WatchStyle.positive : WatchStyle.secondary)
                Toggle("Quiet Mode (Haptics Only)", isOn: $quietMode)
                Toggle("Splits", isOn: $speakSplits)
                Picker("Split Freq", selection: $splitFrequencyRaw) {
                    Text("1 km").tag(WatchVoiceCoachPolicy.SplitFrequency.every1km.rawValue)
                    Text("5 min").tag(WatchVoiceCoachPolicy.SplitFrequency.every5min.rawValue)
                    Text("10 min").tag(WatchVoiceCoachPolicy.SplitFrequency.every10min.rawValue)
                    Text("Off").tag(WatchVoiceCoachPolicy.SplitFrequency.off.rawValue)
                }
                Toggle("Navigation", isOn: $speakNavigation)
                Toggle("Pace Alerts", isOn: $speakPace)
                Stepper("Target \(clock(Double(targetPace)))/km",
                        value: $targetPace, in: 180...900, step: 15)
                Toggle("Zone Alerts", isOn: $speakZones)
                Toggle("Finish Est. Cues", isOn: $speakFinishPrediction)
                Picker("Fuel Reminder", selection: $fuelIntervalMinutes) {
                    Text("Off").tag(0)
                    Text("Every 20m").tag(20)
                    Text("Every 30m").tag(30)
                    Text("Every 45m").tag(45)
                }
                Picker("Intervals", selection: $intervalWorkSeconds) {
                    Text("Off").tag(0)
                    Text("60s / 60s").tag(60)
                    Text("120s / 60s").tag(120)
                    Text("180s / 60s").tag(180)
                }
                .onChange(of: intervalWorkSeconds) { _, val in
                    intervalRestSeconds = val > 0 ? 60 : 0
                }
                Picker("Language", selection: $language) {
                    Text("English").tag("en-US")
                    Text("Hindi").tag("hi-IN")
                }
            }
            Section("Physiology & Readiness") {
                Picker("Readiness", selection: $readinessRaw) {
                    ForEach(WatchReadinessTier.allCases, id: \.rawValue) { tier in
                        Text(tier.label).tag(tier.rawValue)
                    }
                }
                Stepper(restingHR == 0 ? "Set Resting HR" : "RHR \(restingHR)",
                        value: Binding(get: { restingHR == 0 ? 55 : restingHR },
                                       set: { restingHR = $0 }), in: 35...110)
                Stepper(maximumHR == 0 ? "Set Max HR" : "Max HR \(maximumHR)",
                        value: Binding(get: { maximumHR == 0 ? 185 : maximumHR },
                                       set: { maximumHR = $0 }), in: 100...230)
            }
            Section("Strava Direct Upload") {
                NavigationLink("Strava OAuth") { stravaSettings }
                Text(workout.stravaState.label).font(WatchTypography.caption).foregroundStyle(.secondary)
            }
            Section("Sensor Provenance") {
                Text("GPS: \(workout.provenance.gpsSource)").font(WatchTypography.caption)
                Text("HR: \(workout.provenance.heartRateSource)").font(WatchTypography.caption)
                Text("Cadence: \(workout.provenance.cadenceSource)").font(WatchTypography.caption)
                Text("WHOOP 5.0 Watch BLE: \(workout.provenance.whoopWatchBleStatus)")
                    .font(WatchTypography.caption).foregroundStyle(.secondary)
            }
            Section("Battery") {
                Toggle("Battery Saver", isOn: $forceBatterySaver)
            }
        }
        .navigationTitle("Coach & Anchors")
    }

    private var stravaSettings: some View {
        Form {
            Section("Personal Strava App (Keychain)") {
                TextField("Client ID", text: $stravaClientId)
                SecureField("Client Secret (optional)", text: $stravaClientSecret)
                SecureField("Access Token", text: $stravaAccessToken)
                SecureField("Refresh Token", text: $stravaRefreshToken)
                Button("Save to Keychain") {
                    let creds = WatchStravaCredentials(
                        clientId: stravaClientId,
                        clientSecret: stravaClientSecret,
                        accessToken: stravaAccessToken,
                        refreshToken: stravaRefreshToken,
                        expiresAtUnix: Date().timeIntervalSince1970 + 3_600,
                        grantedScope: "activity:write,activity:read_all",
                        consentGranted: true,
                        consentedAtUnix: Date().timeIntervalSince1970
                    )
                    workout.replaceStravaAuthorization(creds)
                }
                Button("Revoke & Clear Credentials", role: .destructive) {
                    workout.revokeStravaAuthorization()
                    stravaClientId = ""
                    stravaClientSecret = ""
                    stravaAccessToken = ""
                    stravaRefreshToken = ""
                }
                Text("Strava API v3 requires your personal Client Secret (or an owner-hosted HTTPS token broker). Tokens remain in Watch Keychain only. Watch and iPhone share canonical upload receipts to avoid duplicate activities.")
                    .font(WatchTypography.caption)
            }
        }
        .navigationTitle("Strava OAuth")
    }

    // MARK: - Page 1: Primary Run Cockpit

    private func metricsPage(_ run: WatchRun) -> some View {
        TimelineView(.periodic(from: .now, by: workout.batteryPolicy.uiRefreshSeconds)) { context in
            let elapsed = run.elapsed(at: context.date)
            let gps = WatchGPSReadiness.evaluate(fix: workout.signalFix, now: context.date)
            let livePace = (gps == .locked || gps == .fair) ? (workout.smoothedPace ?? run.currentPace) : nil
            WatchMetricsPage(presentation: WatchMetricsPresentation(
                paused: run.phase == .paused, restored: workout.wasCrashRestored,
                batteryMode: workout.batteryPolicy.mode,
                elapsed: clock(elapsed), distance: String(format: "%.2f km", run.distance / 1000),
                pace: pace(livePace),
                averagePace: pace(run.distance >= 100 ? elapsed * 1000 / run.distance : nil),
                heartRate: workout.liveHeartRate(at: context.date).map { "\(Int($0)) bpm" },
                gps: gps, dimmed: isLuminanceReduced))
        }
    }

    // MARK: - Page 2: Physiology & Qualified Effort

    private func physiologyPage(_ run: WatchRun) -> some View {
        TimelineView(.periodic(from: .now, by: workout.batteryPolicy.uiRefreshSeconds)) { context in
        let heartRate = workout.liveHeartRate(at: context.date)
        ScrollView {
            VStack(alignment: .leading, spacing: WatchStyle.compactSpacing) {
                pageTitle("Effort")
                metric("Heart Rate", heartRate.map { "\(Int($0)) bpm" } ?? "—", prominent: true)
                if heartRate == nil {
                    Text(run.phase == .paused ? "Paused" : "Waiting for fresh Apple Watch heart rate. Check fit and Health access.")
                        .font(WatchTypography.caption)
                        .foregroundStyle(WatchStyle.secondary)
                }
                if let bpm = heartRate, maximumHR > 0 {
                    let zone = WatchCoaching.zone(bpm: bpm, maximum: maximumHR)
                    metric("Heart Rate Zone", "\(zone) / 5")
                    ProgressView(value: Double(zone), total: 5)
                        .tint(zoneColor(zone))
                        .accessibilityHidden(true)
                }
                metricPair {
                    metric("Calories", run.calories.map { "\(Int($0)) kcal" } ?? "—")
                    metric("Cadence", workout.liveCadence(at: context.date).map { "\(Int($0)) spm" } ?? "—")
                }
                if let strain = run.qualifiedStrain {
                    metric("Qualified Strain", String(format: "%.1f / 21", strain))
                } else {
                    metric("Qualified Strain", "—")
                    Text("Requires heart-rate samples and resting and maximum heart-rate settings.")
                        .font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

        }

    // MARK: - Page 3: Route & Navigation

    private func navigationPage(_ run: WatchRun?) -> some View {
        let breadcrumbs = run?.segments ?? []
        let course = workout.route?.segments ?? []
        let backToStart = workout.returnToStart
            ? WatchBackToStart.evaluate(breadcrumbs: breadcrumbs, currentFix: workout.fix)
            : nil

        return ScrollView {
            VStack(alignment: .leading, spacing: WatchStyle.compactSpacing) {
                pageTitle("Route")
                if workout.isOffRoute, let off = workout.routeProgress?.offRouteMeters {
                    statusBadge("Off route · \(Int(off)) m", icon: "exclamationmark.triangle.fill",
                                tint: WatchStyle.caution)
                } else if let turn = workout.upcomingTurn {
                    statusBadge("\(turnTitle(turn.direction)) in \(Int(turn.distanceMeters)) m",
                                icon: turnIcon(turn.direction), tint: WatchStyle.positive)
                }

                if course.isEmpty && breadcrumbs.allSatisfy(\.isEmpty) {
                    Text("Import a GPX route in STRAP on iPhone.")
                        .font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                } else if showCachedBasemap {
                    CachedMapOverlayView(course: backToStart?.retraceSegments ?? course,
                                         breadcrumbs: backToStart == nil ? breadcrumbs : [],
                                         currentFix: workout.fix)
                        .frame(height: WatchStyle.mapHeight)
                        .clipShape(RoundedRectangle(cornerRadius: WatchStyle.radius))
                    Text("Basemap uses cached tiles. Route geometry is available offline.")
                        .font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                } else {
                    RouteDrawing(course: backToStart?.retraceSegments ?? course,
                                 breadcrumbs: backToStart == nil ? breadcrumbs : [],
                                 turns: workout.returnToStart ? [] : (workout.route?.effectiveTurns() ?? []),
                                 currentFix: workout.fix)
                        .frame(height: WatchStyle.mapHeight)
                    Text("Offline route")
                        .font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                }

                if let progress = workout.routeProgress, !workout.returnToStart {
                    metric("Remaining", String(format: "%.2f km", progress.remainingMeters / 1000))
                }

                if let bts = backToStart {
                    HStack(spacing: WatchStyle.compactSpacing) {
                        Image(systemName: "location.north.fill")
                            .rotationEffect(.degrees(bts.bearingDegrees))
                        Text(bts.arrived ? "Arrived at Start" : "\(Int(bts.distanceToStartMeters)) m to start")
                    }
                    .font(WatchTypography.captionStrong).foregroundStyle(WatchStyle.positive)
                }

                if !course.isEmpty || !breadcrumbs.allSatisfy(\.isEmpty) {
                    Toggle("Basemap (if cached)", isOn: $showCachedBasemap)
                        .font(WatchTypography.caption)
                }
                if breadcrumbs.contains(where: { !$0.isEmpty }) && workout.fix != nil {
                    Button(workout.returnToStart ? "Follow Route" : "Back to Start") {
                        workout.returnToStart.toggle()
                    }
                    .font(WatchTypography.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Page 4: Race Ghost, Finish Prediction & Terrain GAP

    private func pacingAndGhostPage(_ run: WatchRun) -> some View {
        TimelineView(.periodic(from: .now, by: workout.batteryPolicy.uiRefreshSeconds)) { context in
            let elapsed = run.elapsed(at: context.date)
            let gps = WatchGPSReadiness.evaluate(fix: workout.signalFix, now: context.date)
            let livePace = (gps == .locked || gps == .fair) ? (workout.smoothedPace ?? run.currentPace) : nil
            let ghost = WatchRaceGhost.evaluate(distanceMeters: run.distance,
                                                elapsedSeconds: elapsed,
                                                targetPaceSecondsPerKm: Double(targetPace))
            let gap = WatchTerrainPacing.gradeAdjustedPace(
                paceSecondsPerKm: livePace,
                distanceMeters: workout.recentElevationDistanceMeters,
                elevationDeltaMeters: workout.recentElevationDeltaMeters
            )
            let projected = WatchFinishPrediction.projectedActiveSeconds(
                distanceMeters: run.distance,
                activeSeconds: elapsed,
                targetMeters: selectedTargetDistance
            )
            let remaining = WatchFinishPrediction.remainingActiveSeconds(
                distanceMeters: run.distance,
                activeSeconds: elapsed,
                targetMeters: selectedTargetDistance
            )

            ScrollView {
                VStack(alignment: .leading, spacing: WatchStyle.compactSpacing) {
                    pageTitle("Pacing")
                    if let ghost {
                        let absSec = Int(abs(ghost.deltaSeconds))
                        let sign = ghost.isAhead ? "-" : "+"
                        let label = ghost.isAhead ? "Ahead of Ghost" : "Behind Ghost"
                        metric(label, "\(sign)\(clock(Double(absSec))) (\(Int(abs(ghost.deltaMeters))) m)")
                    } else {
                        metric("Race Ghost", "—")
                        Text("Requires at least 100 m and 20 sec of recorded running.")
                            .font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                    }

                    metric("Grade-Adjusted Pace", gap.map { "\(pace($0)) / km" } ?? "—")

                    Picker("Target", selection: $selectedTargetDistance) {
                        Text("5K").tag(5_000.0)
                        Text("10K").tag(10_000.0)
                        Text("Half").tag(21_097.5)
                        Text("Full").tag(42_195.0)
                    }
                    .pickerStyle(.navigationLink)
                    .font(WatchTypography.caption)

                    if let projected, let remaining {
                        metricPair {
                            metric("Est. Finish", clock(projected), spokenLabel: "Estimated finish duration")
                            metric("Remaining", clock(remaining), spokenLabel: "Estimated remaining time")
                        }
                    } else {
                        Text("Estimate requires at least 500 m and 60 sec of running toward the selected distance.")
                            .font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Page 5: Controls & Battery

    private func controlsPage(_ run: WatchRun) -> some View {
        WatchControlsPage(
            presentation: WatchControlsPresentation(
                running: run.phase == .running, canResume: workout.canResume,
                batteryMode: workout.batteryPolicy.mode, status: workout.status),
            forceBatterySaver: $forceBatterySaver,
            pause: { workout.pause() }, resume: { workout.resume() },
            finish: { confirmingFinish = true })
    }

    // MARK: - Helpers

    private func pageTitle(_ title: String) -> some View {
        Text(title)
            .font(WatchTypography.heading)
            .foregroundStyle(WatchStyle.text)
            .accessibilityAddTraits(.isHeader)
    }

    private func statusBadge(_ title: String, icon: String, tint: Color) -> some View {
        Label(title, systemImage: icon)
            .font(WatchTypography.captionStrong)
            .foregroundStyle(tint)
            .padding(.horizontal, WatchStyle.spacing)
            .padding(.vertical, WatchStyle.compactSpacing)
            .background(tint.opacity(0.16), in: Capsule())
    }

    private func metricPair<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: WatchStyle.compactSpacing))
            : AnyLayout(HStackLayout(alignment: .top, spacing: WatchStyle.spacing))
        return layout { content() }
    }

    private func metric(_ label: String, _ value: String, prominent: Bool = false,
                        spokenLabel: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(WatchTypography.captionStrong)
                .foregroundStyle(WatchStyle.secondary)
            Text(value)
                .font(WatchTypography.metric(prominent))
                .foregroundStyle(WatchStyle.text)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel ?? label)
        .accessibilityValue(value == "—" ? "Unavailable" : value)
    }

    private func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1, 2: return WatchStyle.accent
        case 3: return WatchStyle.positive
        case 4: return WatchStyle.caution
        default: return WatchStyle.critical
        }
    }

    private func turnIcon(_ dir: WatchRoute.Turn.Direction) -> String {
        switch dir {
        case .left: return "arrow.turn.up.left"
        case .right: return "arrow.turn.up.right"
        case .straight: return "arrow.up"
        }
    }

    private func turnTitle(_ dir: WatchRoute.Turn.Direction) -> String {
        switch dir {
        case .left: return "Left"
        case .right: return "Right"
        case .straight: return "Straight"
        }
    }

    private func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func pace(_ seconds: Double?) -> String { seconds.map(clock) ?? "—" }
}

enum WatchStyle {
    static let canvas = color(StrapDesign.Palette.canvas)
    static let surface = color(StrapDesign.Palette.surface)
    static let text = color(StrapDesign.Palette.text)
    static let secondary = color(StrapDesign.Palette.secondary)
    static let accent = color(StrapDesign.Palette.accent)
    static let positive = color(StrapDesign.Palette.positive)
    static let caution = color(StrapDesign.Palette.caution)
    static let critical = color(StrapDesign.Palette.critical)
    static let spacing = StrapDesign.Layout.itemSpacing
    static let compactSpacing = StrapDesign.Layout.compactSpacing
    static let radius = StrapDesign.Layout.cardRadius
    static let mapHeight: CGFloat = 86

    private static func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255,
              green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, opacity: 1)
    }
}

private struct CachedMapOverlayView: View {
    let course: [[WatchFix]]
    let breadcrumbs: [[WatchFix]]
    let currentFix: WatchFix?

    var body: some View {
        Map {
            ForEach(Array(course.enumerated()), id: \.offset) { _, segment in
                if segment.count >= 2 {
                    MapPolyline(coordinates: segment.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    })
                    .stroke(WatchStyle.accent, lineWidth: 3)
                }
            }
            ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { _, segment in
                if segment.count >= 2 {
                    MapPolyline(coordinates: segment.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    })
                    .stroke(WatchStyle.positive, lineWidth: 3)
                }
            }
            if let currentFix {
                Annotation("Latest GPS fix", coordinate: CLLocationCoordinate2D(latitude: currentFix.latitude,
                                                                               longitude: currentFix.longitude)) {
                    Circle().fill(WatchStyle.text).frame(width: 8, height: 8)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat))
    }
}

private struct RouteDrawing: View {
    let course: [[WatchFix]]
    let breadcrumbs: [[WatchFix]]
    let turns: [WatchRoute.Turn]
    let currentFix: WatchFix?

    var body: some View {
        Canvas { context, size in
            var points = (course + breadcrumbs).flatMap { $0 }
            if let currentFix { points.append(currentFix) }
            guard let origin = points.first else { return }
            let longitudeScale = max(0.01, cos(origin.latitude * .pi / 180))
            func project(_ point: WatchFix) -> CGPoint {
                let delta = (point.longitude - origin.longitude + 540)
                    .truncatingRemainder(dividingBy: 360) - 180
                return CGPoint(x: delta * longitudeScale, y: origin.latitude - point.latitude)
            }
            let projected = points.map(project)
            let minX = projected.map(\.x).min() ?? 0
            let minY = projected.map(\.y).min() ?? 0
            let width = (projected.map(\.x).max() ?? 0) - minX
            let height = (projected.map(\.y).max() ?? 0) - minY
            let scale = min((size.width - 14) / max(width, 0.00001),
                            (size.height - 14) / max(height, 0.00001))
            func pixel(_ point: WatchFix) -> CGPoint {
                let p = project(point)
                return CGPoint(x: (p.x - minX - width / 2) * scale + size.width / 2,
                               y: (p.y - minY - height / 2) * scale + size.height / 2)
            }
            for (segments, color) in [(course, WatchStyle.accent), (breadcrumbs, WatchStyle.positive)] {
                for segment in segments {
                    guard let first = segment.first else { continue }
                    var path = Path()
                    path.move(to: pixel(first))
                    for point in segment.dropFirst() { path.addLine(to: pixel(point)) }
                    context.stroke(path, with: .color(color), lineWidth: 2.5)
                }
            }
            for turn in turns {
                let p = pixel(turn.point)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)),
                             with: .color(WatchStyle.caution))
            }
            if let start = course.first?.first ?? breadcrumbs.first?.first {
                let p = pixel(start)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)),
                             with: .color(WatchStyle.positive))
            }
            if let currentFix {
                let p = pixel(currentFix)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)),
                             with: .color(WatchStyle.text))
            }
        }
        .background(WatchStyle.surface, in: RoundedRectangle(cornerRadius: WatchStyle.radius))
        .accessibilityLabel("Offline route geometry and GPS breadcrumbs")
    }
}
