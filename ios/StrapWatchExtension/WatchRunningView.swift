import SwiftUI
import MapKit

struct WatchRunningView: View {
    @StateObject private var recorder = WatchRunningRecorder.shared
    @State private var currentPage: WatchRunningPage = .pace
    @State private var timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    @Environment(\.scenePhase) private var scenePhase
    
    var body: some View {
        ZStack {
            TabView(selection: $currentPage) {
                PacePage(recorder: recorder)
                    .tag(WatchRunningPage.pace)
                
                HeartRatePage(recorder: recorder)
                    .tag(WatchRunningPage.heartRate)
                
                MapPage(recorder: recorder)
                    .tag(WatchRunningPage.map)
                
                StrainPage(recorder: recorder)
                    .tag(WatchRunningPage.strain)
                
                SplitsPage(recorder: recorder)
                    .tag(WatchRunningPage.splits)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            // watchOS manages the page indicator; .always is iOS-only.
            .digitalCrownRotation(
                Binding(
                    get: { Double(currentPage.rawValue) },
                    set: { newValue in
                        let pageIndex = Int(newValue.rounded())
                        if let page = WatchRunningPage(rawValue: pageIndex) {
                            currentPage = page
                        }
                    }
                ),
                from: 0,
                through: Double(WatchRunningPage.allCases.count - 1),
                by: 1,
                sensitivity: .high,
                isContinuous: false,
                isHapticFeedbackEnabled: true
            )
            
            VStack {
                TimerHeader(
                    elapsed: recorder.metrics.elapsedSeconds,
                    phase: recorder.phase,
                    status: recorder.status
                )
                Spacer()
                ControlsOverlay(recorder: recorder)
            }
        }
        .onReceive(timer) { _ in
            recorder.tick()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background && recorder.phase == .recording {
                // App backgrounded during recording - persist crash state
            }
        }
        .navigationBarHidden(true)
    }
}

// MARK: - Timer Header

private struct TimerHeader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let elapsed: Int
    let phase: WorkoutPhase
    let status: String
    
    var body: some View {
        HStack {
            Text(formatTime(elapsed))
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundColor(phase == .paused ? .orange : .white)
            Spacer()
            if phase == .paused {
                Image(systemName: "pause.circle.fill")
                    .foregroundColor(.orange)
            } else if phase == .recording {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                    .opacity(0.5)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1).repeatForever(), value: phase)
            }
            Text(status)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal)
        .padding(.top, 4)
    }
    
    private func formatTime(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Controls Overlay

private struct ControlsOverlay: View {
    @ObservedObject var recorder: WatchRunningRecorder
    @State private var showEndConfirm = false
    
    var body: some View {
        HStack(spacing: 20) {
            if recorder.phase == .recording {
                Button(action: { recorder.pause() }) {
                    Image(systemName: "pause.fill")
                        .font(.title2)
                        .frame(width: 50, height: 50)
                        .background(Color.orange)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                
                Button(action: { showEndConfirm = true }) {
                    Image(systemName: "xmark")
                        .font(.title2)
                        .frame(width: 50, height: 50)
                        .background(Color.red)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .alert("End Workout?", isPresented: $showEndConfirm) {
                    Button("Save", role: .none) { recorder.stop(save: true) }
                    Button("Discard", role: .destructive) { recorder.stop(save: false) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Save this run to HealthKit or discard it?")
                }
            } else if recorder.phase == .paused {
                Button(action: { recorder.resume() }) {
                    Image(systemName: "play.fill")
                        .font(.title2)
                        .frame(width: 50, height: 50)
                        .background(Color.green)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                
                Button(action: { showEndConfirm = true }) {
                    Image(systemName: "xmark")
                        .font(.title2)
                        .frame(width: 50, height: 50)
                        .background(Color.red)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .alert("End Workout?", isPresented: $showEndConfirm) {
                    Button("Save", role: .none) { recorder.stop(save: true) }
                    Button("Discard", role: .destructive) { recorder.stop(save: false) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Save this run to HealthKit or discard it?")
                }
            }
        }
        .padding(.bottom, 8)
    }
}

// MARK: - Pace Page

private struct PacePage: View {
    @ObservedObject var recorder: WatchRunningRecorder
    
    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 2) {
                Text("PACE")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Text(recorder.metrics.currentPace ?? "--:-- /km")
                    .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                    .foregroundColor(.green)
            }
            
            Divider()
            
            HStack(spacing: 20) {
                MetricColumn(label: "AVG", value: recorder.metrics.averagePace ?? "--:--", unit: "/km")
                MetricColumn(label: "DIST", value: String(format: "%.2f", recorder.metrics.distanceMeters / 1000), unit: "km")
            }
            
            if recorder.metrics.hasGPS {
                HStack(spacing: 4) {
                    Image(systemName: "location.fill")
                        .foregroundColor(.green)
                    Text(String(format: "±%.0fm", recorder.metrics.gpsAccuracy ?? 0))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "location.slash")
                        .foregroundColor(.orange)
                    Text("No GPS")
                        .font(.caption2)
                        .foregroundColor(.orange)
                }
            }
        }
        .padding()
    }
}

// MARK: - Heart Rate Page

private struct HeartRatePage: View {
    @ObservedObject var recorder: WatchRunningRecorder
    
    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 2) {
                Text("HEART RATE")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Text(recorder.metrics.currentHR.map { "\($0)" } ?? "--")
                    .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                    .foregroundColor(.red)
                Text("bpm")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            Divider()
            
            HStack(spacing: 20) {
                if let avg = recorder.metrics.averageHeartRate {
                    MetricColumn(label: "AVG", value: "\(avg)", unit: "bpm")
                }
                if let max = recorder.metrics.maximumHeartRate {
                    MetricColumn(label: "MAX", value: "\(max)", unit: "bpm")
                }
            }
            
            if let zones = heartRateZones {
                HStack(spacing: 2) {
                    ForEach(zones.indices, id: \.self) { index in
                        let zone = zones[index]
                        Rectangle()
                            .fill(Color(hex: zone.color))
                            .frame(height: 6)
                            .overlay(
                                Text("\(zone.index)")
                                    .font(.system(size: 6))
                                    .foregroundColor(.white)
                            )
                    }
                }
                .frame(height: 6)
                .cornerRadius(3)
            }
        }
        .padding()
    }
    
    private var heartRateZones: [HRZone]? {
        guard let resting = recorder.profileRestingHR,
              let max = recorder.profileMaxHR else { return nil }
        return Karvonen.zones(restingHR: resting, maxHR: max)
    }
}

// MARK: - Map Page

private struct MapPage: View {
    @ObservedObject var recorder: WatchRunningRecorder
    @State private var mapPosition: MapCameraPosition = .automatic
    
    var body: some View {
        Map(position: $mapPosition) {
            ForEach(recorder.route.indices, id: \.self) { index in
                let loc = recorder.route[index]
                Annotation("", coordinate: loc.coordinate) {
                    Circle()
                        .fill(index == recorder.route.count - 1 ? Color.blue : Color.blue.opacity(0.4))
                        .frame(width: index == recorder.route.count - 1 ? 12 : 6, height: index == recorder.route.count - 1 ? 12 : 6)
                }
            }
            
            if recorder.route.count >= 2 {
                MapPolyline(coordinates: recorder.route.map { $0.coordinate })
                    .stroke(Color.blue, lineWidth: 3)
            }
        }
        .mapStyle(.standard)
        .mapControls {
            MapCompass()
        }
        .onAppear {
            updateMapPosition()
        }
        .onChange(of: recorder.route.count) { _, _ in
            updateMapPosition()
        }
    }
    
    private func updateMapPosition() {
        guard let last = recorder.route.last else { return }
        mapPosition = .region(MKCoordinateRegion(
            center: last.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
        ))
    }
}

// MARK: - Strain Page

private struct StrainPage: View {
    @ObservedObject var recorder: WatchRunningRecorder
    
    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 2) {
                Text("STRAIN")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Text(recorder.metrics.activityStrain.map { String(format: "%.1f", $0) } ?? "--")
                    .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                    .foregroundColor(strainColor)
            }
            
            Divider()
            
            HStack(spacing: 20) {
                MetricColumn(label: "CAL", value: recorder.metrics.calories.map { "\($0)" } ?? "--", unit: "kcal")
                MetricColumn(label: "TRIMP", value: String(format: "%.0f", recorder.activityTRIMP), unit: "")
            }
            
            if let strain = recorder.metrics.activityStrain {
                ProgressView(value: min(strain / 21.0, 1.0))
                    .progressViewStyle(.linear)
                    .tint(strainColor)
            }
        }
        .padding()
    }
    
    private var strainColor: Color {
        guard let strain = recorder.metrics.activityStrain else { return .primary }
        switch strain {
        case 0..<7: return .green
        case 7..<14: return .orange
        default: return .red
        }
    }
}

// MARK: - Splits Page

private struct SplitsPage: View {
    @ObservedObject var recorder: WatchRunningRecorder
    
    var body: some View {
        VStack(spacing: 8) {
            Text("SPLITS")
                .font(.caption2)
                .foregroundColor(.secondary)
                .textCase(.uppercase)
                .frame(maxWidth: .infinity, alignment: .leading)
            
            if recorder.splits.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "flag.slash")
                        .font(.title)
                        .foregroundColor(.secondary)
                    Text("No splits yet")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("Splits appear every 1km")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(recorder.splits.reversed()) { split in
                        HStack {
                            Text("\(split.index)k")
                                .font(.caption.weight(.medium))
                                .frame(width: 30, alignment: .leading)
                            Text(split.paceString)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.primary)
                            Spacer()
                            if let hr = split.averageHeartRate {
                                Text("\(hr) bpm")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .padding()
    }
}

// MARK: - Metric Column

private struct MetricColumn: View {
    let label: String
    let value: String
    let unit: String
    
    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
            if !unit.isEmpty {
                Text(unit)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Color Extension

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

#Preview {
    WatchRunningView()
}
