import SwiftUI

// Value-only presentation shared by the production owner and isolated native
// simulator captures. No recorder, HealthKit, location, storage or upload owner
// is constructed here. Values are formatted by the existing live adapter.
struct WatchSummaryPresentation {
    let distance: String
    let duration: String
    let cardiacDrift: String?
    let personalRecords: String?
    let coachingNote: String
}

struct WatchStartPresentation {
    let retrySave: Bool
    let busy: Bool
    let batteryMode: WatchBatteryPolicy.Mode
    let route: String?
    let spokenRoute: String?
    let status: String
    let summary: WatchSummaryPresentation?
    let uploadStatus: String
    let retryUpload: Bool
    var gpsLabel: String = "GPS not checked"
    var gpsReady: Bool = false
    var preparingGPS: Bool = false
}

struct WatchMetricsPresentation {
    let paused: Bool
    let restored: Bool
    let batteryMode: WatchBatteryPolicy.Mode
    let elapsed: String
    let distance: String
    let pace: String
    let averagePace: String
    let heartRate: String?
    let gps: WatchGPSReadiness
    let dimmed: Bool
}

struct WatchControlsPresentation {
    let running: Bool
    let canResume: Bool
    let batteryMode: WatchBatteryPolicy.Mode
    let status: String
}

// Keep the live page container (including native page indicators/insets) in
// native captures. Uncaptured fixture pages contain no live owner or data.
struct WatchRunPager<Content: View>: View {
    @State private var selection: Int
    private let content: Content

    init(initialPage: Int = 0, @ViewBuilder content: () -> Content) {
        _selection = State(initialValue: initialPage)
        self.content = content()
    }

    var body: some View {
        TabView(selection: $selection) { content }
            .tabViewStyle(.page)
    }
}

struct WatchStartPage<RoutePreview: View, Coaching: View>: View {
    let presentation: WatchStartPresentation
    let startOrRetry: () -> Void
    let retryUpload: () -> Void
    private let routePreview: () -> RoutePreview
    private let coaching: () -> Coaching
    let initialScrollTarget: String?
    private let prepareGPS: (() -> Void)?

    init(presentation: WatchStartPresentation,
         startOrRetry: @escaping () -> Void,
         retryUpload: @escaping () -> Void,
         @ViewBuilder routePreview: @escaping () -> RoutePreview,
         @ViewBuilder coaching: @escaping () -> Coaching,
         initialScrollTarget: String? = nil,
         prepareGPS: (() -> Void)? = nil) {
        self.prepareGPS = prepareGPS
        self.presentation = presentation
        self.startOrRetry = startOrRetry
        self.retryUpload = retryUpload
        self.routePreview = routePreview
        self.coaching = coaching
        self.initialScrollTarget = initialScrollTarget
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: WatchStyle.spacing) {
                    WatchPresentationTitle(title: "Outdoor Run")
                    WatchBatteryModeBadge(mode: presentation.batteryMode)
                    Button(action: startOrRetry) {
                        Label(presentation.retrySave ? "Retry Save" : "Start Run",
                              systemImage: presentation.retrySave ? "arrow.clockwise" : "play.fill")
                            .font(WatchTypography.body(17, bold: true, relativeTo: .headline))
                            .frame(maxWidth: .infinity, minHeight: StrapDesign.Layout.minimumTarget)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(WatchStyle.canvas)
                    .disabled(presentation.busy)
                    if !presentation.retrySave {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "location.fill")
                                .foregroundStyle(presentation.gpsReady ? WatchStyle.positive : WatchStyle.caution)
                            Text(presentation.gpsLabel)
                                .font(WatchTypography.captionStrong)
                                .foregroundStyle(WatchStyle.text)
                            Spacer(minLength: 0)
                        }
                        if let prepareGPS {
                            Button(presentation.preparingGPS ? "Checking GPS…" : "Check GPS",
                                   systemImage: "location", action: prepareGPS)
                                .font(WatchTypography.body())
                                .disabled(presentation.preparingGPS || presentation.busy)
                        }
                        Text("Live heart rate and cadence appear during your run.")
                            .font(WatchTypography.caption)
                            .foregroundStyle(WatchStyle.secondary)
                        if let route = presentation.route {
                            Label(route, systemImage: "map")
                                .font(WatchTypography.caption)
                                .foregroundStyle(WatchStyle.accent)
                                .accessibilityLabel(presentation.spokenRoute ?? route)
                        } else {
                            Text("No GPX route loaded").font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                        }
                        NavigationLink { routePreview() } label: {
                            Label("Route Preview", systemImage: "map")
                        }
                        NavigationLink { coaching() } label: {
                            Label("Coach & Anchors", systemImage: "slider.horizontal.3")
                        }
                    }
                    if !presentation.status.isEmpty {
                        Text(presentation.status).font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                    }
                    if let summary = presentation.summary {
                        WatchSummaryCard(presentation: summary)
                            .id("watch.start.summary")
                    }
                    VStack(alignment: .leading, spacing: WatchStyle.compactSpacing) {
                        Text(presentation.uploadStatus).font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                        if presentation.retryUpload {
                            Button("Retry Strava Upload", action: retryUpload).font(WatchTypography.caption)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: initialScrollTarget) {
                if let initialScrollTarget { reader.scrollTo(initialScrollTarget, anchor: .top) }
            }
        }
    }
}

struct WatchSummaryCard: View {
    let presentation: WatchSummaryPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: WatchStyle.compactSpacing) {
            WatchPresentationTitle(title: "Last Run")
            WatchPresentationPair {
                WatchPresentationMetric(label: "Distance", value: presentation.distance)
                WatchPresentationMetric(label: "Duration", value: presentation.duration)
            }
            if let drift = presentation.cardiacDrift {
                Text(drift).font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
            }
            if let records = presentation.personalRecords {
                Text(records).font(WatchTypography.captionStrong).foregroundStyle(WatchStyle.positive)
            }
            Text(presentation.coachingNote).font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(WatchStyle.compactSpacing)
        .background(WatchStyle.surface, in: RoundedRectangle(cornerRadius: WatchStyle.radius))
    }
}

struct WatchMetricsPage: View {
    let presentation: WatchMetricsPresentation
    var initialScrollTarget: String? = nil

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: WatchStyle.compactSpacing) {
                    WatchPresentationPair {
                        WatchPresentationBadge(title: presentation.paused ? "Paused" : "Recording",
                                               icon: presentation.paused ? "pause.fill" : "record.circle.fill",
                                               tint: presentation.paused ? WatchStyle.caution : WatchStyle.positive)
                        WatchBatteryModeBadge(mode: presentation.batteryMode)
                    }
                    if presentation.restored {
                        Text("Restored interrupted run")
                            .font(WatchTypography.captionStrong).foregroundStyle(WatchStyle.caution)
                    }
                    WatchPresentationMetric(label: "Elapsed", value: presentation.elapsed, prominent: true)
                    WatchPresentationMetric(label: "Distance", value: presentation.distance)
                    if !presentation.dimmed {
                        WatchPresentationPair {
                            WatchPresentationMetric(label: "Heart rate", value: presentation.heartRate ?? "—")
                            VStack(alignment: .leading, spacing: 2) {
                                Label(presentation.gps.label, systemImage: "location.fill")
                                    .font(WatchTypography.captionStrong)
                                    .foregroundStyle(presentation.gps == .locked ? WatchStyle.positive : WatchStyle.caution)
                                if presentation.heartRate == nil {
                                    Text(presentation.paused ? "HR paused" : "Waiting for HR")
                                        .font(WatchTypography.caption)
                                        .foregroundStyle(WatchStyle.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id("watch.metrics.sensors")
                    }
                    WatchPresentationPair {
                        WatchPresentationMetric(label: "Pace / km", value: presentation.pace,
                                                spokenLabel: "Pace per kilometer")
                        WatchPresentationMetric(label: "Avg. / km", value: presentation.averagePace,
                                                spokenLabel: "Average pace per kilometer")
                    }

                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .task(id: initialScrollTarget) {
                if let initialScrollTarget { reader.scrollTo(initialScrollTarget, anchor: .bottom) }
            }
        }
    }
}

struct WatchControlsPage: View {
    let presentation: WatchControlsPresentation
    @Binding var forceBatterySaver: Bool
    let pause: () -> Void
    let resume: () -> Void
    let finish: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WatchStyle.spacing) {
                WatchPresentationTitle(title: "Controls")
                if presentation.running {
                    Button("Pause", systemImage: "pause.fill", action: pause)
                        .tint(WatchStyle.caution)
                } else if presentation.canResume {
                    Button("Resume", systemImage: "play.fill", action: resume)
                        .tint(WatchStyle.positive)
                }
                Button("Finish", systemImage: "stop.fill", role: .destructive, action: finish)
                Toggle("Battery Saver", isOn: $forceBatterySaver).font(WatchTypography.caption)
                WatchBatteryModeBadge(mode: presentation.batteryMode)
                if !presentation.status.isEmpty {
                    Text(presentation.status).font(WatchTypography.caption).foregroundStyle(WatchStyle.secondary)
                }
            }
        }
    }
}

struct WatchPresentationTitle: View {
    let title: String
    var body: some View {
        Text(title).font(WatchTypography.heading).foregroundStyle(WatchStyle.text)
            .accessibilityAddTraits(.isHeader)
    }
}

struct WatchPresentationBadge: View {
    let title: String
    let icon: String
    let tint: Color
    var body: some View {
        Label(title, systemImage: icon).font(WatchTypography.captionStrong)
            .foregroundStyle(tint)
            .padding(.horizontal, WatchStyle.spacing)
            .padding(.vertical, WatchStyle.compactSpacing)
            .background(tint.opacity(0.16), in: Capsule())
    }
}

struct WatchBatteryModeBadge: View {
    let mode: WatchBatteryPolicy.Mode
    @ViewBuilder var body: some View {
        switch mode {
        case .normal: EmptyView()
        case .saver:
            WatchPresentationBadge(title: "Saver", icon: "bolt.slash", tint: WatchStyle.caution)
                .accessibilityLabel("Battery Saver active")
        case .ambient:
            WatchPresentationBadge(title: "Dimmed", icon: "sun.min", tint: WatchStyle.secondary)
                .accessibilityLabel("Always On display dimmed")
        }
    }
}

struct WatchPresentationPair<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: WatchStyle.compactSpacing))
            : AnyLayout(HStackLayout(alignment: .top, spacing: WatchStyle.spacing))
        layout { content }
    }
}

struct WatchPresentationMetric: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let label: String
    let value: String
    var prominent = false
    var spokenLabel: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(WatchTypography.captionStrong).foregroundStyle(WatchStyle.secondary)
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
}
