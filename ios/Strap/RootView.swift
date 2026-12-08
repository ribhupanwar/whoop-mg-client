import SwiftUI
import UIKit

enum AppTab: String, CaseIterable, Hashable {
    static var allCases: [AppTab] { [.home, .health, .humans, .more] }
    case home
    case health
    case humans
    case train
    case plan
    case more

    var label: String { rawValue.capitalized }

    var selectedIcon: String {
        switch self {
        case .home: return "house.fill"
        case .health: return "heart.fill"
        case .humans: return "person.2.fill"
        case .train: return "dumbbell.fill"
        case .plan: return "calendar"
        case .more: return StrapIcon.Navigation.moreSelected
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .health: return "heart"
        case .humans: return "person.2"
        case .train: return "dumbbell"
        case .plan: return "calendar"
        case .more: return StrapIcon.Navigation.more
        }
    }
}

/// Pushed screens. Journal, Sleep Coach, Sleep Analysis and Stress detail are
/// reached from Home (and Dashboard for Stress); Settings from the Home gear.
enum Route: Hashable {
    case health
    case gpsRun
    case recovery
    case strain
    case stress
    case journal
    case sleepCoach
    case sleepAnalysis
    case settings
    case profile
    case dayStreak
    case dataQuality
    case healthspan
    case iconGallery
    case metricHistory(DetailMetric)
    case recoveryDay(Int)
    case strainDay(Int)
    case metricHistoryDay(DetailMetric, Int)
    #if DEBUG
    case activityFixture
    case deviceGlyphFixture
    case sleepStateFixture
    #endif
}

private final class AppStoreOwner: ObservableObject {
    let store = AppStore()
}

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("strap.bandWelcomeComplete") private var bandWelcomeComplete = false
    @AppStorage("strap.appearanceMode") private var appearanceMode = "system"
    @AppStorage("strap.navigationGlass") private var navigationGlass = false
    @AppStorage("strap.healthWidgetEnabled") private var healthWidgetEnabled = false
    @AppStorage("strap.journalReminderEnabled") private var journalReminderEnabled = false
    @AppStorage("strap.journalReminderMinutes") private var journalReminderMinutes = 480
    private var preferredAppearance: ColorScheme? {
        switch appearanceMode {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }
    // The navigation shell owns the store without subscribing to sensor changes.
    // Descendant screens observe it; tab selection never rebuilds every screen per packet.
    @StateObject private var owner = AppStoreOwner()
    private var store: AppStore { owner.store }
    @State private var tab: AppTab = .home
    @State private var showInsights = false
    @State private var showPlan = false
    @State private var showCoach = false
    @State private var showBandWelcome = false
    @State private var openPairingAfterWelcome = false
    @State private var showPairing = false
    @State private var homePath: [Route] = []

    private var fixtureWelcome: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--preview-welcome")
        #else
        false
        #endif
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $homePath) {
                HomeView(openPlan: { showPlan = true }, openInsights: { showInsights = true },
                         openMore: { tab = .more })
                    .strapDestinations()
            }
            .font(StrapTypography.body(15))
            .tabItem { Label(AppTab.home.label, systemImage: AppTab.home.icon) }
            .tag(AppTab.home)

            NavigationStack {
                HealthHubView()
                    .strapDestinations()
            }
            .font(StrapTypography.body(15))
            .tabItem { Label(AppTab.health.label, systemImage: AppTab.health.icon) }
            .tag(AppTab.health)

            NavigationStack {
                HumansView()
                    .strapDestinations()
            }
            .font(StrapTypography.body(15))
            .tabItem { Label(AppTab.humans.label, systemImage: AppTab.humans.icon) }
            .tag(AppTab.humans)

            NavigationStack {
                MoreView(openCoach: { showCoach = true })
                    .strapDestinations()
            }
            .font(StrapTypography.body(15))
            .tabItem { Label(AppTab.more.label, systemImage: AppTab.more.icon) }
            .tag(AppTab.more)
        }
        .preferredColorScheme(preferredAppearance)
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { navigationBar }
        .sheet(isPresented: $showInsights) { DailyInsightsView().environmentObject(store) }
        .sheet(isPresented: $showPlan) { NavigationStack { PlanView().strapDestinations() }.environmentObject(store) }
        .sheet(isPresented: $showCoach) {
            StrapAICoachView()
                .environmentObject(store)
                .presentationDetents([.fraction(AppLayout.coachSheetFraction), .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(AppLayout.sheetRadius)
        }
        .sheet(isPresented: $showBandWelcome, onDismiss: {
            if !fixtureWelcome { bandWelcomeComplete = true }
            showPairing = openPairingAfterWelcome
            openPairingAfterWelcome = false
        }) {
            BandWelcomeView(
                beginPairing: {
                    openPairingAfterWelcome = true
                    showBandWelcome = false
                },
                continueWithoutBand: { showBandWelcome = false }
            )
            .environmentObject(store)
        }
        .sheet(isPresented: $showPairing) {
            PairDeviceView().environmentObject(store)
        }
        .transaction { transaction in
            if StrapMotion.capturingFixture { transaction.disablesAnimations = true }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // Count app launches even when returning to Health, Train, Plan or More.
                AppOpenDayTracker.recordOpen()
                if UserDefaults.standard.bool(forKey: DailyLocalBackup.enabledKey) {
                    let preferences = UserDefaults.standard.dictionaryRepresentation()
                    Task.detached(priority: .utility) {
                        await DailyLocalBackup.shared.runIfDue(preferences: preferences)
                    }
                }
                store.band.historyForegroundDidBecomeActive()
                store.band.resumeHistoryProcessing()
                store.band.autoConnectIfNeeded()
                store.band.refreshStepsOnForeground()
                store.refreshHealthWidget()
            }
            else { store.band.persistLiveRRArchive(force: true) }
        }
        .onAppear {
            if scenePhase == .active { store.band.historyForegroundDidBecomeActive() }
            store.refreshHealthWidget()
            AppOpenDayTracker.recordOpen()
            if UserDefaults.standard.bool(forKey: DailyLocalBackup.enabledKey) {
                let preferences = UserDefaults.standard.dictionaryRepresentation()
                Task.detached(priority: .utility) {
                    await DailyLocalBackup.shared.runIfDue(preferences: preferences)
                }
            }
            store.band.autoConnectIfNeeded()
            if fixtureWelcome || (!bandWelcomeComplete && !store.isPreview && store.band.preferredBandID == nil) {
                showBandWelcome = true
            }
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--preview-health-monitor") { homePath = [.health] }
            else if args.contains("--preview-activity") { homePath = [.gpsRun] }
            else if args.contains("--preview-activity-detail"), store.isPreview, StrapMotion.capturingFixture {
                homePath = [.activityFixture]
            }
            else if args.contains("--preview-device-glyphs"), store.isPreview, StrapMotion.capturingFixture {
                homePath = [.deviceGlyphFixture]
            }
            else if args.contains("--preview-sleep-states"), store.isPreview, StrapMotion.capturingFixture {
                homePath = [.sleepStateFixture]
            }
            else if args.contains("--preview-recovery") { homePath = [.recovery] }
            else if args.contains("--preview-strain") { homePath = [.strain] }
            else if args.contains("--preview-sleep") { homePath = [.sleepAnalysis] }
            else if args.contains("--preview-healthspan") { homePath = [.healthspan] }
            else if args.contains("--preview-health") { tab = .health }
            else if args.contains("--preview-humans") { tab = .humans }
            else if args.contains("--preview-train") { showPlan = true }
            else if args.contains("--preview-plan") { showPlan = true }
            else if args.contains("--preview-icons") { homePath = [.iconGallery] }
            else if args.contains("--preview-more") { tab = .more }
            #endif
        }
        .tint(.appAccent)
        .font(StrapTypography.body(15))
        .environmentObject(store)
        .modifier(PersonalAICoreLifecycle(store: store))
        .onChange(of: healthWidgetEnabled) { _, _ in store.refreshHealthWidget() }
        .task(id: "\(journalReminderEnabled):\(journalReminderMinutes):\(scenePhase)") {
            if scenePhase == .active {
                await JournalReminderSchedule.refresh(enabled: journalReminderEnabled, minutes: journalReminderMinutes)
            }
        }
    }

    private var navigationBar: some View {
        HStack(alignment: .bottom, spacing: StrapDesign.Navigation.spacing) {
            HStack(spacing: 0) {
                ForEach(AppTab.allCases, id: \.self) { item in
                    let selected = tab == item
                    Button {
                        guard !selected else { return }
                        StrapFeedback.selection()
                        tab = item
                    } label: {
                        navigationItem(item.label, icon: selected ? item.selectedIcon : item.icon, selected: selected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.label)
                    .accessibilityHint("Switch to \(item.label) tab")
                    .accessibilityIdentifier("tab.\(item.rawValue)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 8)
            .frame(height: StrapDesign.Navigation.height)
            .background {
                if navigationGlass {
                    RoundedRectangle(cornerRadius: StrapDesign.Navigation.pillRadius)
                        .fill(.regularMaterial)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: StrapDesign.Navigation.pillRadius)
                            .fill(.ultraThinMaterial)
                        RoundedRectangle(cornerRadius: StrapDesign.Navigation.pillRadius)
                            .fill(Color(hex: 0x1D2228).opacity(0.66))
                    }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: StrapDesign.Navigation.pillRadius)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.20), Color.white.opacity(0.05)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            }
            .shadow(color: Color.black.opacity(0.35), radius: 14, y: 6)

            coachButton
        }
        .padding(.horizontal, StrapDesign.Navigation.horizontalInset)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .animation(reduceMotion || StrapMotion.capturingFixture ? nil : StrapMotion.selection, value: tab)
    }

    private var coachButton: some View {
        Button { showCoach = true } label: {
            ZStack {
                RoundedRectangle(cornerRadius: StrapDesign.Navigation.coachRadius)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: StrapDesign.Navigation.coachRadius)
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(hex: 0x263B6B).opacity(0.82),
                                Color(hex: 0x2F2657).opacity(0.76),
                                Color(hex: 0x181C26).opacity(0.92)
                            ],
                            center: .center,
                            startRadius: 4,
                            endRadius: 42
                        )
                    )
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [Color(hex: 0x76CEFF), Color(hex: 0x787BFF), Color(hex: 0x4E92E8)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 3.0
                    )
                    .frame(width: 38, height: 38)
                    .blur(radius: 3)
                    .opacity(0.36)
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [Color(hex: 0x76CEFF), Color(hex: 0x7D7CFF), Color(hex: 0x529CF0)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.5
                    )
                    .frame(width: 38, height: 38)
                // Original geometric STRAP Coach monogram; no vendor glyph or asset.
                StrapCoachGlyph()
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
                    .frame(width: 17, height: 15)
            }
            .frame(width: StrapDesign.Navigation.coachSize, height: StrapDesign.Navigation.coachSize)
            .overlay {
                RoundedRectangle(cornerRadius: StrapDesign.Navigation.coachRadius)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.22), Color(hex: 0x6280FF).opacity(0.24)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
            }
            .shadow(color: Color(hex: 0x283B78).opacity(0.42), radius: 12, y: 5)
            .contentShape(RoundedRectangle(cornerRadius: StrapDesign.Navigation.coachRadius))
        }
        .buttonStyle(CoachOrbButtonStyle())
        .accessibilityLabel("STRAP AI Coach")
        .accessibilityHint("Open coaching chat and model settings")
        .accessibilityIdentifier("nav.aiCoach")
    }

    private func navigationItem(_ title: String, icon: String, selected: Bool) -> some View {
        VStack(spacing: StrapDesign.Layout.compactSpacing) {
            Image(systemName: icon)
                .font(.system(size: AppLayout.navIconSize, weight: selected ? .semibold : .regular))
                .accessibilityHidden(true)
            Text(title)
                .font(StrapTypography.body(10, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(selected ? Color.appFG : Color.appMuted)
        .frame(maxWidth: .infinity, minHeight: AppLayout.navHeight)
        .contentShape(Rectangle())
    }
}

private struct CoachOrbButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(reduceMotion || StrapMotion.capturingFixture ? nil : .spring(response: 0.24, dampingFraction: 0.72),
                       value: configuration.isPressed)
    }
}

private struct StrapCoachGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        // Stylized double-pulse S emblem unique to STRAP Coach.
        let w = rect.width
        let h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.10, y: h * 0.56))
        p.addLine(to: CGPoint(x: w * 0.28, y: h * 0.56))
        p.addLine(to: CGPoint(x: w * 0.41, y: h * 0.12))
        p.addLine(to: CGPoint(x: w * 0.59, y: h * 0.88))
        p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.44))
        p.addLine(to: CGPoint(x: w * 0.90, y: h * 0.44))
        return p
    }
}

extension View {
    /// Registers every pushed destination on each tab's navigation stack.
    func strapDestinations() -> some View {
        toolbar(.hidden, for: .tabBar)
            .toolbarBackground(Color.appCanvasTop, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
            switch route {
            case .health: HealthView()
            case .gpsRun: GPSRunView()
            case .recovery: MetricDetailView(recoveryMode: true)
            case .strain: MetricDetailView(recoveryMode: false)
            case .stress: StressView()
            case .journal: JournalView()
            case .sleepCoach: SleepCoachView()
            case .sleepAnalysis: SleepAnalysisView()
            case .settings: SettingsView()
            case .profile: ProfileView()
            case .dayStreak: DayStreakView()
            case .dataQuality: DataQualityView()
            case .healthspan: HealthspanView()
            case .iconGallery: IconGalleryView()
            case .metricHistory(let metric):
                MetricHistoryView(metric: metric)
            case .recoveryDay(let offset):
                MetricDetailView(recoveryMode: true, initialDayOffset: offset)
            case .strainDay(let offset):
                MetricDetailView(recoveryMode: false, initialDayOffset: offset)
            case .metricHistoryDay(let metric, let offset):
                MetricHistoryView(metric: metric, initialDayOffset: offset)
            #if DEBUG
            case .activityFixture:
                ActivityCaptureDetail()
            case .deviceGlyphFixture:
                DeviceGlyphCaptureView()
            case .sleepStateFixture:
                SleepStateCaptureView()
            #endif
            }
        }
    }
}

#if DEBUG
private struct ActivityCaptureDetail: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        if store.isPreview,
           let session = VisualCaptureFixtures.savedActivity(captureMode: StrapMotion.capturingFixture) {
            ActivityDetailView(workout: session)
        } else {
            ContentUnavailableView("Visual fixture unavailable", systemImage: "eye.slash")
        }
    }
}
#endif

private struct DailyInsightsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Screen {
                Panel {
                    CardHead(title: "Your recorded day")
                    Text("Recovery " + DetailMetric.recovery.text(store.band.recovery.score))
                        .font(StrapTypography.body(22, weight: .bold)).padding(.bottom, 12)
                    Text("HRV " + (store.lastCapture?.hrv.rmssdMS.map { String(format: "%.0f ms", $0) } ?? "—"))
                        .font(StrapTypography.body(16)).padding(.bottom, 8)
                    Text("Resting HR " + (store.measuredRestingHR.map { String(format: "%.0f bpm", $0) } ?? "—"))
                        .font(StrapTypography.body(16))
                    Hint("These are your recorded measurements and local estimates. Open each detail screen to review dated inputs and data coverage.")
                }
                NavigationLink(value: Route.recovery) { Panel { Label("Recovery details", systemImage: "heart") } }.buttonStyle(.plain)
                NavigationLink(value: Route.strain) { Panel { Label("Strain details", systemImage: "chart.bar") } }.buttonStyle(.plain)
                NavigationLink(value: Route.journal) { Panel { Label("Your journal", systemImage: "book.closed") } }.buttonStyle(.plain)
            }.strapDestinations().navigationTitle("Daily insights").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}


// The reference navigation includes Humans, not Train/Plan. Community requires
// a real service integration; never display invented people or activity.
private struct HumansView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedSegment = 0

    // Use the same dated recovery calculation as Metric History. DayMetrics
    // retains measured inputs, not a stored `recovery` field.
    private var peakRecoveryText: String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let values = store.band.days.compactMap { day -> Double? in
            guard let date = formatter.date(from: day.dateKey) else { return nil }
            return DatedRecovery.evaluate(day: day, priorDays: store.band.days, date: date,
                sleepNeedHours: store.settings.sleepNeedHours, calendar: calendar).result.score
        }
        guard let peak = values.max() else { return "—" }
        return "\(Int(peak.rounded()))%"
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Community Section", selection: $selectedSegment) {
                    Text("MY TEAMS").tag(0)
                    Text("LEADERBOARDS").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.bottom, 4)

                if selectedSegment == 0 {
                    Panel {
                        HStack(spacing: 12) {
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(Color.appAccent)
                                .frame(width: 44, height: 44)
                                .background(Color.appAccent.opacity(0.12), in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text("YOUR PERSONAL RECORDS")
                                    .font(StrapTypography.body(13, weight: .bold))
                                    .foregroundStyle(Color.appFG)
                                Text("App-open streak: \(AppOpenStreak.stored().current) days")
                                    .font(StrapTypography.body(11))
                                    .foregroundStyle(Color.appMuted)
                            }
                        }
                        .padding(.vertical, 6)
                        Divider().background(Color.appLine)
                        Text("Community syncing is not connected. Your personal records and streaks remain stored privately on-device.")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                            .lineSpacing(2)
                    }
                } else {
                    Panel {
                        SectionTitle("LOCAL RECORDS")
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("PEAK STRAIN")
                                    .font(StrapTypography.body(10, weight: .bold))
                                    .foregroundStyle(Color.appMuted)
                                Text(store.band.days.compactMap(\.strain).max().map { String(format: "%.1f", $0) } ?? (store.isPreview ? String(format: "%.1f", SampleData.strain) : "—"))
                                    .font(StrapTypography.metric(22, weight: .bold))
                                    .foregroundStyle(Color.appAccent)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("RECOVERY SCORE")
                                    .font(StrapTypography.body(10, weight: .bold))
                                    .foregroundStyle(Color.appMuted)
                                Text(peakRecoveryText)
                                    .font(StrapTypography.metric(22, weight: .bold))
                                    .foregroundStyle(Color.appGood)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }

                Panel {
                    SectionTitle("TRAINING & PLANNING")
                    NavigationLink { TrainView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "dumbbell.fill")
                                .frame(width: 24)
                                .foregroundStyle(Color.appAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("TRAINING & GPS RUN")
                                    .font(StrapTypography.body(13, weight: .bold))
                                    .foregroundStyle(Color.appFG)
                                Text("Live pace, route capture, and manual workout logger")
                                    .font(StrapTypography.body(11))
                                    .foregroundStyle(Color.appMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.appMuted)
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)

                    Divider().background(Color.appLine)

                    NavigationLink { PlanView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "calendar")
                                .frame(width: 24)
                                .foregroundStyle(Color.appAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("DAILY PLAN & SCHEDULES")
                                    .font(StrapTypography.body(13, weight: .bold))
                                    .foregroundStyle(Color.appFG)
                                Text("Sleep targets, bedtime schedules, and strain goals")
                                    .font(StrapTypography.body(11))
                                    .foregroundStyle(Color.appMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.appMuted)
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .strapTabTypography("Humans")
    }
}
