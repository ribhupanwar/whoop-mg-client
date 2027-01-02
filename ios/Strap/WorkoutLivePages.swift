import MapKit
import SwiftUI

enum WorkoutAppearance {
    static let background = Color(red: 0.051, green: 0.073, blue: 0.097)
    static let surface = Color(red: 0.095, green: 0.126, blue: 0.159)
    static let blue = Color(red: 0.02, green: 0.47, blue: 0.82)
    static let cyan = Color(red: 0.24, green: 0.83, blue: 1)
    static let muted = Color.white.opacity(0.67)
    static let blueGradient = LinearGradient(
        colors: [Color(red: 0.02, green: 0.52, blue: 0.89), Color(red: 0.02, green: 0.36, blue: 0.75)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    static let label = StrapTypography.body(12, weight: .semibold)

    static func numerals(_ size: CGFloat) -> Font {
        .system(size: size, weight: .bold, design: .rounded).monospacedDigit()
    }

    static func time(_ seconds: Int) -> String {
        String(format: "%02d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
    }

    static func strain(_ value: Double?) -> String {
        value.map { String(format: "%.1f", $0) } ?? "—"
    }
}

enum WorkoutPage: String, CaseIterable {
    case heartRate, strain, map

    var title: String {
        switch self {
        case .heartRate: return "Heart Rate"
        case .strain: return "Activity Strain"
        case .map: return "Map"
        }
    }
}

struct WorkoutPageIndicator: View {
    @Binding var selection: WorkoutPage

    var body: some View {
        HStack(spacing: 0) {
            ForEach(WorkoutPage.allCases, id: \.self) { page in
                Button {
                    selection = page
                } label: {
                    Capsule()
                        .fill(selection == page ? WorkoutAppearance.cyan : .white.opacity(0.34))
                        .frame(width: selection == page ? 20 : 6, height: 6)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.title)
                .accessibilityAddTraits(selection == page ? .isSelected : [])
                .accessibilityIdentifier("workout.page." + page.rawValue)
            }
        }
        .frame(maxWidth: .infinity)
        .background(WorkoutAppearance.background)
    }
}

struct WorkoutTimerHeader: View {
    let elapsedSeconds: Int
    let activity: ActivityKind
    let paused: Bool
    let saving: Bool
    let pause: () -> Void
    let resume: () -> Void
    let discard: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if paused || saving {
                HStack(spacing: 12) {
                    Button("Discard", action: discard)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(.black.opacity(0.19), in: Capsule())
                        .accessibilityIdentifier("workout.discard")
                    Button(saving ? "Saving…" : "End & Save", action: save)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(.white, in: Capsule())
                        .accessibilityIdentifier("workout.save")
                }
                .font(StrapTypography.body(16, weight: .semibold))
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .disabled(saving)
                .background(WorkoutAppearance.blueGradient.ignoresSafeArea(edges: .top))

                Button(action: resume) {
                    timer(symbol: "play.fill", caption: "RESUME")
                }
                .disabled(saving)
                .background(.black)
                .accessibilityLabel("Resume workout, \(WorkoutAppearance.time(elapsedSeconds)) elapsed")
                .accessibilityIdentifier("workout.resumeTimer")
            } else {
                Button(action: pause) {
                    timer(symbol: "flag.fill", caption: activity.label.uppercased())
                }
                .background(WorkoutAppearance.blueGradient.ignoresSafeArea(edges: .top))
                .accessibilityLabel("Pause workout, \(WorkoutAppearance.time(elapsedSeconds)) elapsed")
                .accessibilityIdentifier("workout.timerHeader")
            }
        }
        .buttonStyle(.plain)
    }

    private func timer(symbol: String, caption: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .accessibilityHidden(true)
            Text(WorkoutAppearance.time(elapsedSeconds))
                .font(WorkoutAppearance.numerals(28))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer()
            Text(caption)
                .font(WorkoutAppearance.label)
                .tracking(1)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 58)
        .padding(.horizontal, 22)
        .foregroundStyle(.white)
        .contentShape(Rectangle())
    }
}

struct HeartRatePage: View {
    let currentHR: Int?
    let zone: Int?
    let summary: WorkoutRecorder.LiveHeartRateSummary
    let strain: Double?
    let calories: Int?
    let samples: ArraySlice<WorkoutExportHeartRate>
    var liveStepSummary: WorkoutRecorder.LiveStepSummary? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 3) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 22))
                        .accessibilityHidden(true)
                    Text(currentHR.map(String.init) ?? "—")
                        .font(WorkoutAppearance.numerals(70))
                        .accessibilityIdentifier("workout.heartRate.value")
                    Text("BPM")
                        .font(WorkoutAppearance.label)
                        .tracking(1.6)
                    Text(zone.map { "ZONE \($0)" } ?? "ZONE —")
                        .font(WorkoutAppearance.label)
                        .padding(.top, 5)
                }
                .frame(width: 202, height: 202)
                .background(WorkoutAppearance.blueGradient, in: Circle())
                .padding(10)
                .background(WorkoutAppearance.blue.opacity(0.23), in: Circle())

                HRTrendChart(samples: samples)
                HStack(spacing: 0) {
                    WorkoutMetric(label: "AVG HR", value: summary.average.map(String.init), unit: "BPM")
                    WorkoutMetric(label: "ACTIVITY STRAIN", value: WorkoutAppearance.strain(strain))
                    WorkoutMetric(label: "CALORIES", value: calories.map(String.init), unit: "KCAL")
                }
                if let steps = liveStepSummary {
                    LiveStepsRow(summary: steps)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 22)
            .frame(maxWidth: 580)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }
}

struct ActivityStrainPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let activity: ActivityKind
    let currentHR: Int?
    let zone: Int?
    let intensity: Double?
    let summary: WorkoutRecorder.LiveHeartRateSummary
    let strain: Double?
    let calories: Int?
    var liveStepSummary: WorkoutRecorder.LiveStepSummary? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    Circle().strokeBorder(.white.opacity(0.13), lineWidth: 14)
                    if let strain {
                        Circle()
                            .trim(from: 0, to: min(strain / 21, 1))
                            .stroke(
                                AngularGradient(colors: [WorkoutAppearance.blue, WorkoutAppearance.cyan,
                                                         WorkoutAppearance.blue], center: .center),
                                style: StrokeStyle(lineWidth: 14, lineCap: .round)
                            )
                            .padding(7)
                            .rotationEffect(.degrees(-90))
                            .animation(reduceMotion || StrapMotion.capturingFixture ? nil : StrapMotion.indicator,
                                       value: strain)
                    }

                    VStack(spacing: 4) {
                        Image(systemName: activity.icon)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(WorkoutAppearance.cyan)
                            .accessibilityHidden(true)
                        Text(WorkoutAppearance.strain(strain))
                            .font(WorkoutAppearance.numerals(66))
                            .accessibilityIdentifier("workout.strain.value")
                        Text("ACTIVITY STRAIN")
                            .font(WorkoutAppearance.label)
                            .tracking(1.3)
                        Text(intensity.map { "Intensity " + $0.formatted(.percent.precision(.fractionLength(0))) }
                             ?? "Intensity —")
                            .font(StrapTypography.body(13, weight: .medium))
                            .foregroundStyle(WorkoutAppearance.muted)
                            .padding(.top, 4)
                    }
                }
                .frame(width: 236, height: 236)

                VStack(spacing: 12) {
                    HStack {
                        Label("LIVE HR", systemImage: "heart.fill")
                            .font(WorkoutAppearance.label)
                            .foregroundStyle(WorkoutAppearance.muted)
                        Spacer()
                        Text(currentHR.map { "\($0) BPM" } ?? "—")
                            .font(WorkoutAppearance.numerals(22))
                            .accessibilityIdentifier("running.liveHR")
                    }
                    WorkoutZoneStrip(current: zone)
                }
                .padding(16)
                .background(WorkoutAppearance.surface, in: RoundedRectangle(cornerRadius: 16))

                HStack(spacing: 0) {
                    WorkoutMetric(label: "AVG HR", value: summary.average.map(String.init), unit: "BPM")
                    WorkoutMetric(label: "MAX HR", value: summary.maximum.map(String.init), unit: "BPM")
                    WorkoutMetric(label: "CALORIES", value: calories.map(String.init), unit: "KCAL")
                }
                if let steps = liveStepSummary {
                    LiveStepsRow(summary: steps)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 22)
            .frame(maxWidth: 580)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }
}

private struct LiveStepsRow: View {
    let summary: WorkoutRecorder.LiveStepSummary

    var body: some View {
        HStack(spacing: 0) {
            WorkoutMetric(
                label: summary.isEstimated ? "EST. STEPS" : "STEPS",
                value: "\(summary.steps)"
            )
            WorkoutMetric(
                label: "CADENCE",
                value: summary.cadenceSPM.map { String(format: "%.0f", $0) },
                unit: "SPM"
            )
        }
        .padding(.vertical, 10)
        .fixedSize(horizontal: false, vertical: true)
        .background(WorkoutAppearance.surface, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("workout.liveSteps")
    }
}

private struct WorkoutZoneStrip: View {
    let current: Int?
    private let colors: [Color] = [.gray, .cyan, .green, .yellow, .orange, .red]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(colors.indices, id: \.self) { index in
                VStack(spacing: 5) {
                    Capsule()
                        .fill(colors[index].opacity(current == index ? 1 : 0.42))
                        .frame(height: 6)
                    Text("Z\(index)")
                        .font(WorkoutAppearance.label)
                        .foregroundStyle(current == index ? .white : WorkoutAppearance.muted)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current.map { "Heart rate zone \($0) of 5" } ?? "Heart rate zone unavailable")
        .accessibilityIdentifier("running.hrZoneBar")
    }
}

private struct WorkoutMetric: View {
    let label: String
    let value: String?
    var unit: String? = nil

    var body: some View {
        VStack(spacing: 5) {
            Text(label)
                .font(WorkoutAppearance.label)
                .foregroundStyle(WorkoutAppearance.muted)
                .multilineTextAlignment(.center)
            Text(value ?? "—")
                .font(WorkoutAppearance.numerals(24))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
            if let unit {
                Text(unit)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(WorkoutAppearance.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct HRTrendChart: View {
    let samples: ArraySlice<WorkoutExportHeartRate>

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("HEART RATE")
                .font(WorkoutAppearance.label)
                .tracking(1.1)
            if let last = samples.last {
                let start = last.unix - 120
                let window = samples.drop { $0.unix < start }
                let low = min(60, window.map(\.bpm).min() ?? 60)
                let high = max(180, window.map(\.bpm).max() ?? 180)

                GeometryReader { geometry in
                    let width = geometry.size.width
                    let height = geometry.size.height - 8
                    let positions = window.map { sample in
                        let elapsedFraction = CGFloat((sample.unix - start) / 120)
                        let bpmFraction = CGFloat(sample.bpm - low) / CGFloat(high - low)
                        return CGPoint(x: 4 + (width - 8) * elapsedFraction,
                                       y: 4 + height * (1 - bpmFraction))
                    }
                    ZStack {
                        Path { path in
                            for fraction in [0.0, 0.5, 1.0] {
                                let y = 4 + height * fraction
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: width, y: y))
                            }
                        }
                        .stroke(.white.opacity(0.12), lineWidth: 1)
                        Path { path in
                            var previous: WorkoutExportHeartRate?
                            for (point, sample) in zip(positions, window) {
                                if let previous, sample.unix - previous.unix <= LiveHeartRateState.freshnessSeconds {
                                    path.addLine(to: point)
                                } else {
                                    path.move(to: point)
                                }
                                previous = sample
                            }
                        }
                        .stroke(WorkoutAppearance.cyan, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        if let point = positions.last {
                            Circle().fill(WorkoutAppearance.cyan).frame(width: 6, height: 6).position(point)
                        }
                    }
                }
                .frame(height: 105)
                .accessibilityHidden(true)
                Text("Last 2 minutes")
                    .font(.caption2)
                    .foregroundStyle(WorkoutAppearance.muted)
            } else {
                Text("Waiting for live heart rate")
                    .font(.footnote)
                    .foregroundStyle(WorkoutAppearance.muted)
                    .frame(maxWidth: .infinity, minHeight: 105)
            }
        }
        .padding(14)
        .background(WorkoutAppearance.surface, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workout.heartRate.chart")
    }
}

struct MapPage<RecenterButton: View>: View {
    let elapsedSeconds: Int
    let distanceMeters: Double
    let pace: String?
    let route: [CLLocation]
    @Binding var mapPosition: MapCameraPosition
    let availability: WorkoutGPSAvailability
    let recenterButton: RecenterButton

    var body: some View {
        VStack(spacing: 0) {
            // Keep horizontal swipes available to the pager over the map.
            ZStack(alignment: .bottomTrailing) {
                Map(position: $mapPosition, interactionModes: [.zoom]) {
                UserAnnotation()
                if route.count >= 2 {
                    MapPolyline(coordinates: route.map(\.coordinate))
                        .stroke(WorkoutAppearance.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
            }
            .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
            .environment(\.colorScheme, .light)
            .accessibilityIdentifier("workout.routeMap")
            .overlay(alignment: .top) {
                if let message = availability.message ?? (route.isEmpty ? "Waiting for GPS" : nil) {
                    Text(message)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.black)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(.white, in: Capsule())
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
                // Keep the SwiftUI control outside the native Map accessibility subtree.
                recenterButton.padding(15)
                    .zIndex(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 0) {
                WorkoutMetric(label: "DISTANCE", value: availability == .available || !route.isEmpty
                              ? String(format: "%.2f", distanceMeters / 1000) : nil, unit: "KM")
                WorkoutMetric(label: "PACE", value: pace, unit: "/KM")
                WorkoutMetric(label: "DURATION", value: WorkoutAppearance.time(elapsedSeconds))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
            .background(WorkoutAppearance.surface)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workout.mapMetrics")
        }
    }
}
