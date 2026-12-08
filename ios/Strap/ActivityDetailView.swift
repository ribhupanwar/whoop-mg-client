import MapKit
import SwiftUI

/// Read-only presentation of retained sessions. No metric is recomputed here.
struct ActivityDetailView: View {
    private enum Source {
        case workout(WorkoutSession)
        case live(LiveActivityRecord, activeCalories: Double?)
    }

    private let source: Source
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 23
    @ScaledMetric(relativeTo: .largeTitle) private var durationSize: CGFloat = 42
    @ScaledMetric(relativeTo: .title2) private var valueSize: CGFloat = 24
    @ScaledMetric(relativeTo: .headline) private var timeSize: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) private var secondarySize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption2) private var labelSize: CGFloat = 11
    @State private var exportedURL: URL?
    @State private var exportError: String?
    @State private var exporting = false

    init(workout: WorkoutSession) { source = .workout(workout) }
    init(live: LiveActivityRecord, activeCalories: Double?) {
        source = .live(live, activeCalories: activeCalories)
    }

    private var workout: WorkoutSession? {
        if case .workout(let session) = source { return session }
        return nil
    }

    private var live: LiveActivityRecord? {
        if case .live(let record, _) = source { return record }
        return nil
    }

    private var title: String { workout?.activityLabel ?? "Live heart-rate session" }
    private var startedAt: Date {
        switch source {
        case .workout(let session): return session.startedAt
        case .live(let record, _): return Date(timeIntervalSince1970: Double(record.startedUnix))
        }
    }
    private var endedAt: Date? {
        switch source {
        case .workout(let session): return session.endedAt
        case .live(let record, _): return Date(timeIntervalSince1970: Double(record.endedUnix))
        }
    }
    private var duration: Int { workout?.metrics.elapsedSeconds ?? live?.seconds ?? 0 }
    private var calories: Double? {
        switch source {
        case .workout(let session): return session.metrics.calories.map(Double.init)
        case .live(_, let activeCalories): return activeCalories
        }
    }
    private var averageHR: Double? {
        guard let value = workout?.metrics.averageHeartRate.map(Double.init) ?? live?.meanHR,
              value.isFinite, value > 0 else { return nil }
        return value
    }
    private var maximumHR: Int? { workout?.metrics.maximumHeartRate ?? live?.maxHR }
    private var heartRate: [WorkoutExportHeartRate] {
        workout.map(SavedActivityPresentation.heartRate) ?? []
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: AppLayout.cardSpacing) {
                summaryCard
                metricsCard
                heartRateCard
                routeCard
                if let workout, !workout.metrics.splits.isEmpty { splitsCard(workout) }
                if let live, !live.zoneSeconds.isEmpty { zonesCard(live) }
                exportCard
            }
        }
        .navigationTitle("ACTIVITY DETAILS")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("activityDetail.screen")
    }

    private var summaryCard: some View {
        Panel {
            VStack(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing) {
                Label(title, systemImage: workout.flatMap { ActivityKind(rawValue: $0.activityKind)?.icon }
                      ?? "waveform.path.ecg")
                    .font(StrapTypography.body(titleSize, weight: .bold))
                    .foregroundStyle(Color.appFG)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(StrapTypography.body(bodySize))
                    .foregroundStyle(Color.appMuted)
                Text(workout == nil ? "Measured live session" : "Recorded in STRAP")
                    .font(StrapTypography.body(captionSize, weight: .semibold))
                    .foregroundStyle(Color.appStrain)
                let summaryLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: StrapDesign.Layout.compactSpacing))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: StrapDesign.Layout.itemSpacing))
                summaryLayout {
                    Text(clock(duration))
                        .font(StrapTypography.metric(durationSize, weight: .bold))
                        .foregroundStyle(Color.appFG)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityIdentifier("activityDetail.duration")
                    Text(workout == nil ? "DURATION" : "ACTIVE TIME")
                        .font(StrapTypography.body(labelSize, weight: .semibold))
                        .foregroundStyle(Color.appMuted)
                }
                let timesLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: StrapDesign.Layout.itemSpacing))
                timesLayout {
                    timeLabel("START", value: startedAt)
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    timeLabel("END", value: endedAt)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var metricsCard: some View {
        Panel {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading),
                                     count: dynamicTypeSize.isAccessibilitySize ? 1 : 2),
                      alignment: .leading, spacing: AppLayout.cardInset) {
                metric("ACTIVITY STRAIN", value: number(workout?.metrics.activityStrain, places: 1), id: "strain")
                metric(workout == nil ? "ACTIVE CALORIES" : "CALORIES", value: number(calories), unit: "kcal", id: "calories")
                metric("AVERAGE HR", value: number(averageHR), unit: "bpm", id: "averageHR")
                metric("MAXIMUM HR", value: maximumHR.flatMap { $0 > 0 ? String($0) : nil }, unit: "bpm", id: "maximumHR")
                metric("DISTANCE", value: recordedDistance, unit: "km", id: "distance")
                metric(workout?.metrics.stepsAreEstimated == true ? "ESTIMATED STEPS" : "STEPS",
                       value: workout?.metrics.steps.flatMap { $0 >= 0 ? $0.formatted() : nil }, id: "steps")
                metric("CADENCE", value: number(workout?.metrics.cadenceSPM), unit: "spm", id: "cadence")
            }
        }
    }

    private var recordedDistance: String? {
        guard let workout, workout.metrics.distanceMeters.isFinite,
              workout.metrics.distanceMeters > 0
                || SavedActivityPresentation.routeSegments(workout).contains(where: { $0.count >= 2 }) else { return nil }
        return number(workout.metrics.distanceMeters / 1000, places: 2)
    }

    private var heartRateCard: some View {
        Panel {
            VStack(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing) {
                SectionTitle("HEART RATE")
                if !heartRate.isEmpty, let endedAt, endedAt > startedAt {
                    SavedActivityHeartRatePlot(readings: heartRate, start: startedAt, end: endedAt)
                        .accessibilityIdentifier("activityDetail.heartRate")
                    Text("Recorded samples · gaps are left empty")
                        .font(StrapTypography.body(captionSize))
                        .foregroundStyle(Color.appMuted)
                } else {
                    unavailable("Individual heart-rate samples were not saved for this session.")
                }
            }
        }
    }

    private var routeCard: some View {
        Panel {
            VStack(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing) {
                SectionTitle("RECORDED ROUTE")
                if let workout {
                    let segments = SavedActivityPresentation.routeSegments(workout)
                    if segments.contains(where: { $0.count >= 2 }) {
                        Map {
                            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                                if segment.count >= 2 {
                                    MapPolyline(coordinates: segment.map {
                                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                                    })
                                    .stroke(Color.appStrain, lineWidth: 3)
                                }
                            }
                        }
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: AppLayout.controlRadius))
                        .accessibilityLabel("Saved GPS route. Pauses and missing fixes are separated.")
                        .accessibilityIdentifier("activityDetail.route")
                        Text("Recorded GPS fixes · pauses and gaps stay separate")
                            .font(StrapTypography.body(captionSize))
                            .foregroundStyle(Color.appMuted)
                    } else {
                        unavailable(workout.hasGPS ? "Not enough GPS fixes were saved to draw a route."
                                    : "GPS was not recorded for this activity.")
                    }
                } else {
                    unavailable("This live heart-rate summary has no recorded GPS route.")
                }
            }
        }
    }

    private func splitsCard(_ session: WorkoutSession) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing) {
                SectionTitle("RECORDED SPLITS")
                ForEach(Array(session.metrics.splits.enumerated()), id: \.offset) { _, split in
                    let splitLayout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: StrapDesign.Layout.compactSpacing))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: StrapDesign.Layout.itemSpacing))
                    splitLayout {
                        Text("Split \(split.index)")
                        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                        Text(number(split.distanceMeters / 1000, places: 2).map { $0 + " km" } ?? "—")
                        Text(clock(split.elapsedSeconds)).monospacedDigit()
                    }
                    .font(StrapTypography.body(secondarySize))
                    .foregroundStyle(Color.appFG)
                }
            }
        }
    }

    private func zonesCard(_ record: LiveActivityRecord) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing) {
                SectionTitle("RECORDED ZONE TIME")
                ForEach(Array(record.zoneSeconds.enumerated()), id: \.offset) { index, seconds in
                    HStack {
                        Text("Zone \(index + 1)")
                        Spacer()
                        Text(clock(seconds)).monospacedDigit()
                    }
                    .font(StrapTypography.body(bodySize))
                    .foregroundStyle(Color.appFG)
                }
            }
        }
    }

    private var exportCard: some View {
        Panel {
            VStack(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing) {
                SectionTitle("EXPORT")
                if let workout {
                    Button {
                        prepareExport(workout)
                    } label: {
                        Label(exporting ? "Preparing file…" : "Prepare TCX file", systemImage: "square.and.arrow.up")
                            .frame(minHeight: StrapDesign.Layout.minimumTarget)
                    }
                    .buttonStyle(.bordered)
                    .disabled(exporting || workout.phase != .saved)
                    .accessibilityIdentifier("activityDetail.prepareExport")
                    if let exportedURL {
                        ShareLink("Save or share TCX", item: exportedURL)
                            .accessibilityIdentifier("activityDetail.shareExport")
                    }
                    if let exportError {
                        Text(exportError).foregroundStyle(Color.appWarn)
                            .font(StrapTypography.body(secondarySize))
                    }
                    Text("Includes the route and timestamped heart rate that were saved with this activity.")
                        .font(StrapTypography.body(captionSize))
                        .foregroundStyle(Color.appMuted)
                } else {
                    unavailable("This heart-rate summary has no track to export. It remains included in your STRAP data backup.")
                }
            }
        }
    }

    private func prepareExport(_ session: WorkoutSession) {
        exporting = true
        exportedURL = nil
        exportError = nil
        Task {
            defer { exporting = false }
            do {
                exportedURL = try await Task.detached(priority: .utility) {
                    try StravaTCXExport.write(session)
                }.value
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    private func metric(_ title: String, value: String?, unit: String = "", id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(StrapTypography.body(labelSize, weight: .semibold))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(value.map { unit.isEmpty ? $0 : $0 + " " + unit } ?? "—")
                .font(StrapTypography.metric(valueSize, weight: .bold))
                .foregroundStyle(Color.appFG)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value.map { unit.isEmpty ? $0 : $0 + " " + unit } ?? "Unavailable")
        .accessibilityIdentifier("activityDetail." + id)
    }

    private func timeLabel(_ title: String, value: Date?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(StrapTypography.body(labelSize, weight: .semibold)).foregroundStyle(Color.appMuted)
            Text(value?.formatted(date: .omitted, time: .shortened) ?? "—")
                .font(StrapTypography.body(timeSize, weight: .semibold)).foregroundStyle(Color.appFG)
        }
    }

    private func unavailable(_ reason: String) -> some View {
        Text(reason).font(StrapTypography.body(secondarySize)).foregroundStyle(Color.appMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func number(_ value: Double?, places: Int = 0) -> String? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return String(format: "%.*f", places, value)
    }

    private func clock(_ seconds: Int) -> String {
        guard seconds >= 0 else { return "—" }
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Display-only sample selection and segmentation; no saved metric is changed.
/// The 15-second drawing gap matches the existing Watch route gap convention.
enum SavedActivityPresentation {
    static func heartRate(_ session: WorkoutSession) -> [WorkoutExportHeartRate] {
        guard let end = session.endedAt, end > session.startedAt else { return [] }
        let startUnix = session.startedAt.timeIntervalSince1970
        let endUnix = end.timeIntervalSince1970
        let samples = (session.exportHeartRate ?? []) + session.route.compactMap { point in
            point.heartRate.map { WorkoutExportHeartRate(unix: point.unix, bpm: $0) }
        }
        var seen = Set<Double>()
        return samples.filter {
            $0.unix.isFinite && $0.bpm > 0 && $0.unix >= startUnix && $0.unix <= endUnix
                && seen.insert($0.unix).inserted
        }.sorted { $0.unix < $1.unix }
    }

    static func routeSegments(_ session: WorkoutSession) -> [[WorkoutRoutePoint]] {
        guard let end = session.endedAt, end > session.startedAt else { return [] }
        let startUnix = session.startedAt.timeIntervalSince1970
        let endUnix = end.timeIntervalSince1970
        var result: [[WorkoutRoutePoint]] = []
        var current: [WorkoutRoutePoint] = []
        for point in session.route {
            guard point.latitude.isFinite, (-90...90).contains(point.latitude),
                  point.longitude.isFinite, (-180...180).contains(point.longitude),
                  point.unix.isFinite, (startUnix...endUnix).contains(point.unix) else {
                if !current.isEmpty { result.append(current); current = [] }
                continue
            }
            if let previous = current.last {
                let crossesPause = (session.exportPauses ?? []).contains {
                    $0.end > $0.start && $0.start.timeIntervalSince1970 < point.unix
                        && $0.end.timeIntervalSince1970 > previous.unix
                }
                if point.unix <= previous.unix || point.unix - previous.unix > 15 || crossesPause {
                    result.append(current)
                    current = []
                }
            }
            current.append(point)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// Each dot uses its saved timestamp. No line or samples are invented across gaps.
private struct SavedActivityHeartRatePlot: View {
    @ScaledMetric(relativeTo: .caption2) private var axisSize: CGFloat = 11
    let readings: [WorkoutExportHeartRate]
    let start: Date
    let end: Date

    var body: some View {
        let low = Double(readings.map(\.bpm).min() ?? 0) - 5
        let high = Double(readings.map(\.bpm).max() ?? 0) + 5
        let span = end.timeIntervalSince(start)
        VStack(spacing: 6) {
            HStack {
                Text("\(Int(high)) bpm")
                Spacer()
            }
            Canvas { context, size in
                guard span > 0, high > low else { return }
                for fraction in [0.0, 0.5, 1.0] {
                    var grid = Path()
                    grid.move(to: CGPoint(x: 0, y: size.height * fraction))
                    grid.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                    context.stroke(grid, with: .color(.appChartGrid.opacity(0.35)), lineWidth: 0.5)
                }
                for point in readings {
                    let x = (point.unix - start.timeIntervalSince1970) / span * size.width
                    let y = (1 - (Double(point.bpm) - low) / (high - low)) * size.height
                    let dot = Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                    context.fill(dot, with: .color(.appStrain))
                }
            }
            .frame(height: AppLayout.chartPlotHeight)
            HStack {
                Text(start.formatted(date: .omitted, time: .shortened))
                Spacer()
                Text(end.formatted(date: .omitted, time: .shortened))
            }
        }
        .font(StrapTypography.body(axisSize))
        .foregroundStyle(Color.appMuted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recorded heart rate")
        .accessibilityValue("\(readings.count) timestamped samples, \(Int(low + 5)) to \(Int(high - 5)) beats per minute")
    }
}
