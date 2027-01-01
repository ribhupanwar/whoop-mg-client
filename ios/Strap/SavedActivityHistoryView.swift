import SwiftUI

/// The existing Saved Activities sheet, with local-only presentation filters.
/// The recorder, records and activity detail destinations are unchanged.
struct SavedActivityHistoryView: View {
    @ObservedObject var recorder: WorkoutRecorder
    let onDone: () -> Void
    @EnvironmentObject private var store: AppStore
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var historyTitleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var historyDateSize: CGFloat = 12
    @ScaledMetric(relativeTo: .subheadline) private var historyDurationSize: CGFloat = 13
    @State private var period: SavedActivityHistory.Period = .all
    @State private var activityType: SavedActivityHistory.ActivityType = .all
    #if DEBUG && targetEnvironment(simulator)
    private var fixture: VisualCaptureFixtures.SavedHistory? = nil
    #endif

    init(recorder: WorkoutRecorder, onDone: @escaping () -> Void) {
        self.recorder = recorder
        self.onDone = onDone
    }

    #if DEBUG && targetEnvironment(simulator)
    init(recorder: WorkoutRecorder, onDone: @escaping () -> Void,
         fixture: VisualCaptureFixtures.SavedHistory) {
        self.init(recorder: recorder, onDone: onDone)
        precondition(fixture == VisualCaptureFixtures.savedHistory(), "Unexpected history fixture")
        self.fixture = fixture
    }
    #endif

    var body: some View {
        let entries = SavedActivityHistory.entries(workouts: recorder.savedWorkouts, live: liveRecords)
        let available = SavedActivityHistory.availableTypes(in: entries)
        // Keep a selected type visible even if its final entry was removed
        // elsewhere while the sheet is open (shows a truthful empty result).
        let types = available.contains(activityType) ? available : available + [activityType]
        let labels = SavedActivityHistory.typeLabels(in: entries)
        let weeks = historyWeeks(entries)
        NavigationStack {
            List {
                if entries.isEmpty {
                    // Preserve the existing empty-history presentation.
                    Section("Recorded activities") {
                        Text("Activities you record and save in STRAP appear here.")
                            .foregroundStyle(Color.appMuted)
                    }
                } else {
                    Section("Filters") {
                        NavigationLink {
                            SavedHistoryOptions(title: "PERIOD", filter: "period",
                                options: SavedActivityHistory.Period.allCases, selection: $period,
                                optionTitle: { $0.rawValue }, optionKey: Self.periodOptionKey)
                        } label: {
                            filterLabel("Period", value: period.rawValue)
                        }
                        .accessibilityLabel(Text("Period, " + period.rawValue))
                        .accessibilityIdentifier("running.history.period")

                        NavigationLink {
                            SavedHistoryOptions(title: "ACTIVITY", filter: "type",
                                options: types, selection: $activityType,
                                optionTitle: { SavedActivityHistory.title(for: $0, labels: labels) },
                                optionKey: Self.typeOptionKey)
                        } label: {
                            filterLabel("Activity", value: SavedActivityHistory.title(for: activityType, labels: labels))
                        }
                        .accessibilityLabel(Text("Activity, " + SavedActivityHistory.title(for: activityType, labels: labels)))
                        .accessibilityIdentifier("running.history.type")
                    }
                    if weeks.isEmpty {
                        Section {
                            Text("No saved activities match these filters.")
                                .foregroundStyle(Color.appMuted)
                                .accessibilityIdentifier("running.history.noMatches")
                            Button("Show all saved activities") {
                                period = .all
                                activityType = .all
                            }
                        }
                    }
                    ForEach(weeks) { week in
                        Section {
                            ForEach(week.entries) { entry in
                                row(for: entry)
                            }
                        } header: {
                            Text(weekTitle(week))
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.appBG)
            .navigationTitle("SAVED ACTIVITIES")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("running.savedActivities")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
    }

    /// A filter's selected value remains visible, with long values wrapping
    /// at accessibility text sizes instead of being confined to a popover.
    private func filterLabel(_ title: String, value: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: StrapDesign.Layout.compactSpacing))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: StrapDesign.Layout.compactSpacing))
        return layout {
            Text(title).foregroundStyle(Color.appFG)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Text(value)
                .foregroundStyle(Color.appStrain)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: StrapDesign.Layout.minimumTarget, alignment: .leading)
    }

    private static func periodOptionKey(_ option: SavedActivityHistory.Period) -> String {
        switch option {
        case .all: return "all"
        case .last30Days: return "last30Days"
        case .last12Months: return "last12Months"
        }
    }

    private static func typeOptionKey(_ option: SavedActivityHistory.ActivityType) -> String {
        switch option {
        case .all: return "all"
        case .live: return "live"
        case .workout(let raw): return "workout." + raw
        }
    }

    private var liveRecords: [LiveActivityRecord] {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture { return fixture.live }
        #endif
        return store.liveActivities
    }

    private func historyWeeks(_ entries: [SavedActivityHistory.Entry]) -> [SavedActivityHistory.Week] {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture {
            return SavedActivityHistory.weeks(entries: entries, period: period, type: activityType,
                                              now: fixture.now, calendar: localCalendar)
        }
        #endif
        return SavedActivityHistory.weeks(entries: entries, period: period,
                                           type: activityType, calendar: localCalendar)
    }

    private func liveCalories(_ record: LiveActivityRecord) -> Double? {
        #if DEBUG && targetEnvironment(simulator)
        if fixture != nil { return nil } // No lookup against the normal app's activity store.
        #endif
        return store.activeKcal(for: record)
    }

    private var localCalendar: Calendar {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture { return fixture.calendar }
        #endif
        var result = calendar
        result.timeZone = timeZone
        return result
    }

    private func weekTitle(_ week: SavedActivityHistory.Week) -> String {
        guard let start = week.start, let last = week.lastDay else { return "Date unavailable" }
        let format = Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: localCalendar, timeZone: localCalendar.timeZone)
        return "\(start.formatted(format)) – \(last.formatted(format))"
    }

    @ViewBuilder
    private func row(for entry: SavedActivityHistory.Entry) -> some View {
        switch entry {
        case .workout(let session):
            NavigationLink {
                ActivityDetailView(workout: session)
            } label: {
                savedActivityRow(title: session.activityLabel, source: "Recorded in STRAP",
                                 startedAt: entry.startDate, seconds: session.metrics.elapsedSeconds)
            }
            .accessibilityIdentifier("running.savedWorkout." + session.id.uuidString)
        case .live(let record):
            NavigationLink {
                ActivityDetailView(live: record, activeCalories: liveCalories(record))
            } label: {
                savedActivityRow(title: "Live heart-rate session", source: "Measured live session",
                                 startedAt: entry.startDate, seconds: record.seconds)
            }
            .accessibilityIdentifier("running.savedLive." + record.id.uuidString)
        }
    }

    private func savedActivityRow(title: String, source: String, startedAt: Date?, seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: StrapDesign.Layout.compactSpacing) {
            Text(title).font(StrapTypography.body(historyTitleSize, weight: .semibold)).foregroundStyle(Color.appFG)
                .fixedSize(horizontal: false, vertical: true)
            Text(startedAt.map {
                $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, calendar: localCalendar, timeZone: localCalendar.timeZone))
            } ?? "Date unavailable")
                .font(StrapTypography.body(historyDateSize)).foregroundStyle(Color.appMuted)
            Text(source)
                .font(StrapTypography.body(historyDateSize)).foregroundStyle(Color.appMuted)
            if seconds >= 0 {
                Text(Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond)))
                    .font(StrapTypography.body(historyDurationSize, weight: .medium))
                    .foregroundStyle(Color.appStrain)
            }
        }
        .frame(minHeight: StrapDesign.Layout.minimumTarget)
        .padding(.vertical, StrapDesign.Layout.compactSpacing)
    }
}

/// A full-screen, scrollable choice page inside the history NavigationStack.
/// Its only mutation is the existing presentation binding on an explicit tap;
/// the inherited Back action leaves the filter unchanged.
private struct SavedHistoryOptions<Option: Hashable>: View {
    let title: String
    let filter: String
    let options: [Option]
    @Binding var selection: Option
    let optionTitle: (Option) -> String
    let optionKey: (Option) -> String
    @Environment(\.dismiss) private var dismiss

    init(title: String, filter: String, options: [Option], selection: Binding<Option>,
         optionTitle: @escaping (Option) -> String, optionKey: @escaping (Option) -> String) {
        self.title = title
        self.filter = filter
        self.options = options
        self._selection = selection
        self.optionTitle = optionTitle
        self.optionKey = optionKey
    }

    var body: some View {
        List {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                    dismiss()
                } label: {
                    HStack(spacing: StrapDesign.Layout.itemSpacing) {
                        Text(optionTitle(option))
                            .foregroundStyle(Color.appFG)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if selection == option {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.appStrain)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: StrapDesign.Layout.minimumTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(optionTitle(option)))
                .accessibilityAddTraits(selection == option ? .isSelected : [])
                .accessibilityIdentifier("running.history.option." + filter + "." + optionKey(option))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.appBG)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("running.history.options." + filter)
    }
}
