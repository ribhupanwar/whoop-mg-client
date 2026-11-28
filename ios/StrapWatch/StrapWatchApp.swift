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
    @State private var confirmingFinish = false
    @AppStorage("watch.coach.splits") private var speakSplits = true
    @AppStorage("watch.coach.navigation") private var speakNavigation = true
    @AppStorage("watch.coach.pace") private var targetPace = 360
    @AppStorage("watch.coach.paceAlerts") private var speakPace = false
    @AppStorage("watch.coach.zoneAlerts") private var speakZones = false
    @AppStorage("watch.coach.maximumHR") private var maximumHR = 0
    @AppStorage("watch.coach.language") private var language = "en-US"
    private let accent = Color(red: 0.67, green: 1, blue: 0.38)

    var body: some View {
        if let run = workout.run, run.phase != .finished {
            TabView {
                metrics(run)
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        metric("HEART RATE", run.heartRate.map { "\(Int($0)) bpm" } ?? "—")
                        if let bpm = run.heartRate, maximumHR > 0 {
                            let zone = WatchCoaching.zone(bpm: bpm, maximum: maximumHR)
                            metric("HEART RATE ZONE", "\(zone) / 5")
                            ProgressView(value: Double(zone), total: 5).tint(accent)
                        }
                        metric("ACTIVE ENERGY", run.calories.map { "\(Int($0)) kcal" } ?? "—")
                        Text("Apple Watch · HealthKit").font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                navigation(run)
                ScrollView {
                    VStack {
                        if run.phase == .running {
                            Button("Pause", systemImage: "pause.fill") { workout.pause() }
                        } else if workout.canResume {
                            Button("Resume", systemImage: "play.fill") { workout.resume() }
                        }
                        Button("Finish", systemImage: "stop.fill", role: .destructive) {
                            confirmingFinish = true
                        }
                        Text(workout.status).font(.caption2)
                    }
                }
            }
            .tabViewStyle(.page)
            .confirmationDialog("Save this run?", isPresented: $confirmingFinish) {
                Button("Finish and Save") { workout.finish() }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Outdoor Run").font(.headline)
                    if workout.run != nil {
                        Button("Retry Save") { workout.deliver() }.disabled(workout.busy)
                    } else {
                        Button("Start", systemImage: "play.fill") { workout.start() }
                            .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                            .disabled(workout.busy)
                        NavigationLink("Route Preview") { navigation(nil) }
                        NavigationLink("Voice Coach") { coachingSettings }
                    }
                    if !workout.status.isEmpty { Text(workout.status).font(.caption2) }
                }
            }
        }
    }

    private var coachingSettings: some View {
        Form {
            Toggle("Splits", isOn: $speakSplits)
            Toggle("Navigation", isOn: $speakNavigation)
            Toggle("Pace Alerts", isOn: $speakPace)
            if speakPace {
                Stepper("Target \(clock(Double(targetPace)))/km",
                        value: $targetPace, in: 180...900, step: 15)
            }
            Toggle("Zone Alerts", isOn: $speakZones)
            Stepper(maximumHR == 0 ? "Set Max HR" : "Max HR \(maximumHR)",
                    value: Binding(get: { maximumHR == 0 ? 100 : maximumHR },
                                   set: { maximumHR = $0 }), in: 100...230)
            Picker("Language", selection: $language) {
                Text("English").tag("en-US")
                Text("Hindi").tag("hi-IN")
            }
        }.navigationTitle("Voice Coach")
    }

    private func metrics(_ run: WatchRun) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = run.elapsed(at: context.date)
            let recent = workout.fix.map { context.date.timeIntervalSince($0.date) <= 15 } ?? false
            VStack(alignment: .leading, spacing: 4) {
                metric(run.phase == .paused ? "PAUSED" : "ELAPSED", clock(elapsed))
                metric("DISTANCE", String(format: "%.2f km", run.distance / 1000))
                HStack {
                    metric("PACE /KM", pace(recent ? run.currentPace : nil))
                    Spacer()
                    metric("AVG /KM", pace(run.distance >= 100 ? elapsed * 1000 / run.distance : nil))
                }
                Text(recent ? "Watch GPS" : "Waiting for GPS")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(accent)
            Text(value).font(.title3.weight(.heavy).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
    }

    private func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func pace(_ seconds: Double?) -> String { seconds.map(clock) ?? "—" }

    private func navigation(_ run: WatchRun?) -> some View {
        let breadcrumbs = run?.segments ?? []
        let course = workout.route?.segments ?? []
        let start = breadcrumbs.first(where: { !$0.isEmpty })?.first
        let retrace = workout.returnToStart ? Array(breadcrumbs.reversed().map { Array($0.reversed()) }) : []
        return ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if course.isEmpty && breadcrumbs.allSatisfy(\.isEmpty) {
                    Text("Import a GPX route in STRAP on iPhone.").font(.caption)
                } else {
                    RouteDrawing(course: workout.returnToStart ? retrace : course,
                                 breadcrumbs: workout.returnToStart ? [] : breadcrumbs)
                        .frame(height: 80)
                    Text("Offline route geometry").font(.caption2).foregroundStyle(.secondary)
                }
                if let start, let fix = workout.fix {
                    Button(workout.returnToStart ? "Follow Route" : "Back to Start") {
                        workout.returnToStart.toggle()
                    }
                    if workout.returnToStart {
                        Text("\(Int(start.distance(to: fix))) m to start").font(.caption2)
                    }
                }
            }
        }
    }
}

private struct RouteDrawing: View {
    let course: [[WatchFix]]
    let breadcrumbs: [[WatchFix]]

    var body: some View {
        Canvas { context, size in
            let points = (course + breadcrumbs).flatMap { $0 }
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
            let scale = min((size.width - 12) / max(width, 0.00001),
                            (size.height - 12) / max(height, 0.00001))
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
                    context.stroke(path, with: .color(color), lineWidth: 2)
                }
            }
            if let last = breadcrumbs.last?.last ?? course.first?.first {
                let p = pixel(last)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)),
                             with: .color(.white))
            }
        }
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityLabel("Route and GPS breadcrumbs")
    }
}
