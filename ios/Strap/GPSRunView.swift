import SwiftUI
import MapKit
import UIKit

private struct WorkoutRootNavigationBarTopKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var workoutRootNavigationBarTop: CGFloat? {
        get { self[WorkoutRootNavigationBarTopKey.self] }
        set { self[WorkoutRootNavigationBarTopKey.self] = newValue }
    }
}

enum WorkoutPrestartNavigationLayout {
    /// A pushed NavigationStack can report a content frame that extends
    /// beneath the root's safe-area-inset bar. Reserve only the actual shared
    /// vertical region, not the bar's nominal height or a second safe area.
    static func bottomClearance(content: CGRect, navigationTop: CGFloat?) -> CGFloat {
        guard let navigationTop, navigationTop.isFinite,
              !content.isNull, !content.isInfinite,
              content.minY.isFinite, content.maxY.isFinite, content.height.isFinite,
              content.height > 0 else { return 0 }
        return min(content.height, max(0, content.maxY - navigationTop))
    }
}

struct GPSRunView: View {
    private enum ActivitySheet: String, Identifiable {
        case history, strainTarget, workoutOptions
        var id: String { rawValue }
    }

    @StateObject private var recorder: WorkoutRecorder
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutRootNavigationBarTop) private var rootNavigationBarTop
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .headline) private var historyTitleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var historyDateSize: CGFloat = 12
    @ScaledMetric(relativeTo: .subheadline) private var historyDurationSize: CGFloat = 13
    @AppStorage("strap.workout.keepScreenOn") private var keepScreenOn = false
    @State private var previousIdleTimer: Bool?
    @State private var workoutScreenVisible = false
    @State private var workoutClock = Date()
    @EnvironmentObject private var store: AppStore
    @State private var selectedWorkout: WorkoutSession?
    @State private var exportURL: URL?
    @State private var exportError: String?
    @State private var exporting = false
    @State private var activitySheet: ActivitySheet?
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    @State private var showPicker = false
    @State private var search = ""
    @State private var activityCategory: ActivityPickerCategory = .all
    @State private var selectedActivity: ActivityKind = .run
    @State private var trackRoute = true
    @State private var mapPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var liveMapPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var countdown = WorkoutCountdown()
    @State private var prestartLease: SensorConsumerLeaseToken?
    @State private var showDiscardConfirm = false
    @State private var workoutPage: WorkoutPage = .strain
    private let visualFixture: Bool
    private let holdCountdown: Bool
    private let reservesRootNavigationBar: Bool

    init(reservesRootNavigationBar: Bool = false) {
        // Modal Home/Plan activity screens are not under the root bar.
        self.reservesRootNavigationBar = reservesRootNavigationBar
        #if DEBUG && targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        let fixture = StrapMotion.capturingFixture && arguments.contains("--activity-live-fixture")
        visualFixture = fixture
        holdCountdown = fixture && arguments.contains("--activity-countdown-fixture")
        _recorder = StateObject(wrappedValue: fixture ? VisualCaptureFixtures.liveWorkoutRecorder() : .shared)
        #else
        visualFixture = false
        holdCountdown = false
        _recorder = StateObject(wrappedValue: .shared)
        #endif
    }

    private var canRecordGPS: Bool { WorkoutRecorder.activitySupportsGPS(selectedActivity) }
    private var trackingRoute: Bool { canRecordGPS && trackRoute }

    private var dayStrain: Double? {
        let key = JournalStore.dayKey(for: Date())
        let saved = store.band.days.first(where: { $0.dateKey == key })?.strain
        if store.band.liveDayStrainDateKey == key, let live = store.band.liveDayStrain {
            return max(live, saved ?? 0)
        }
        return saved
    }

    private var liveBPM: Int? {
        #if DEBUG && targetEnvironment(simulator)
        if visualFixture { return recorder.recentHeartRate.last?.bpm }
        #endif
        return LiveHeartRateState.fresh(store.band.liveHeartRate, receivedAt: store.band.lastLiveHRAt,
                                        connected: store.band.isConnected, now: max(workoutClock, Date()))
    }

    private func export(_ workout: WorkoutSession, format: GPSRunExport.Format) {
        exporting = true; exportURL = nil; exportError = nil
        Task {
            defer { exporting = false }
            do {
                // Convert WorkoutSession to GPSRunRecord for export
                let record = GPSRunRecord(
                    id: workout.id,
                    startedAt: workout.startedAt,
                    endedAt: workout.endedAt ?? Date(),
                    movingSeconds: workout.metrics.elapsedSeconds,
                    distanceMeters: workout.metrics.distanceMeters,
                    splitSeconds: workout.metrics.splits.map { $0.elapsedSeconds },
                    route: workout.route.map {
                        GPSRunPoint(latitude: $0.latitude, longitude: $0.longitude,
                                   unix: $0.unix, accuracyMeters: $0.accuracyMeters)
                    }
                )
                exportURL = try await Task.detached { try GPSRunExport.write(record, format: format) }.value
            } catch { exportError = error.localizedDescription }
        }
    }

    private var showsPrestart: Bool {
        recorder.phase == .idle || recorder.phase == .saved || recorder.phase == .discarded
    }

    var body: some View {
        let request = countdown.id
        ZStack {
            if let number = countdown.number {
                countdownView(number)
                    .transition(.opacity)
            } else if showsPrestart {
                prestartView
                    .transition(.opacity)
            } else {
                liveWorkoutView
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion || StrapMotion.capturingFixture ? nil : .easeInOut(duration: 0.22),
                   value: countdown.id)
        .toolbar(.hidden, for: .navigationBar)
        .interactiveDismissDisabled(request != nil)
        .sheet(item: $activitySheet) { sheet in
            switch sheet {
            case .history:
                savedActivities
                    .onAppear { traceActivitySheet("history.appeared") }
                    .onDisappear { traceActivitySheet("history.disappeared") }
            case .strainTarget: strainTargetSheet
            case .workoutOptions: workoutCoachingSheet
            }
        }
        .task(id: request) {
            if let request { await runCountdown(request) }
        }
        .onAppear {
            workoutScreenVisible = true
            updateIdleTimer()
            reconcilePrestartLease()
        }
        .onDisappear {
            workoutScreenVisible = false
            countdown.cancel()
            restoreIdleTimer()
            reconcilePrestartLease()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { recorder.refreshLocationServices() }
            else { countdown.cancel() }
            updateIdleTimer()
            reconcilePrestartLease()
        }
        .onChange(of: activitySheet) { _, _ in traceActivitySheet("selection.changed") }
        .onChange(of: keepScreenOn) { _, _ in updateIdleTimer() }
        .onChange(of: recorder.phase) { _, _ in
            updateIdleTimer()
            reconcilePrestartLease()
        }
        .onReceive(ticker) { date in
            workoutClock = date
            recorder.tick()
        }
    }

    private func reconcilePrestartLease() {
        if showsPrestart && workoutScreenVisible && scenePhase == .active && !store.isPreview && !visualFixture {
            if prestartLease == nil {
                prestartLease = store.band.acquireSensorLease(.foregroundDashboard, reason: "workout_prestart")
            }
        } else if let token = prestartLease {
            prestartLease = nil
            store.band.releaseSensorLease(token)
        }
    }

    @MainActor
    private func runCountdown(_ request: UUID) async {
        while countdown.id == request, scenePhase == .active, !Task.isCancelled {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            do { try await Task.sleep(for: .seconds(holdCountdown ? 30 : 1)) }
            catch { return }
            guard !Task.isCancelled, scenePhase == .active, workoutScreenVisible else { return }
            if countdown.advance(request) {
                guard showsPrestart else { return }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                workoutPage = .strain
                startWorkout()
                return
            }
        }
    }

    private func startWorkout() {
        recorder.updateProfile(
            weightKg: store.settings.weightKG,
            maxHR: store.maxHeartRate,
            restingHR: store.measuredRestingHR,
            sex: store.settings.sex,
            heightCm: store.settings.heightCM,
            age: store.settings.profileAge().map { Int($0) }
        )
        #if DEBUG && targetEnvironment(simulator)
        if visualFixture {
            VisualCaptureFixtures.startLiveWorkout(recorder, activity: selectedActivity)
            liveMapPosition = .region(VisualCaptureFixtures.liveWorkoutRegion)
            return
        }
        #endif
        liveMapPosition = .userLocation(fallback: .automatic)
        recorder.start(activity: selectedActivity, trackRoute: trackingRoute)
    }

    private func countdownView(_ number: Int) -> some View {
        ZStack {
            WorkoutAppearance.blueGradient.ignoresSafeArea()
            Text(String(number))
                .font(.system(size: 180, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: number)
                .accessibilityLabel("Starting in \(number)")
                .accessibilityIdentifier("workout.countdown")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            Button { countdown.cancel() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel("Cancel countdown")
            .accessibilityIdentifier("workout.cancelCountdown")
            .padding(12)
        }
        .foregroundStyle(.white)
    }

    // Fixture-only diagnostics distinguish an undelivered touch from a
    // delivered selection that never reaches SwiftUI sheet presentation.
    private func traceActivitySheet(_ event: String) {
        #if DEBUG && targetEnvironment(simulator)
        guard StrapMotion.capturingFixture else { return }
        print("STRAP_ACTIVITY_SHEET event=\(event) selection=\(activitySheet?.rawValue ?? "none") picker=\(showPicker)")
        #endif
    }

    private var savedActivitiesButton: some View {
        Button {
            traceActivitySheet("history.tap.before")
            activitySheet = .history
            traceActivitySheet("history.tap.after")
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 21, weight: .medium))
                .frame(minWidth: AppLayout.actionMinHeight, minHeight: AppLayout.actionMinHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Saved activities")
        .accessibilityHint("View recorded activities")
        .accessibilityIdentifier("running.history")
    }

    private func updateIdleTimer() {
        if workoutScreenVisible && keepScreenOn && scenePhase == .active && recorder.phase == .recording {
            if previousIdleTimer == nil { previousIdleTimer = UIApplication.shared.isIdleTimerDisabled }
            UIApplication.shared.isIdleTimerDisabled = true
        } else {
            restoreIdleTimer()
        }
    }

    private func restoreIdleTimer() {
        guard let previousIdleTimer else { return }
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
        self.previousIdleTimer = nil
    }

    private var savedActivities: some View {
        NavigationStack {
            List {
                Section("Recorded activities") {
                    let saved = recorder.savedWorkouts.filter { $0.phase == .saved }
                    if saved.isEmpty {
                        Text("Activities you record and save in STRAP appear here.")
                            .foregroundStyle(Color.appMuted)
                    }
                    ForEach(saved) { session in
                        NavigationLink {
                            ActivityDetailView(workout: session)
                        } label: {
                            savedActivityRow(title: session.activityLabel, startedAt: session.startedAt,
                                             seconds: session.metrics.elapsedSeconds)
                        }
                        .accessibilityIdentifier("running.savedWorkout." + session.id.uuidString)
                    }
                }
                if !store.liveActivities.isEmpty {
                    Section("Live heart-rate sessions") {
                        ForEach(store.liveActivities.sorted { $0.startedUnix > $1.startedUnix }) { record in
                            NavigationLink {
                                ActivityDetailView(live: record, activeCalories: store.activeKcal(for: record))
                            } label: {
                                savedActivityRow(title: "Live heart-rate session",
                                                 startedAt: Date(timeIntervalSince1970: Double(record.startedUnix)),
                                                 seconds: record.seconds)
                            }
                            .accessibilityIdentifier("running.savedLive." + record.id.uuidString)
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
                    Button("Done") { activitySheet = nil }
                }
            }
        }
    }

    private func savedActivityRow(title: String, startedAt: Date, seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: StrapDesign.Layout.compactSpacing) {
            Text(title).font(StrapTypography.body(historyTitleSize, weight: .semibold)).foregroundStyle(Color.appFG)
                .fixedSize(horizontal: false, vertical: true)
            Text(startedAt.formatted(date: .abbreviated, time: .shortened))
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

    private var prestartView: some View {
        GeometryReader { geometry in
            let diameter = min(geometry.size.width * 0.52, 238)
            let clearance = WorkoutPrestartNavigationLayout.bottomClearance(
                content: geometry.frame(in: .global),
                navigationTop: reservesRootNavigationBar ? rootNavigationBarTop : nil
            )
            VStack(spacing: 0) {
                prestartHeader
                if showPicker {
                    // The picker has its own passive map background. Do not
                    // leave an interactive full-screen map under its controls.
                    prestartActivityPicker
                } else {
                    ZStack {
                        // Keep the UIKit-backed map inside the actual middle
                        // region. Drawing a header over a full-screen map does
                        // not establish disjoint touch regions for its buttons.
                        Map(position: $mapPosition) { UserAnnotation() }
                            .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
                            .environment(\.colorScheme, .light)
                            .clipped()
                            .contentShape(Rectangle())
                            .accessibilityIdentifier("running.prestartMap")

                        prestartHeartRate(diameter: diameter)
                        HStack(spacing: 8) {
                            Spacer()
                            recenterButton("running.recenterPrestartMap", position: $mapPosition)
                            Toggle("Track Route", isOn: Binding(
                                get: { trackingRoute },
                                set: { trackRoute = $0 }
                            ))
                            .font(.system(size: 13, weight: .semibold))
                            .toggleStyle(TransparentPrestartToggleStyle())
                            .fixedSize()
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .background(.white, in: Capsule())
                            .disabled(!canRecordGPS)
                            .accessibilityIdentifier("running.trackRouteToggle")
                        }
                        .frame(maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    prestartActions
                }
            }
            // Shrink the flexible map/picker region, never translate or hide the
            // controls. An already-honored root inset produces zero clearance.
            .padding(.bottom, clearance)
        }
    }

    private var prestartHeader: some View {
        HStack(spacing: 14) {
            Button {
                if showPicker {
                    withAnimation(reduceMotion || StrapMotion.capturingFixture ? nil : StrapMotion.selection) {
                        showPicker = false
                    }
                } else {
                    dismiss()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 44, height: 48)
            }
            .accessibilityLabel(showPicker ? "Close activity picker" : "Close activity")
            .accessibilityIdentifier("running.closePicker")

            Button {
                withAnimation(reduceMotion || StrapMotion.capturingFixture ? nil : StrapMotion.selection) {
                    showPicker.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selectedActivity.icon)
                        .font(.system(size: 24, weight: .medium))
                    Text(selectedActivity.label.uppercased())
                        .font(StrapTypography.body(15, weight: .bold))
                        .tracking(1.4)
                        .lineLimit(2)
                    Spacer()
                    Image(systemName: showPicker ? "chevron.up" : "chevron.down")
                        .font(.system(size: 14, weight: .bold))
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("running.activityPicker")
            if !StrapMotion.capturingFixture {
                Button {
                    activitySheet = .workoutOptions
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 36, height: 48)
                }
                .accessibilityLabel("Workout coaching options")
                .accessibilityIdentifier("running.coachingOptions")
            }
            savedActivitiesButton
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 72)
        .background(WorkoutAppearance.background.ignoresSafeArea(edges: .top))
    }

    private func prestartHeartRate(diameter: CGFloat) -> some View {
        let connection = store.band.connectionPresentation
        let battery = store.band.batteryPresentation(at: workoutClock)
        return Circle()
            .fill(WorkoutAppearance.blueGradient)
            .frame(width: diameter, height: diameter)
            .padding(diameter * 0.10)
            .background(WorkoutAppearance.blue.opacity(0.19), in: Circle())
            .overlay {
                VStack(spacing: 5) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 23))
                        .accessibilityHidden(true)
                    if let bpm = liveBPM {
                        Text(String(bpm))
                            .font(WorkoutAppearance.numerals(68))
                            .lineLimit(1)
                        Text("BPM").font(WorkoutAppearance.label)
                    } else {
                        Text(connection.title)
                            .font(StrapTypography.body(19, weight: .bold))
                            .multilineTextAlignment(.center)
                        if connection.isReady {
                            Text("Waiting for live HR")
                                .font(StrapTypography.body(13, weight: .medium))
                        }
                    }
                    if battery.percent != nil {
                        HStack(spacing: 5) {
                            BandBatteryGlyph(battery: battery)
                            Text(battery.compactText)
                        }
                        .font(StrapTypography.body(14, weight: .semibold))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(battery.accessibilityText)
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: diameter * 0.82)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("running.prestartStatusCircle")
    }

    private var prestartActions: some View {
        VStack(spacing: 14) {
            Button { activitySheet = .strainTarget } label: {
                HStack(spacing: 12) {
                    Image(systemName: "circle.dotted")
                        .foregroundStyle(WorkoutAppearance.blue)
                    Text("STRAIN TARGET")
                        .font(WorkoutAppearance.label)
                        .tracking(1.2)
                    Spacer()
                    Text("Unavailable")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.black.opacity(0.64))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("running.strainTarget")
            Button {
                guard scenePhase == .active, showsPrestart else { return }
                countdown.begin()
            } label: {
                Text("START ACTIVITY")
                    .font(.system(size: 16, weight: .bold))
                    .tracking(1.5)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 56)
                    .foregroundStyle(.white)
                    .background(WorkoutAppearance.blueGradient, in: Capsule())
            }
            .accessibilityIdentifier("running.startActivity")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .foregroundStyle(.black)
        .background {
            Color(white: 0.97)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var prestartActivityPicker: some View {
        ZStack {
            Color.black.opacity(0.94)
            if showPicker {
                ZStack {
                    Map(position: $mapPosition) { UserAnnotation() }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    Color.black.opacity(0.88)
                    VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 19))
                        TextField("Search", text: $search)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("running.activityPicker.search")
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .background(Color(white: 0.67), in: Capsule())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    HStack(spacing: 0) {
                        ForEach(ActivityPickerCategory.allCases) { category in
                            Button {
                                activityCategory = category
                            } label: {
                                VStack(spacing: 8) {
                                    Text(category.rawValue)
                                        .font(.system(size: 11, weight: .bold))
                                        .tracking(1.2)
                                    Rectangle()
                                        .fill(activityCategory == category ? Color.white : Color.clear)
                                        .frame(height: 2)
                                }
                                .foregroundStyle(activityCategory == category ? Color.white : Color.gray)
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("running.activityPicker.category." + category.rawValue)
                            .accessibilityAddTraits(activityCategory == category ? .isSelected : [])
                        }
                    }
                    .padding(.top, 6)

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            let matching = ActivityKind.allCases.filter { activity in
                                (search.isEmpty || activity.label.localizedCaseInsensitiveContains(search))
                                && activityCategory.includes(activity)
                            }
                            if matching.isEmpty {
                                Text("No matching activities")
                                    .foregroundStyle(.gray)
                                    .padding(20)
                                    .accessibilityIdentifier("running.activityPicker.empty")
                            }
                            if activityCategory == .all && search.isEmpty,
                               matching.contains(where: { $0 == selectedActivity }) {
                                Text("MOST RECENT")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(1.5)
                                    .foregroundStyle(.gray)
                                    .padding(.horizontal, 24)
                                    .padding(.top, 18)
                                activityPickerRow(selectedActivity)
                                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                                    .padding(.horizontal, 12)
                                Text("ALL A–Z")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(1.5)
                                    .foregroundStyle(.gray)
                                    .padding(.horizontal, 24)
                                    .padding(.top, 18)
                            }
                            if activityCategory == .recovery && search.isEmpty {
                                Text("ACTIVITIES TO SUPPORT RECOVERY")
                                    .font(StrapTypography.body(12))
                                    .foregroundStyle(.gray)
                                    .padding(.horizontal, 24)
                                    .padding(.vertical, 18)
                                Text("OTHER ACTIVITIES")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(1.5)
                                    .foregroundStyle(.gray)
                                    .padding(.horizontal, 24)
                                    .padding(.top, 10)
                            }
                            ForEach(matching.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }) { activity in
                                activityPickerRow(activity)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(maxHeight: .infinity)
                .background(Color.black)
                .foregroundStyle(.white)
                // Identify the overlay as a container, preserving the Search,
                // category and activity controls' own accessibility identities.
                .accessibilityElement(children: .contain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func activityPickerRow(_ activity: ActivityKind) -> some View {
        Button {
            selectedActivity = activity
            withAnimation(reduceMotion || StrapMotion.capturingFixture ? nil : StrapMotion.selection) {
                showPicker = false
            }
        } label: {
            HStack(spacing: 18) {
                Image(systemName: activity.icon)
                    .font(.system(size: 24))
                    .frame(width: 42, height: 42)
                Text(activity.label.uppercased())
                    .font(.system(size: 14, weight: .bold))
                    .tracking(1.1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 64)
            .padding(.horizontal, 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("running.activityPicker.item." + activity.rawValue)
    }

    private var strainTargetSheet: some View {
        VStack(spacing: 24) {
            // Drag handle
            Capsule()
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 40, height: 5)
                .padding(.top, 8)

            VStack(spacing: 16) {
                Text("STRAIN TARGET")
                    .font(.system(size: 13, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                // Large target ring — empty until validated formula exists
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 16)
                        .frame(width: 148, height: 148)
                    VStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("UNAVAILABLE")
                            .font(.system(size: 15, weight: .semibold))
                            .accessibilityIdentifier("workout.targetUnavailable")
                            .foregroundStyle(.secondary)
                    }
                }

                // Current metrics (day strain only — activity strain unknown pre-workout)
                VStack(spacing: 12) {
                    MetricCard(label: "DAY STRAIN", value: dayStrain.map { String(format: "%.1f", $0) } ?? "—")
                }

                Text("A recovery-based strain target is unavailable.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)

                Button("Done") { activitySheet = nil }
                    .font(.system(size: 17, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color(red: 0.04, green: 0.60, blue: 0.94))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                    .padding(.horizontal, 40)
            }
            .padding(.horizontal, 20)
        }
        .presentationDetents([.medium, .large])
    }

    private var liveWorkoutView: some View {
        let heartRate = liveBPM
        let restingHR = visualFixture ? 60 : store.measuredRestingHR
        let maxHR = visualFixture ? 190 : store.maxHeartRate
        let zones = restingHR.flatMap { Karvonen.zones(restingHR: $0, maxHR: maxHR) }
        let zone = heartRate.flatMap { bpm in
            zones.flatMap { Karvonen.zoneIndex(heartRate: Double(bpm), zones: $0) }
        }
        let intensity = heartRate.flatMap { bpm in
            restingHR.flatMap {
                Karvonen.getReserveWithHeartRate(heartRate: Double(bpm), restingHeartRate: $0,
                                                maximumHeartRate: maxHR)
            }
        }
        let activity = recorder.currentSession.flatMap { ActivityKind(rawValue: $0.activityKind) } ?? selectedActivity
        let paused = recorder.phase == .paused
        let saving = recorder.phase == .saving

        return VStack(spacing: 0) {
            WorkoutTimerHeader(
                elapsedSeconds: recorder.elapsedSeconds, activity: activity, paused: paused, saving: saving,
                pause: { recorder.pause() }, resume: { recorder.resume() },
                discard: { showDiscardConfirm = true }, save: { recorder.stop() }
            )

            if recorder.saveFailed {
                Text("Couldn’t save your workout. Try End & Save again.")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(Color.red.opacity(0.36))
                    .accessibilityIdentifier("workout.saveError")
            }
            if visualFixture {
                Text("SAMPLE WORKOUT")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(4)
            }

            if !visualFixture && (recorder.isAutoPaused || recorder.intervalProgress != nil || recorder.ghostEvaluation != nil) {
                VStack(alignment: .leading, spacing: 4) {
                    if recorder.isAutoPaused {
                        Label("Auto-paused (stationary)", systemImage: "pause.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.yellow)
                    }
                    if let interval = recorder.intervalProgress {
                        Text("\(interval.phase.rawValue) \(interval.round > 0 ? "R\(interval.round)/\(interval.totalRounds)" : "") · \(interval.remainingSeconds)s")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                    }
                    if let ghost = recorder.ghostEvaluation {
                        Text(ghost.text)
                            .font(.caption.weight(.medium))
                    }
                    HStack {
                        Button("Lap (\(recorder.manualLapSeconds.count))") {
                            recorder.recordManualLap()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        Spacer()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            TabView(selection: $workoutPage) {
                HeartRatePage(currentHR: heartRate, zone: zone,
                              summary: recorder.liveHeartRateSummary,
                              strain: recorder.liveActivityStrain, calories: recorder.liveCalories,
                              samples: recorder.recentHeartRate)
                    .tag(WorkoutPage.heartRate)
                ActivityStrainPage(activity: activity, currentHR: heartRate, zone: zone, intensity: intensity,
                                   summary: recorder.liveHeartRateSummary,
                                   strain: recorder.liveActivityStrain, calories: recorder.liveCalories)
                    .tag(WorkoutPage.strain)
                MapPage(elapsedSeconds: recorder.elapsedSeconds, distanceMeters: recorder.distanceMeters,
                        pace: currentPace, route: recorder.route, mapPosition: $liveMapPosition,
                        availability: visualFixture ? .available : recorder.gpsAvailability,
                        recenterButton: recenterButton("running.recenterMap", position: $liveMapPosition,
                                                      fallback: routeCameraFallback))
                    .tag(WorkoutPage.map)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            WorkoutPageIndicator(selection: $workoutPage)
        }
        .background(WorkoutAppearance.background.ignoresSafeArea())
        .foregroundStyle(.white)
        .alert("Discard Workout?", isPresented: $showDiscardConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Discard", role: .destructive) { recorder.discard() }
        } message: {
            Text("Your route and workout measurements will be deleted.")
        }
    }

    private var workoutCoachingSheet: some View {
        NavigationStack {
            Form {
                Section("Automation & Voice") {
                    Toggle("Auto-pause when stationary", isOn: $recorder.autoPauseEnabled)
                    Toggle("Voice split & HR zone cues", isOn: $recorder.voiceCuesEnabled)
                }
                Section("Intervals") {
                    Toggle("4 x 3m / 90s Intervals", isOn: Binding(
                        get: { recorder.intervalPlan != nil },
                        set: { recorder.intervalPlan = $0 ? .standard4x3 : nil }
                    ))
                }
                Section("Ghost Pacer") {
                    Toggle("5:00 /km Target Pace", isOn: Binding(
                        get: { recorder.ghostTargetPaceSecondsPerKm != nil },
                        set: { recorder.ghostTargetPaceSecondsPerKm = $0 ? 300 : nil }
                    ))
                }
            }
            .navigationTitle("Workout Coaching")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { activitySheet = nil }
                }
            }
        }
    }

    private var routeCameraFallback: MapCameraPosition {
        guard let point = recorder.route.last else { return .automatic }
        return .region(MKCoordinateRegion(center: point.coordinate,
                                          latitudinalMeters: 700, longitudinalMeters: 700))
    }

    private func recenterButton(_ id: String, position: Binding<MapCameraPosition>,
                                fallback: MapCameraPosition = .automatic) -> some View {
        Button {
            recorder.requestLocationAccess()
            position.wrappedValue = .userLocation(followsHeading: false, fallback: fallback)
        } label: {
            Image(systemName: "location.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(WorkoutAppearance.blue)
                .frame(width: 44, height: 44)
                .background(.white, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!visualFixture && (recorder.locationAccess == .denied || recorder.locationAccess == .servicesDisabled))
        .accessibilityLabel("Center on my location")
        .accessibilityIdentifier(id)
    }

    private var currentPace: String? {
        guard recorder.distanceMeters >= 100, recorder.elapsedSeconds > 0 else { return nil }
        let pace = Double(recorder.elapsedSeconds) / (recorder.distanceMeters / 1000)
        return String(format: "%d:%02d", Int(pace) / 60, Int(pace) % 60)
    }
}

struct MetricCard: View {
    let label: String
    let value: String

    var body: some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .tracking(1)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Transparent track with a visible thumb, matching the prestart reference.
private struct TransparentPrestartToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                configuration.label
                Capsule()
                    .fill(configuration.isOn ? Color.black.opacity(0.08) : Color.white.opacity(0.18))
                    .overlay {
                        Capsule().strokeBorder(Color.gray.opacity(0.20), lineWidth: 0.7)
                    }
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? Color.black : Color.white)
                            .frame(width: 30, height: 30)
                            .padding(2)
                    }
                    .frame(width: 58, height: 34)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
