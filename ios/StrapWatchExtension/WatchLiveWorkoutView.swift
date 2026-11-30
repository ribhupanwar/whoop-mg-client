import SwiftUI
import MapKit

struct WatchLiveWorkoutView: View {
    @EnvironmentObject private var manager: WatchWorkoutManager
    @State private var workoutPage: WatchWorkoutPage = .metrics
    @State private var showControls = false
    @State private var showDiscardConfirm = false
    @State private var workoutClock = Date()
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    
    private var currentHR: Int? {
        manager.heartRate
    }
    
    var body: some View {
        ZStack(alignment: .top) {
            // Adaptive swipe pages
            TabView(selection: $workoutPage) {
                // PAGE 1: Primary Metrics (Strain, HR, Pace, Distance, Time, Calories, Cadence)
                WatchMetricsPage(
                    elapsedSeconds: manager.elapsedSeconds,
                    distanceMeters: manager.distanceMeters,
                    currentHR: currentHR,
                    avgHR: manager.currentSession?.metrics.averageHeartRate,
                    maxHR: manager.currentSession?.metrics.maximumHeartRate,
                    calories: manager.liveCalories,
                    activityStrain: manager.liveActivityStrain,
                    currentPace: manager.currentPace,
                    averagePace: manager.averagePace,
                    cadence: manager.cadence,
                    activityKind: ActivityKind(rawValue: manager.currentSession?.activityKind ?? "") ?? .run,
                    isConnected: manager.heartRate != nil,
                    isPaused: manager.phase == .paused,
                    gpsFixQuality: manager.gpsFixQuality,
                    batteryLevel: manager.batteryLevel,
                    batteryState: manager.batteryState
                )
                .tag(WatchWorkoutPage.metrics)
                
                // PAGE 2: Heart Rate Detail
                WatchHeartRatePage(
                    elapsedSeconds: manager.elapsedSeconds,
                    currentHR: currentHR,
                    avgHR: manager.currentSession?.metrics.averageHeartRate,
                    activityStrain: manager.liveActivityStrain,
                    calories: manager.liveCalories,
                    hrHistory: manager.heartRateHistory,
                    isConnected: manager.heartRate != nil,
                    isPaused: manager.phase == .paused,
                    maxHR: manager.profileMaxHR,
                    restingHR: manager.profileRestingHR
                )
                .tag(WatchWorkoutPage.heartRate)
                
                // PAGE 3: Map / Route
                WatchMapPage(
                    elapsedSeconds: manager.elapsedSeconds,
                    distanceMeters: manager.distanceMeters,
                    pace: formatPace(manager.currentPace),
                    route: manager.route,
                    importedRoute: manager.currentSession?.importedRoute,
                    mapPosition: .constant(.userLocation(fallback: .automatic)),
                    hasGPS: manager.gpsEnabled,
                    isPaused: manager.phase == .paused,
                    isOffRoute: manager.isOffRoute,
                    distanceToRoute: manager.distanceToRoute,
                    nextTurn: manager.nextTurn,
                    distanceToNextTurn: manager.distanceToNextTurn,
                    gpsFixQuality: manager.gpsFixQuality,
                    backToStart: manager.backToStartDirection()
                )
                .tag(WatchWorkoutPage.map)
                
                // PAGE 4: Race Ghost (if active)
                if manager.currentSession?.raceGhost != nil {
                    WatchRaceGhostPage(
                        elapsedSeconds: manager.elapsedSeconds,
                        distanceMeters: manager.distanceMeters,
                        currentPace: manager.currentPace,
                        averagePace: manager.averagePace,
                        raceGhost: manager.currentSession?.raceGhost,
                        activityKind: ActivityKind(rawValue: manager.currentSession?.activityKind ?? "") ?? .run
                    )
                    .tag(WatchWorkoutPage.raceGhost)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            
            // Timer header overlay
            WatchTimerHeader(
                elapsedSeconds: manager.elapsedSeconds,
                currentHR: currentHR,
                activityLabel: manager.currentSession?.activityLabel ?? "Run",
                activityIcon: ActivityKind(rawValue: manager.currentSession?.activityKind ?? "")?.icon ?? "figure.run",
                isPaused: manager.phase == .paused,
                gpsFixQuality: manager.gpsFixQuality,
                batteryLevel: manager.batteryLevel,
                onTap: { showControls = true }
            )
            .padding(.top, 4)
            .padding(.horizontal, 8)
        }
        .confirmationDialog("Workout Controls", isPresented: $showControls, titleVisibility: .visible) {
            if manager.phase == .recording {
                Button("Pause", role: .none) { manager.pause() }
            } else if manager.phase == .paused {
                Button("Resume", role: .none) { manager.resume() }
            }
            Button("End & Save", role: .none) { manager.stop(save: true) }
            Button("Discard", role: .destructive) { showDiscardConfirm = true }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(manager.phase == .paused ? "Workout paused" : "Workout in progress")
        }
        .confirmationDialog("Discard Workout?", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { manager.discard() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will permanently delete the current workout. This action cannot be undone.")
        }
        .onReceive(ticker) { date in
            workoutClock = date
            manager.tick()
        }
    }
    
    private func formatPace(_ pace: Double?) -> String? {
        guard let pace = pace, pace > 0, pace < 3600 else { return nil }
        return String(format: "%d:%02d /km", Int(pace) / 60, Int(pace) % 60)
    }
}

enum WatchWorkoutPage: Hashable {
    case metrics
    case heartRate
    case map
    case raceGhost
}

struct WatchTimerHeader: View {
    let elapsedSeconds: Int
    let currentHR: Int?
    let activityLabel: String
    let activityIcon: String
    let isPaused: Bool
    let gpsFixQuality: GPSFixQuality
    let batteryLevel: Float
    let onTap: () -> Void
    
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: activityIcon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color(red: 0.04, green: 0.60, blue: 0.94))
                Text(activityLabel.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                if let hr = currentHR {
                    HStack(spacing: 2) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                        Text("\(hr)")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                    }
                } else {
                    Text("HR —")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                // GPS indicator
                Image(systemName: gpsFixQuality.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(gpsFixQuality.color)
                // Battery
                Image(systemName: batteryIcon)
                    .font(.system(size: 11))
                    .foregroundStyle(batteryColor)
                Text(formatTime(elapsedSeconds))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(.primary)
                    .frame(width: 55, alignment: .trailing)
                if isPaused {
                    Text("II")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("watch.workout.timerHeader")
    }
    
    private var batteryIcon: String {
        switch batteryLevel {
        case 0..<0.2: return "battery.0"
        case 0.2..<0.5: return "battery.25"
        case 0.5..<0.8: return "battery.50"
        case 0.8..<0.95: return "battery.75"
        default: return "battery.100"
        }
    }
    
    private var batteryColor: Color {
        switch batteryLevel {
        case 0..<0.2: return .red
        case 0.2..<0.5: return .orange
        default: return .green
        }
    }
    
    private func formatTime(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%d:%02d", m, s)
        }
    }
}

// MARK: - Page 1: Primary Metrics

struct WatchMetricsPage: View {
    let elapsedSeconds: Int
    let distanceMeters: Double
    let currentHR: Int?
    let avgHR: Int?
    let maxHR: Int?
    let calories: Int?
    let activityStrain: Double?
    let currentPace: Double?
    let averagePace: Double?
    let cadence: Int?
    let activityKind: ActivityKind
    let isConnected: Bool
    let isPaused: Bool
    let gpsFixQuality: GPSFixQuality
    let batteryLevel: Float
    let batteryState: WKInterfaceDeviceBatteryState
    
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                // Strain Ring (compact for watch)
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 10)
                        .frame(width: 130, height: 130)
                    if let strain = activityStrain {
                        Circle()
                            .trim(from: 0, to: min(strain / 21.0, 1.0))
                            .stroke(
                                AngularGradient(
                                    gradient: Gradient(colors: [
                                        Color(red: 0.04, green: 0.60, blue: 0.94),
                                        Color(red: 0.07, green: 0.80, blue: 0.92)
                                    ]),
                                    center: .center
                                ),
                                style: StrokeStyle(lineWidth: 10, lineCap: .round)
                            )
                            .frame(width: 130, height: 130)
                            .rotationEffect(.degrees(-90))
                            .animation(.easeOut(duration: 1.0), value: strain)
                    }
                    VStack(spacing: 2) {
                        Image(systemName: activityKind.icon)
                            .font(.system(size: 22))
                            .foregroundStyle(Color(red: 0.04, green: 0.60, blue: 0.94))
                        Text(activityStrain.map { String(format: "%.1f", $0) } ?? "—")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.primary)
                        Text("STRAIN")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(0.5)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8)
                
                // Metrics Grid - 2x3 layout for watch
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    WatchMetricTile(
                        label: "HR",
                        value: currentHR.map { "\($0)" } ?? "—",
                        unit: "BPM",
                        color: .red,
                        icon: "heart.fill"
                    )
                    WatchMetricTile(
                        label: "PACE",
                        value: formatPace(currentPace) ?? "—",
                        unit: "/km",
                        color: .blue,
                        icon: "speedometer"
                    )
                    WatchMetricTile(
                        label: "DIST",
                        value: distanceMeters >= 100 ? String(format: "%.2f", distanceMeters / 1000) : "—",
                        unit: "km",
                        color: .green,
                        icon: "location.fill"
                    )
                    WatchMetricTile(
                        label: "CALS",
                        value: calories.map { "\($0)" } ?? "—",
                        unit: "kcal",
                        color: .orange,
                        icon: "flame.fill"
                    )
                    WatchMetricTile(
                        label: "CADENCE",
                        value: cadence.map { "\($0)" } ?? "—",
                        unit: "spm",
                        color: .purple,
                        icon: "figure.walk"
                    )
                    WatchMetricTile(
                        label: "AVG PACE",
                        value: formatPace(averagePace) ?? "—",
                        unit: "/km",
                        color: .blue,
                        icon: "chart.line.uptrend.xyaxis"
                    )
                }
                .padding(.horizontal, 8)
                
                // Status row
                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(isConnected ? Color.green : Color.red)
                            .frame(width: 6, height: 6)
                        Text(isConnected ? "HR" : "NO HR")
                            .font(.system(size: 9, weight: .medium))
                    }
                    if batteryLevel < 0.3 {
                        HStack(spacing: 2) {
                            Image(systemName: batteryIcon)
                                .font(.system(size: 9))
                            Text("\(Int(batteryLevel * 100))%")
                                .font(.system(size: 9, weight: .medium))
                        }
                        .foregroundStyle(batteryColor)
                    }
                    Spacer()
                    if isPaused {
                        Text("PAUSED")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                
                Spacer(minLength: 60)
            }
        }
        .background(Color(.systemBackground))
    }
    
    private var batteryIcon: String {
        switch batteryLevel {
        case 0..<0.2: return "battery.0"
        case 0.2..<0.5: return "battery.25"
        case 0.5..<0.8: return "battery.50"
        case 0.8..<0.95: return "battery.75"
        default: return "battery.100"
        }
    }
    
    private var batteryColor: Color {
        switch batteryLevel {
        case 0..<0.2: return .red
        case 0.2..<0.5: return .orange
        default: return .green
        }
    }
    
    private func formatPace(_ pace: Double?) -> String? {
        guard let pace = pace, pace > 0, pace < 3600 else { return nil }
        return String(format: "%d:%02d", Int(pace) / 60, Int(pace) % 60)
    }
}

struct WatchMetricTile: View {
    let label: String
    let value: String
    let unit: String
    let color: Color
    let icon: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(color)
                Text(label)
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.primary)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(unit)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Page 2: Heart Rate

struct WatchHeartRatePage: View {
    let elapsedSeconds: Int
    let currentHR: Int?
    let avgHR: Int?
    let activityStrain: Double?
    let calories: Int?
    let hrHistory: [WatchHeartRateSample]
    let isConnected: Bool
    let isPaused: Bool
    let maxHR: Double?
    let restingHR: Double?
    
    private var hrZone: HeartRateZone? {
        guard let hr = currentHR,
              let maxHR = maxHR,
              let restingHR = restingHR else { return nil }
        return HeartRateZone.zone(for: hr, maxHR: maxHR, restingHR: restingHR)
    }
    
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                // Large HR display
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 8)
                        .frame(width: 130, height: 130)
                    if let zone = hrZone {
                        Circle()
                            .trim(from: 0, to: 0.75)
                            .stroke(zone.color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .frame(width: 130, height: 130)
                            .rotationEffect(.degrees(-135))
                    }
                    VStack(spacing: 2) {
                        Text(currentHR.map { "\($0)" } ?? "—")
                            .font(.system(size: 42, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)
                        Text("BPM")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        if let zone = hrZone {
                            Text(zone.rawValue)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(zone.color)
                        }
                    }
                }
                .padding(.top, 8)
                
                // HR Zone strip
                HRZoneStrip(currentZone: hrZone)
                    .padding(.horizontal, 12)
                
                // HR Trend Chart
                if hrHistory.count > 1 {
                    WatchHRTrendChart(samples: hrHistory)
                        .frame(height: 100)
                        .padding(.horizontal, 12)
                }
                
                // Metrics
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    WatchMetricTile(
                        label: "AVG HR",
                        value: avgHR.map { "\($0)" } ?? "—",
                        unit: "BPM",
                        color: .red,
                        icon: "heart.fill"
                    )
                    WatchMetricTile(
                        label: "STRAIN",
                        value: activityStrain.map { String(format: "%.1f", $0) } ?? "—",
                        unit: "",
                        color: .blue,
                        icon: "chart.xyaxis.line"
                    )
                    WatchMetricTile(
                        label: "CALS",
                        value: calories.map { "\($0)" } ?? "—",
                        unit: "kcal",
                        color: .orange,
                        icon: "flame.fill"
                    )
                    WatchMetricTile(
                        label: "DURATION",
                        value: formatTime(elapsedSeconds),
                        unit: "",
                        color: .blue,
                        icon: "clock.fill"
                    )
                }
                .padding(.horizontal, 12)
                
                Spacer(minLength: 60)
            }
        }
        .background(Color(.systemBackground))
    }
    
    private func formatTime(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

enum HeartRateZone: String, CaseIterable {
    case recovery = "Recovery"
    case aerobic = "Aerobic"
    case tempo = "Tempo"
    case threshold = "Threshold"
    case vo2max = "VO₂ Max"
    
    var color: Color {
        switch self {
        case .recovery: return .blue
        case .aerobic: return .green
        case .tempo: return .yellow
        case .threshold: return .orange
        case .vo2max: return .red
        }
    }
    
    static func zone(for hr: Int, maxHR: Double = 190, restingHR: Double = 60) -> HeartRateZone? {
        let hrr = (Double(hr) - restingHR) / (maxHR - restingHR)
        switch hrr {
        case ..<0.60: return .recovery
        case 0.60..<0.70: return .aerobic
        case 0.70..<0.80: return .tempo
        case 0.80..<0.90: return .threshold
        case 0.90...1.0: return .vo2max
        default: return nil
        }
    }
}

struct HRZoneStrip: View {
    let currentZone: HeartRateZone?
    
    var body: some View {
        HStack(spacing: 0) {
            ForEach(HeartRateZone.allCases, id: \.self) { zone in
                Rectangle()
                    .fill(zone.color.opacity(currentZone == zone ? 1.0 : 0.3))
                    .frame(height: 6)
                    .overlay(
                        Text(zone.rawValue.prefix(2))
                            .font(.system(size: 6, weight: .bold))
                            .foregroundStyle(currentZone == zone ? .white : .clear)
                    )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

struct WatchHRTrendChart: View {
    let samples: [WatchHeartRateSample]
    
    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let validSamples = samples.suffix(1800) // Last 30 minutes
            
            if validSamples.count < 2 {
                Rectangle().fill(Color.clear)
            } else {
                let minHR = validSamples.map(\.bpm).min() ?? 40
                let maxHR = validSamples.map(\.bpm).max() ?? 200
                let hrRange = max(40, maxHR - minHR)
                
                Path { path in
                    for (index, sample) in validSamples.enumerated() {
                        let x = width * CGFloat(index) / CGFloat(validSamples.count - 1)
                        let y = height * (1 - CGFloat(sample.bpm - minHR) / CGFloat(hrRange))
                        if index == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(
                    LinearGradient(
                        colors: [Color(red: 0.04, green: 0.60, blue: 0.94), Color(red: 0.07, green: 0.80, blue: 0.92)],
                        startPoint: .leading, endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Page 3: Map

struct WatchMapPage: View {
    let elapsedSeconds: Int
    let distanceMeters: Double
    let pace: String?
    let route: [WatchRoutePoint]
    let importedRoute: [WatchRoutePoint]?
    @Binding var mapPosition: MapCameraPosition
    let hasGPS: Bool
    let isPaused: Bool
    let isOffRoute: Bool
    let distanceToRoute: Double
    let nextTurn: WatchTurnGuidance?
    let distanceToNextTurn: Double
    let gpsFixQuality: GPSFixQuality
    let backToStart: (bearing: Double, distance: Double)?
    
    var body: some View {
        ZStack {
            if hasGPS && route.count >= 2 {
                Map(position: $mapPosition) {
                    // Imported route (planned)
                    if let importedRoute = importedRoute, importedRoute.count >= 2 {
                        MapPolyline(coordinates: importedRoute.map { $0.coordinate })
                            .stroke(Color.gray.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
                    }
                    // Actual route
                    MapPolyline(coordinates: route.map { $0.coordinate })
                        .stroke(Color(red: 0.04, green: 0.60, blue: 0.94), lineWidth: 3)
                    UserAnnotation()
                }
                .mapControls { MapCompass() }
            } else {
                // No GPS or insufficient route points
                VStack(spacing: 10) {
                    Image(systemName: hasGPS ? "location.slash" : "map")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text(hasGPS ? "Recording route..." : "GPS Disabled")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Route will appear when GPS fixes are available")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground))
            }
            
            // Off-route warning overlay
            if isOffRoute {
                VStack {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text("OFF ROUTE")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.red)
                        Text("\(Int(distanceToRoute))m")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.red)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.9), in: Capsule())
                    .padding(.top, 40)
                    Spacer()
                }
            }
            
            // Next turn guidance
            if let nextTurn = nextTurn, distanceToNextTurn > 0, distanceToNextTurn < 500 {
                VStack {
                    Spacer()
                    HStack {
                        Image(systemName: nextTurn.direction.icon)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("TURN \(nextTurn.direction.rawValue.uppercased())")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.primary)
                            Text("in \(Int(distanceToNextTurn))m")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 60)
                }
            }
            
            // Stats overlay
            VStack {
                Spacer()
                HStack(spacing: 12) {
                    WatchMapStat(label: "DIST", value: distanceMeters >= 100 ? String(format: "%.2f", distanceMeters / 1000) : "—", unit: "km")
                    WatchMapStat(label: "PACE", value: pace ?? "—", unit: "/km")
                    WatchMapStat(label: "TIME", value: formatTime(elapsedSeconds), unit: "")
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                
                // Back to start indicator
                if let backToStart = backToStart {
                    HStack(spacing: 4) {
                        Image(systemName: "location.fill")
                            .font(.system(size: 11))
                        Text("START: \(Int(backToStart.distance))m")
                            .font(.system(size: 10, weight: .medium))
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10))
                            .rotationEffect(.degrees(backToStart.bearing))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 8)
                }
            }
        }
        .background(Color(.systemBackground))
    }
    
    private func formatTime(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

struct WatchMapStat: View {
    let label: String
    let value: String
    let unit: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 8, weight: .bold))
                .tracking(0.5)
                .foregroundStyle(.secondary)
            HStack(spacing: 1) {
                Text(value)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.primary)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Page 4: Race Ghost

struct WatchRaceGhostPage: View {
    let elapsedSeconds: Int
    let distanceMeters: Double
    let currentPace: Double?
    let averagePace: Double?
    let raceGhost: WatchRaceGhost?
    let activityKind: ActivityKind
    
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Ghost progress ring
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 10)
                        .frame(width: 130, height: 130)
                    if let ghost = raceGhost {
                        Circle()
                            .trim(from: 0, to: ghost.currentProgress)
                            .stroke(
                                ghost.isAhead ? Color.green : Color.red,
                                style: StrokeStyle(lineWidth: 10, lineCap: .round)
                            )
                            .frame(width: 130, height: 130)
                            .rotationEffect(.degrees(-90))
                            .animation(.easeOut(duration: 1.0), value: ghost.currentProgress)
                        
                        // Target marker
                        Circle()
                            .stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [2, 4]))
                            .frame(width: 130, height: 130)
                            .rotationEffect(.degrees(-90))
                    }
                    VStack(spacing: 2) {
                        Image(systemName: "flag.checkered")
                            .font(.system(size: 22))
                            .foregroundStyle(Color(red: 0.04, green: 0.60, blue: 0.94))
                        if let ghost = raceGhost {
                            Text("\(Int(ghost.currentProgress * 100))%")
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(.primary)
                            Text("GHOST")
                                .font(.system(size: 9, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 8)
                
                // Status
                if let ghost = raceGhost {
                    HStack(spacing: 16) {
                        VStack(spacing: 2) {
                            Text(ghost.isAhead ? "AHEAD" : "BEHIND")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(ghost.isAhead ? .green : .red)
                            Text(formatTimeDelta(abs(ghost.timeDeltaSeconds)))
                                .font(.system(size: 18, weight: .bold, design: .monospaced))
                                .foregroundStyle(ghost.isAhead ? .green : .red)
                        }
                        .frame(maxWidth: .infinity)
                        
                        VStack(spacing: 2) {
                            Text("TARGET")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(formatTime(ghost.targetDurationSeconds))
                                .font(.system(size: 18, weight: .bold, design: .monospaced))
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        
                        VStack(spacing: 2) {
                            Text("PROJECTED")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                            if let projected = ghost.projectedFinishTime {
                                Text(projected, style: .timer)
                                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.primary)
                            } else {
                                Text("--:--:--")
                                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 8)
                }
                
                // Pace guidance
                if let ghost = raceGhost, let avgPace = averagePace, let targetPace = targetPace(for: ghost) {
                    VStack(spacing: 4) {
                        Text("REQUIRED PACE")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(.secondary)
                        Text(formatPace(targetPace) ?? "—")
                            .font(.system(size: 24, weight: .bold, design: .monospaced))
                            .foregroundStyle(currentPace.map { $0 <= targetPace } ?? false ? .green : .red)
                        Text("Current: \(formatPace(currentPace) ?? "—")")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 16)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 8)
                }
                
                // Terrain-aware pacing hint
                if let ghost = raceGhost, ghost.route != nil {
                    VStack(spacing: 4) {
                        Text("TERRAIN PACING")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(.secondary)
                        Text("Elevation-aware pacing not yet available")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 16)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 8)
                }
                
                Spacer(minLength: 60)
            }
        }
        .background(Color(.systemBackground))
    }
    
    private func targetPace(for ghost: WatchRaceGhost) -> Double? {
        guard ghost.targetDistanceMeters > 0, ghost.targetDurationSeconds > 0 else { return nil }
        return Double(ghost.targetDurationSeconds) / (ghost.targetDistanceMeters / 1000)
    }
    
    private func formatPace(_ pace: Double?) -> String? {
        guard let pace = pace, pace > 0, pace < 3600 else { return nil }
        return String(format: "%d:%02d /km", Int(pace) / 60, Int(pace) % 60)
    }
    
    private func formatTime(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
    
    private func formatTimeDelta(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }
}