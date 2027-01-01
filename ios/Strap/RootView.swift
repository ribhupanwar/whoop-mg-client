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
    case journalDay(String)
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
    let store: AppStore
    #if DEBUG
    let tabTraceRootID: UUID? = FixtureTabNavigationTrace.shared == nil ? nil : UUID()
    #endif

    init() {
        LaunchMemoryTrace.shared.record(.storeInitBegan)
        store = AppStore()
        LaunchMemoryTrace.shared.record(.storeInitFinished)
    }
}

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .caption2) private var navigationLabelSize: CGFloat = 11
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
    @StateObject private var biometricLock = AppBiometricLock.shared
    private var store: AppStore { owner.store }
    @State private var tab: AppTab = .home
    @State private var navigationViewportWidth = StrapDesign.Navigation.referenceViewportWidth
    @State private var rootNavigationBarTop: CGFloat?

    private var navigationHeight: CGFloat {
        StrapDesign.Navigation.referenceBarHeight(viewportWidth: navigationViewportWidth)
    }
    @State private var showInsights = false
    @State private var showPlan = false
    @State private var showCoach = false
    @State private var showBandWelcome = false
    @State private var openPairingAfterWelcome = false
    @State private var showPairing = false
    @State private var homePath: [Route] = []
    @State private var healthPath: [Route] = []
    @State private var morePath: [Route] = []

    private var showsTabCapsule: Bool {
        let route: Route?
        switch tab {
        case .home: route = homePath.last
        case .health: route = healthPath.last
        case .more: route = morePath.last
        default: return true
        }

        switch route {
        case .health, .healthspan, .stress, .sleepAnalysis,
             .recovery, .recoveryDay, .strain, .strainDay, .metricHistory, .metricHistoryDay:
            return false
        default:
            return true
        }
    }

    private var fixtureWelcome: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--preview-welcome")
        #else
        false
        #endif
    }

    var body: some View {
        // Do not wrap the navigation hierarchy in hit-testing, opacity or
        // accessibility modifiers while the optional lock is disabled.
        // RootView continues to own the same AppStore and navigation bindings
        // when the preference changes; the secured branch is stable across
        // ordinary lock/unlock transitions.
        if biometricLock.isEnabled {
            navigationShell
                .opacity(biometricLock.shouldShieldContent ? 0 : 1)
                .allowsHitTesting(!biometricLock.shouldShieldContent)
                .disabled(biometricLock.shouldShieldContent)
                .accessibilityHidden(biometricLock.shouldShieldContent)
                .overlay {
                    if biometricLock.shouldShieldContent {
                        VStack(spacing: 16) {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 42))
                                .foregroundStyle(Color.appAccent)
                            Text("STRAP Locked")
                                .font(StrapTypography.body(18, weight: .bold))
                                .foregroundStyle(Color.appFG)
                            if let err = biometricLock.lastError {
                                Text(err)
                                    .font(StrapTypography.body(12))
                                    .foregroundStyle(Color.appMuted)
                                    .multilineTextAlignment(.center)
                            }
                            if !biometricLock.isUnlocked {
                                Button("Unlock with Face ID / Passcode") {
                                    Task { await biometricLock.unlockWithDeviceAuth() }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.appAccent)
                                .disabled(biometricLock.isAuthenticating)
                            }
                        }
                        .padding(32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.appBG.ignoresSafeArea())
                        .background(Color.black.ignoresSafeArea())
                        .accessibilityAddTraits(.isModal)
                        .accessibilityIdentifier("securityLock.overlay")
                    }
                }
        } else {
            navigationShell
        }
    }

    private var navigationShell: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $homePath) {
                HomeView(openPlan: { showPlan = true }, openInsights: { showInsights = true },
                         openMore: { tab = .more })
                    .strapDestinations(reservesRootNavigationBar: true)
            }
            .font(StrapTypography.body(15))
            .tabItem { Label(AppTab.home.label, systemImage: AppTab.home.icon) }
            .tag(AppTab.home)

            NavigationStack(path: $healthPath) {
                HealthHubView()
                    .strapDestinations(reservesRootNavigationBar: true)
            }
            .font(StrapTypography.body(15))
            .tabItem { Label(AppTab.health.label, systemImage: AppTab.health.icon) }
            .tag(AppTab.health)

            NavigationStack {
                HumansView()
                    .strapDestinations(reservesRootNavigationBar: true)
            }
            .font(StrapTypography.body(15))
            .tabItem { Label(AppTab.humans.label, systemImage: AppTab.humans.icon) }
            .tag(AppTab.humans)

            NavigationStack(path: $morePath) {
                MoreView(openCoach: { showCoach = true })
                    .strapDestinations(reservesRootNavigationBar: true)
            }
            .font(StrapTypography.body(15))
            .tabItem { Label(AppTab.more.label, systemImage: AppTab.more.icon) }
            .tag(AppTab.more)
        }
        .preferredColorScheme(preferredAppearance)
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            navigationBar
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .global).minY
                } action: { top in
                    rootNavigationBarTop = top.isFinite ? top : nil
                    #if DEBUG
                    traceTabNavigation(.barGeometry)
                    #endif
                }
        }
        .environment(\.workoutRootNavigationBarTop, rootNavigationBarTop)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width.isFinite && width > 0 && abs(width - navigationViewportWidth) >= 0.5 {
                navigationViewportWidth = width
                #if DEBUG
                traceTabNavigation(.viewportGeometry)
                #endif
            }
        }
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
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                #if DEBUG
                traceTabNavigation(.activeStart)
                #endif
                LaunchMemoryTrace.shared.record(.foregroundBegan)
                store.band.historyForegroundDidBecomeActive()
                // Count app launches even when returning to Health, Train, Plan or More.
                AppOpenDayTracker.recordOpen()
                if UserDefaults.standard.bool(forKey: DailyLocalBackup.enabledKey) {
                    Task.detached(priority: .utility) {
                        LaunchMemoryTrace.shared.record(.dailyBackupCheckBegan)
                        let checkedDue = await DailyLocalBackup.shared.runIfDueDeferred()
                        LaunchMemoryTrace.shared.record(checkedDue ? .dailyBackupDueCheckReturned : .dailyBackupNotDueCheckReturned)
                    }
                }
                store.refreshHealthWidget()
                LaunchMemoryTrace.shared.record(.foregroundFinished)
                #if DEBUG
                traceTabNavigation(.activeEnd)
                #endif
            } else {
                #if DEBUG
                traceTabNavigation(phase == .background ? .background : .inactive)
                #endif
                store.band.historySceneDidBecomeInactive()
                if phase == .background { store.band.persistLiveRRArchive(force: true) }
            }
        }
        .onAppear {
            LaunchMemoryTrace.shared.record(.rootAppeared)
            #if DEBUG
            traceTabNavigation(.rootAppeared)
            #endif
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
            traceTabNavigation(.rootConfigured)
            #endif
        }
        #if DEBUG
        .onChange(of: tab) { previous, _ in
            traceTabNavigation(.tabChanged, previous: previous)
        }
        .onChange(of: homePath) { _, _ in traceTabNavigation(.homePathChanged) }
        .onChange(of: healthPath) { _, _ in traceTabNavigation(.healthPathChanged) }
        .onChange(of: morePath) { _, _ in traceTabNavigation(.morePathChanged) }
        #endif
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

    #if DEBUG
    /// Passive, private synthetic fixture events. No new gestures, overlays,
    /// state changes, navigation, waiting or sensor reads.
    private func traceTabNavigation(_ event: FixtureTabNavigationTrace.EventKind,
                                    requested: AppTab? = nil, previous: AppTab? = nil) {
        guard store.isPreview, let trace = FixtureTabNavigationTrace.shared,
              let rootID = owner.tabTraceRootID,
              let current = FixtureTabNavigationTrace.TabName(rawValue: tab.rawValue) else { return }
        let homeTop: FixtureTabNavigationTrace.PathTop
        switch homePath.last {
        case nil: homeTop = .empty
        case .sleepAnalysis?: homeTop = .sleepAnalysis
        case .settings?: homeTop = .settings
        default: homeTop = .other
        }
        trace.record(event, snapshot: .init(
            rootID: rootID, tab: current,
            requested: requested.flatMap { FixtureTabNavigationTrace.TabName(rawValue: $0.rawValue) },
            previous: previous.flatMap { FixtureTabNavigationTrace.TabName(rawValue: $0.rawValue) },
            homeDepth: homePath.count, homeTop: homeTop, healthDepth: healthPath.count, moreDepth: morePath.count,
            barTop: rootNavigationBarTop.map { Double($0) }, viewportWidth: Double(navigationViewportWidth)))
    }
    #endif

    private var navigationBar: some View {
        HStack(alignment: .bottom, spacing: StrapDesign.Navigation.spacing) {
            if showsTabCapsule {
                tabCapsule
            } else {
                Spacer(minLength: 0)
            }
            coachButton
        }
        .padding(.horizontal, StrapDesign.Navigation.inset)
        .padding(.top, 3)
        .padding(.bottom, 2)
        .background(alignment: .bottom) {
            if tab == .home && showsTabCapsule && !reduceTransparency {
                // A passive fade behind the floating controls, never over their
                // hit areas. The content's safe-area reservation is unchanged.
                LinearGradient(stops: [
                    .init(color: .appHomeBottomFade.opacity(0), location: 0),
                    .init(color: .appHomeBottomFade.opacity(0.45), location: 0.42),
                    .init(color: .appHomeBottomFade, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                    .frame(height: 110)
                    .frame(maxWidth: .infinity)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion || StrapMotion.capturingFixture ? nil : StrapMotion.selection, value: tab)
    }

    private var tabCapsule: some View {
        let shape = RoundedRectangle(cornerRadius: StrapDesign.Navigation.pillRadius)
        return HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { item in
                let selected = tab == item
                Button {
                    // Read the current binding, not the selection captured by an earlier render.
                    #if DEBUG
                    traceTabNavigation(.actionEntry, requested: item)
                    #endif
                    guard tab != item else {
                        #if DEBUG
                        traceTabNavigation(.actionIgnored, requested: item)
                        #endif
                        return
                    }
                    StrapFeedback.selection()
                    #if DEBUG
                    traceTabNavigation(.feedbackReturned, requested: item)
                    #endif
                    tab = item
                    #if DEBUG
                    traceTabNavigation(.actionAssigned, requested: item)
                    #endif
                } label: {
                    navigationItem(item, selected: selected)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.label)
                .accessibilityHint("Switch to \(item.label) tab")
                .accessibilityIdentifier("tab.\(item.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityRemoveTraits(selected ? [] : .isSelected)
            }
        }
        .padding(.horizontal, 3)
        .background {
            Group {
                if reduceTransparency {
                    shape.fill(Color.appNavBarBG)
                } else {
                    let material: Material = navigationGlass ? .regularMaterial : .ultraThinMaterial
                    shape.fill(material)
                        .overlay {
                            shape.fill(.linearGradient(
                                colors: [Color.appNavGlassTop.opacity(0.76), Color.appNavGlassBottom.opacity(0.78)],
                                startPoint: .top, endPoint: .bottom
                            ))
                        }
                }
            }
            // The material and gradient are decoration, never a tap target.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay {
            shape.strokeBorder(
                .linearGradient(colors: [Color.appFG.opacity(0.12), Color.appFG.opacity(0.025)],
                                startPoint: .top, endPoint: .bottom),
                lineWidth: 0.8
            )
            .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.18), radius: 9, y: 4)
    }

    private var coachButton: some View {
        let shape = RoundedRectangle(cornerRadius: StrapDesign.Navigation.coachRadius)
        let glow = LinearGradient(colors: [Color(hex: 0x9281FF), Color(hex: 0x7594FF), Color(hex: 0x64D0F7)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        return Button {
            showCoach = true
        } label: {
            ZStack {
                Circle().strokeBorder(glow, lineWidth: 2)
                    .blur(radius: reduceTransparency ? 0 : 5)
                    .opacity(reduceTransparency ? 0 : 0.65)
                    .frame(width: 30, height: 30)
                Circle().strokeBorder(glow, lineWidth: 1.1)
                    .frame(width: 30, height: 30)
                StrapCoachSignal()
                    .stroke(.white, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                    .frame(width: 18, height: 15)
                    .accessibilityHidden(true)
            }
            .frame(width: navigationHeight, height: navigationHeight)
            .background {
                if reduceTransparency {
                    shape.fill(Color(hex: 0x29303C))
                } else {
                    shape.fill(.linearGradient(
                        colors: [Color(hex: 0x38354D), Color(hex: 0x282F3B), Color(hex: 0x1C2831)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                }
            }
            .overlay {
                shape.strokeBorder(glow.opacity(0.28), lineWidth: 0.8).allowsHitTesting(false)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("STRAP AI Coach")
        .accessibilityHint("Open coaching chat and model settings")
        .accessibilityIdentifier("nav.aiCoach")
    }

    private func navigationItem(_ item: AppTab, selected: Bool) -> some View {
        VStack(spacing: 3) {
            FloatingTabGlyph(tab: item)
                .stroke(style: StrokeStyle(lineWidth: selected ? 1.55 : 1.35, lineCap: .round, lineJoin: .round))
                .frame(width: AppLayout.navIconSize, height: AppLayout.navIconSize)
                .accessibilityHidden(true)
            Text(item.label)
                .font(StrapTypography.body(navigationLabelSize, weight: selected ? .semibold : .regular))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(selected ? Color.appFG : Color.appMuted.opacity(0.82))
        .frame(maxWidth: .infinity, minHeight: navigationHeight)
        .contentShape(Rectangle())
    }
}

/// STRAP's independent compact signal mark, with an unfilled line so the
/// Coach button reads as a light signal rather than an equalizer.
struct StrapCoachSignal: Shape {
    func path(in rect: CGRect) -> Path {
        let inset = rect.insetBy(dx: 1.0, dy: 1.0)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: inset.minX + x * inset.width, y: inset.minY + y * inset.height)
        }
        var path = Path()
        path.move(to: point(0.03, 0.24))
        path.addLine(to: point(0.25, 0.82))
        path.addLine(to: point(0.49, 0.32))
        path.addLine(to: point(0.68, 0.70))
        path.addLine(to: point(0.97, 0.13))
        return path
    }
}

private struct FloatingTabGlyph: Shape {
    let tab: AppTab

    func path(in rect: CGRect) -> Path {
        var path = Path()

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width / 24, y: rect.minY + y * rect.height / 24)
        }

        func line(_ points: [(CGFloat, CGFloat)]) {
            guard let first = points.first else { return }
            path.move(to: point(first.0, first.1))
            for (x, y) in points.dropFirst() { path.addLine(to: point(x, y)) }
        }

        switch tab {
        case .home:
            line([(1.5, 11), (12, 2), (22.5, 11)])
            line([(5, 10), (5, 21.5), (19, 21.5), (19, 10)])
            line([(8, 16.5), (10.5, 14), (13, 15.5), (16, 12)])
        case .health:
            path.move(to: point(12, 6))
            path.addCurve(to: point(3, 12), control1: point(5.5, 0), control2: point(0, 6))
            path.addQuadCurve(to: point(12, 22), control: point(9, 19.5))
            path.addQuadCurve(to: point(21, 12), control: point(15, 19.5))
            path.addCurve(to: point(12, 6), control1: point(24, 6), control2: point(18.5, 0))
            line([(6, 12.5), (9, 12.5), (10.5, 9.5), (12.5, 16), (14, 11.5), (15.5, 12.5), (18, 12.5)])
        case .humans:
            let heads: [(CGFloat, CGFloat, CGFloat)] = [(12, 5.5, 2.4), (4.2, 8, 1.85), (19.8, 8, 1.85)]
            for (x, y, radius) in heads {
                let origin = point(x - radius, y - radius)
                path.addEllipse(in: CGRect(origin: origin,
                                           size: CGSize(width: rect.width * radius / 12,
                                                        height: rect.height * radius / 12)))
            }
            line([(8.5, 21), (8.5, 12), (10, 10.5), (14, 10.5), (15.5, 12), (15.5, 21)])
            line([(1.5, 19), (1.5, 13), (3, 11.8), (5.5, 11.8)])
            line([(18.5, 11.8), (21, 11.8), (22.5, 13), (22.5, 19)])
        default:
            line([(2, 5), (22, 5)])
            line([(2, 12), (22, 12)])
            line([(2, 19), (22, 19)])
        }
        return path
    }
}

extension View {
    /// Registers every pushed destination on each tab's navigation stack.
    func strapDestinations(reservesRootNavigationBar: Bool = false) -> some View {
        toolbar(.hidden, for: .tabBar)
            .toolbarBackground(Color.appCanvasTop, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
            switch route {
            case .health: HealthView()
            case .gpsRun: GPSRunView(reservesRootNavigationBar: reservesRootNavigationBar)
            case .recovery: MetricDetailView(recoveryMode: true)
            case .strain: MetricDetailView(recoveryMode: false)
            case .stress: StressView()
            case .journal: JournalView()
            case .journalDay(let key): JournalView(initialDayKey: key)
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
