import MapKit
import SwiftUI
import WatchKit

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() {
        DispatchQueue.main.async { WatchWorkout.shared.recover() }
    }
}

@main
struct StrapWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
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
}

struct WatchRunView: View {
    @ObservedObject var workout: WatchWorkout
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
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
    @State private var stravaClientId = WatchStravaKeychain.load()?.clientId ?? ""
    @State private var stravaClientSecret = WatchStravaKeychain.load()?.clientSecret ?? ""
    @State private var stravaAccessToken = WatchStravaKeychain.load()?.accessToken ?? ""
    @State private var stravaRefreshToken = WatchStravaKeychain.load()?.refreshToken ?? ""

    private let accent = Color(red: 0.67, green: 1, blue: 0.38)

    var body: some View {
        Group {
            if let run = workout.run, run.phase != .finished {
                TabView {
                    metricsPage(run)
                    physiologyPage(run)
                    navigationPage(run)
                    pacingAndGhostPage(run)
                    controlsPage(run)
                }
                .tabViewStyle(.page)
                .confirmationDialog("Save this run?", isPresented: $confirmingFinish) {
                    Button("Finish and Save") { workout.finish() }
                    Button("Cancel", role: .cancel) {}
                }
            } else {
                startPage
            }
        }
        .background(Color.black)
        .onChange(of: isLuminanceReduced) { _, reduced in
            workout.refreshBatteryPolicy(isLuminanceReduced: reduced)
        }
        .onChange(of: forceBatterySaver) { _, _ in
            workout.refreshBatteryPolicy(isLuminanceReduced: isLuminanceReduced)
        }
    }

    private var startPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Outdoor Run").font(.headline.weight(.bold)).foregroundStyle(.white)
                    Spacer()
                    batteryPill
                }
                if workout.run != nil {
                    Button("Retry Save") { workout.deliver() }
                        .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                        .disabled(workout.busy)
                } else {
                    Button("Start Run", systemImage: "play.fill") { workout.start() }
                        .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                        .disabled(workout.busy)
                    if let route = workout.route {
                        let km = route.totalDistanceMeters / 1000.0
                        let elev = route.hasElevation ? " · +\(Int(route.elevationGainMeters))m" : ""
                        Text(String(format: "Route: %.1f km%@", km, elev))
                            .font(.caption2).foregroundStyle(.cyan)
                    } else {
                        Text("No GPX route loaded").font(.caption2).foregroundStyle(.secondary)
                    }
                    NavigationLink("Route Preview") { navigationPage(nil) }
                    NavigationLink("Coach & Anchors") { coachingSettings }
                }
                if !workout.status.isEmpty {
                    Text(workout.status).font(.caption2).foregroundStyle(.orange)
                }
                if let summary = workout.lastSummary {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("LAST RUN SUMMARY").font(.caption2.weight(.bold)).foregroundStyle(accent)
                        Text(String(format: "%.2f km · %@", summary.distanceMeters / 1000, clock(summary.elapsedSeconds)))
                            .font(.caption.weight(.semibold)).foregroundStyle(.white)
                        if let drift = summary.cardiacDriftPercent {
                            Text(String(format: "Cardiac drift: %.1f%%", drift))
                                .font(.caption2).foregroundStyle(.cyan)
                        }
                        if !summary.brokenPRs.isEmpty {
                            Text("New PRs: \(summary.brokenPRs.joined(separator: ", "))")
                                .font(.caption2.weight(.bold)).foregroundStyle(.yellow)
                        }
                        Text(summary.coachingNote).font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(6)
                    .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 8))
                }
                HStack(spacing: 4) {
                    Text(workout.stravaState.label).font(.caption2).foregroundStyle(.secondary)
                    if case .failed = workout.stravaState {
                        Button("Retry") { workout.retryStravaUpload() }.font(.caption2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var coachingSettings: some View {
        Form {
            Section("AirPods & Audio") {
                Text(workout.airPodsConnected ? "AirPods / BT Audio Connected" : "Watch Speaker (pair AirPods)")
                    .font(.caption2).foregroundStyle(workout.airPodsConnected ? accent : .secondary)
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
                Text(workout.stravaState.label).font(.caption2).foregroundStyle(.secondary)
            }
            Section("Sensor Provenance") {
                Text("GPS: \(workout.provenance.gpsSource)").font(.caption2)
                Text("HR: \(workout.provenance.heartRateSource)").font(.caption2)
                Text("Cadence: \(workout.provenance.cadenceSource)").font(.caption2)
                Text("WHOOP 5.0 Watch BLE: \(workout.provenance.whoopWatchBleStatus)")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Section("Battery") {
                Toggle("Battery Saver", isOn: $forceBatterySaver)
            }
        }
        .navigationTitle("Coach & Anchors")
    }

    private var stravaSettings: some View {
        Form {
            Section("STRAP-Owned Strava App") {
                TextField("Client ID", text: $stravaClientId)
                SecureField("Client Secret", text: $stravaClientSecret)
                SecureField("Access Token", text: $stravaAccessToken)
                SecureField("Refresh Token", text: $stravaRefreshToken)
                Button("Save to Keychain") {
                    let creds = WatchStravaCredentials(
                        clientId: stravaClientId,
                        clientSecret: stravaClientSecret,
                        accessToken: stravaAccessToken,
                        refreshToken: stravaRefreshToken,
                        expiresAtUnix: Date().timeIntervalSince1970 + 3_600
                    )
                    try? WatchStravaKeychain.save(creds)
                    workout.retryStravaUpload()
                }
                Button("Clear Credentials", role: .destructive) {
                    WatchStravaKeychain.clear()
                    stravaClientId = ""
                    stravaClientSecret = ""
                    stravaAccessToken = ""
                    stravaRefreshToken = ""
                }
            }
        }
        .navigationTitle("Strava OAuth")
    }

    // MARK: - Page 1: Primary Run Cockpit

    private func metricsPage(_ run: WatchRun) -> some View {
        TimelineView(.periodic(from: .now, by: workout.batteryPolicy.uiRefreshSeconds)) { context in
            let elapsed = run.elapsed(at: context.date)
            let gps = WatchGPSReadiness.evaluate(fix: workout.fix, now: context.date)
            let livePace = (gps == .locked || gps == .fair) ? (workout.smoothedPace ?? run.currentPace) : nil
            VStack(alignment: .leading, spacing: 4) {
                statusHeader(gps: gps, phase: run.phase)
                if workout.wasCrashRestored {
                    Text("Restored interrupted run")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                }
                metric(run.phase == .paused ? "PAUSED" : "ELAPSED", clock(elapsed))
                metric("DISTANCE", String(format: "%.2f km", run.distance / 1000))
                HStack {
                    metric("PACE /KM", pace(livePace))
                    Spacer()
                    metric("AVG /KM", pace(run.distance >= 100 ? elapsed * 1000 / run.distance : nil))
                }
                if !isLuminanceReduced {
                    HStack(spacing: 8) {
                        Label(run.heartRate.map { "\(Int($0))" } ?? "—", systemImage: "heart.fill")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.red)
                        Spacer()
                        Text(gps.label).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Page 2: Physiology & Qualified Effort

    private func physiologyPage(_ run: WatchRun) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                metric("HEART RATE", run.heartRate.map { "\(Int($0)) bpm" } ?? "—")
                if let bpm = run.heartRate, maximumHR > 0 {
                    let zone = WatchCoaching.zone(bpm: bpm, maximum: maximumHR)
                    metric("HR ZONE", "\(zone) / 5")
                    ProgressView(value: Double(zone), total: 5).tint(zoneColor(zone))
                }
                HStack {
                    metric("CALORIES", run.calories.map { "\(Int($0)) kcal" } ?? "—")
                    Spacer()
                    metric("CADENCE", run.cadenceSpm.map { "\(Int($0)) spm" } ?? "—")
                }
                if let strain = run.qualifiedStrain {
                    metric("QUALIFIED STRAIN", String(format: "%.1f / 21", strain))
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("STRAIN").font(.caption2.weight(.semibold)).foregroundStyle(accent)
                        Text("Unqualified (set RHR/MaxHR)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
            VStack(alignment: .leading, spacing: 5) {
                if workout.isOffRoute, let off = workout.routeProgress?.offRouteMeters {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("Off route · \(Int(off)) m")
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color.orange, in: Capsule())
                } else if let turn = workout.upcomingTurn {
                    HStack(spacing: 4) {
                        Image(systemName: turnIcon(turn.direction))
                        Text("\(turnTitle(turn.direction)) in \(Int(turn.distanceMeters)) m")
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(accent, in: Capsule())
                }

                if course.isEmpty && breadcrumbs.allSatisfy(\.isEmpty) {
                    Text("Import a GPX route in STRAP on iPhone.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if showCachedBasemap {
                    CachedMapOverlayView(course: backToStart?.retraceSegments ?? course,
                                         breadcrumbs: backToStart == nil ? breadcrumbs : [],
                                         currentFix: workout.fix)
                        .frame(height: 86)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    Text("Basemap requires cached tiles; geometry is offline")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                } else {
                    RouteDrawing(course: backToStart?.retraceSegments ?? course,
                                 breadcrumbs: backToStart == nil ? breadcrumbs : [],
                                 turns: workout.returnToStart ? [] : (workout.route?.effectiveTurns() ?? []),
                                 currentFix: workout.fix)
                        .frame(height: 86)
                    Text("Offline route geometry")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }

                if let progress = workout.routeProgress, !workout.returnToStart {
                    Text(String(format: "Remaining: %.2f km", progress.remainingMeters / 1000))
                        .font(.caption2).foregroundStyle(.cyan)
                }

                if let bts = backToStart {
                    HStack(spacing: 4) {
                        Image(systemName: "location.north.fill")
                            .rotationEffect(.degrees(bts.bearingDegrees))
                        Text(bts.arrived ? "Arrived at Start" : "\(Int(bts.distanceToStartMeters)) m to start")
                    }
                    .font(.caption2.weight(.semibold)).foregroundStyle(accent)
                }

                if !course.isEmpty || !breadcrumbs.allSatisfy(\.isEmpty) {
                    Toggle("Basemap (if cached)", isOn: $showCachedBasemap)
                        .font(.caption2)
                }
                if breadcrumbs.contains(where: { !$0.isEmpty }) && workout.fix != nil {
                    Button(workout.returnToStart ? "Follow Route" : "Back to Start") {
                        workout.returnToStart.toggle()
                    }
                    .font(.caption2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Page 4: Race Ghost, Finish Prediction & Terrain GAP

    private func pacingAndGhostPage(_ run: WatchRun) -> some View {
        TimelineView(.periodic(from: .now, by: workout.batteryPolicy.uiRefreshSeconds)) { context in
            let elapsed = run.elapsed(at: context.date)
            let ghost = WatchRaceGhost.evaluate(distanceMeters: run.distance,
                                                elapsedSeconds: elapsed,
                                                targetPaceSecondsPerKm: Double(targetPace))
            let gap = WatchTerrainPacing.gradeAdjustedPace(
                paceSecondsPerKm: workout.smoothedPace ?? run.currentPace,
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
                VStack(alignment: .leading, spacing: 6) {
                    if let ghost {
                        let absSec = Int(abs(ghost.deltaSeconds))
                        let sign = ghost.isAhead ? "-" : "+"
                        let label = ghost.isAhead ? "AHEAD OF GHOST" : "BEHIND GHOST"
                        metric(label, "\(sign)\(clock(Double(absSec))) (\(Int(abs(ghost.deltaMeters)))m)")
                    } else {
                        metric("RACE GHOST", "Need ≥100m & 20s")
                    }

                    metric("TERRAIN GAP", gap.map { "\(pace($0))/km" } ?? "— (no elev)")

                    Picker("Target", selection: $selectedTargetDistance) {
                        Text("5K").tag(5_000.0)
                        Text("10K").tag(10_000.0)
                        Text("Half").tag(21_097.5)
                        Text("Full").tag(42_195.0)
                    }
                    .pickerStyle(.navigationLink)
                    .font(.caption2)

                    if let projected, let remaining {
                        HStack {
                            metric("FINISH", clock(projected))
                            Spacer()
                            metric("REM", clock(remaining))
                        }
                    } else {
                        Text("Finish est. needs ≥500m & 60s")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Page 5: Controls & Battery

    private func controlsPage(_ run: WatchRun) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                if run.phase == .running {
                    Button("Pause", systemImage: "pause.fill") { workout.pause() }
                        .tint(.orange)
                } else if workout.canResume {
                    Button("Resume", systemImage: "play.fill") { workout.resume() }
                        .tint(accent)
                }
                Button("Finish", systemImage: "stop.fill", role: .destructive) {
                    confirmingFinish = true
                }
                Toggle("Battery Saver", isOn: $forceBatterySaver)
                    .font(.caption2)
                if !workout.status.isEmpty {
                    Text(workout.status).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Helpers

    private func statusHeader(gps: WatchGPSReadiness, phase: WatchRun.Phase) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(gps == .locked ? accent : gps == .fair ? Color.yellow : Color.orange)
                .frame(width: 7, height: 7)
            Text(phase == .paused ? "PAUSED" : "LIVE")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(phase == .paused ? .orange : accent)
            Spacer()
            batteryPill
        }
    }

    private var batteryPill: some View {
        let modeText: String = {
            switch workout.batteryPolicy.mode {
            case .normal: return ""
            case .saver: return "SAVER"
            case .ambient: return "AOD"
            }
        }()
        return Group {
            if !modeText.isEmpty {
                Text(modeText)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.yellow, in: Capsule())
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(accent)
            Text(value).font(.title3.weight(.heavy).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.55)
        }
        .accessibilityElement(children: .combine)
    }

    private func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1, 2: return .cyan
        case 3: return accent
        case 4: return .orange
        default: return .red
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
                    .stroke(.cyan, lineWidth: 3)
                }
            }
            ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { _, segment in
                if segment.count >= 2 {
                    MapPolyline(coordinates: segment.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    })
                    .stroke(.green, lineWidth: 3)
                }
            }
            if let currentFix {
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: currentFix.latitude,
                                                                  longitude: currentFix.longitude)) {
                    Circle().fill(.white).frame(width: 8, height: 8)
                }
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
            for (segments, color) in [(course, Color.cyan), (breadcrumbs, Color.green)] {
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
                             with: .color(.yellow))
            }
            if let start = course.first?.first ?? breadcrumbs.first?.first {
                let p = pixel(start)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)),
                             with: .color(.green))
            }
            if let last = currentFix ?? breadcrumbs.last?.last ?? course.first?.first {
                let p = pixel(last)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)),
                             with: .color(.white))
            }
        }
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityLabel("Offline route geometry and GPS breadcrumbs")
    }
}
