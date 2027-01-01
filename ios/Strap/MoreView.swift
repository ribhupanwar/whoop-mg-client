import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// One metadata source for the production menu labels, icons and UI test identifiers.
enum MoreMenuItem: String, CaseIterable {
    case deviceSettings
    case connectionSync
    case bandAlarms
    case sleepPlanner
    case journal
    case trainingPlan
    case guidedBreathing
    case healthIntegrations
    case dataImportExport
    case backupRestore
    case healthActivitySettings
    case notifications
    case appPreferences
    case homeWidgets
    case appInformation
    case diagnosticsSupport

    var metadata: (title: String, icon: String, section: String) {
        switch self {
        case .deviceSettings: return ("Device Settings", "applewatch", "DEVICE")
        case .connectionSync: return ("Connection & Sync", "arrow.triangle.2.circlepath", "DEVICE")
        case .bandAlarms: return ("Band Alarms", "alarm", "DEVICE")
        case .sleepPlanner: return ("Sleep Planner", "moon.stars", "HEALTH & ACTIVITY")
        case .journal: return ("Journal", "book.closed", "HEALTH & ACTIVITY")
        case .trainingPlan: return ("Training Plan", "calendar", "HEALTH & ACTIVITY")
        case .guidedBreathing: return ("Guided Breathing", "wind", "HEALTH & ACTIVITY")
        case .healthIntegrations: return ("Health Integrations", "link.circle", "DATA & INTEGRATIONS")
        case .dataImportExport: return ("Data Import & Export", "tray.and.arrow.down", "DATA & INTEGRATIONS")
        case .backupRestore: return ("Backup & Restore", "clock.arrow.circlepath", "DATA & INTEGRATIONS")
        case .healthActivitySettings: return ("Health & Activity Settings", "heart.text.square", "DATA & INTEGRATIONS")
        case .notifications: return ("Notifications", "bell", "PREFERENCES")
        case .appPreferences: return ("App Preferences", "gearshape", "PREFERENCES")
        case .homeWidgets: return ("Home Screen Widgets", "square.grid.2x2", "WIDGETS & LIVE ACTIVITIES")
        case .appInformation: return ("App Information", "info.circle", "ABOUT")
        case .diagnosticsSupport: return ("Diagnostics & Support", "wrench.and.screwdriver", "ADVANCED TOOLS")
        }
    }

    var accessibilityID: String { "more." + rawValue }
}

/// Entry point for device controls, settings, local data and advanced tools.
struct MoreView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage(ProfileView.nameKey) private var displayName = ""
    var openCoach: () -> Void = {}

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: AppLayout.cardSpacing) {
                profileHeaderCard

                // SECTION 1: DEVICE
                MoreSettingsCard("DEVICE") {
                    NavigationLink { DeviceSettingsView() } label: {
                        moreRow(.deviceSettings, subtitle: deviceSettingsSubtitle)
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.deviceSettings.accessibilityID)

                    Divider().overlay(Color.appLine)

                    NavigationLink { ConnectionSyncView() } label: {
                        moreRow(.connectionSync, subtitle: store.band.connectionPresentation.title)
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.connectionSync.accessibilityID)

                    Divider().overlay(Color.appLine)

                    NavigationLink { BandAlarmsView() } label: {
                        moreRow(.bandAlarms, subtitle: bandAlarmsSubtitle)
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.bandAlarms.accessibilityID)
                }

                MoreSettingsCard("HEALTH & ACTIVITY") {
                    NavigationLink(value: Route.sleepCoach) {
                        moreRow(.sleepPlanner, subtitle: "Sleep need, bedtime & wake schedule")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.sleepPlanner.accessibilityID)

                    Divider().overlay(Color.appLine)

                    NavigationLink(value: Route.journal) {
                        moreRow(.journal, subtitle: "Daily behaviors and notes")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.journal.accessibilityID)

                    Divider().overlay(Color.appLine)

                    NavigationLink { PlanView() } label: {
                        moreRow(.trainingPlan, subtitle: "Daily goals and schedule")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.trainingPlan.accessibilityID)

                    Divider().overlay(Color.appLine)

                    NavigationLink { StrapGuidedBreathingView() } label: {
                        moreRow(.guidedBreathing, subtitle: "Optional paced breathing session")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.guidedBreathing.accessibilityID)
                }

                MoreSettingsCard("DATA & INTEGRATIONS") {
                    NavigationLink { AppleHealthImportView() } label: {
                        moreRow(.healthIntegrations, subtitle: "Apple Health, WorkoutPort & Strava")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.healthIntegrations.accessibilityID)

                    Divider().overlay(Color.appLine)

                    NavigationLink { WatchRouteImportView() } label: {
                        MoreSettingsDetailRow(title: "Apple Watch Routes", icon: "applewatch",
                                              subtitle: "Import or review saved routes", accessory: .navigation)
                    }
                    .buttonStyle(MoreSettingsPressStyle())

                    Divider().overlay(Color.appLine)

                    NavigationLink { DataManagementView() } label: {
                        moreRow(.dataImportExport, subtitle: "Backup, restore, WHOOP archive & captures")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.dataImportExport.accessibilityID)

                    Divider().overlay(Color.appLine)

                    NavigationLink { BackupRestoreSettingsView() } label: {
                        moreRow(.backupRestore, subtitle: "Schedule, retention, export & restore")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.backupRestore.accessibilityID)
                    Divider().overlay(Color.appLine)

                    NavigationLink { SettingsView() } label: {
                        moreRow(.healthActivitySettings, subtitle: "Profile, heart rate zones & sleep need")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.healthActivitySettings.accessibilityID)
                }

                // SECTION 3: PREFERENCES
                MoreSettingsCard("PREFERENCES") {
                    NavigationLink { NotificationSettingsView() } label: {
                        moreRow(.notifications, subtitle: "Wake alarm & schedule alerts")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.notifications.accessibilityID)

                    Divider().overlay(Color.appLine)

                    NavigationLink { AppPreferencesView() } label: {
                        moreRow(.appPreferences, subtitle: "Appearance, widget privacy & research")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.appPreferences.accessibilityID)
                }

                MoreSettingsCard("WIDGETS & LIVE ACTIVITIES") {
                    NavigationLink { StrapWidgetGuideView() } label: {
                        moreRow(.homeWidgets, subtitle: "Health, steps, workouts & Dynamic Island")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.homeWidgets.accessibilityID)
                }

                MoreSettingsCard("ADVANCED TOOLS") {
                    Button(action: openCoach) {
                        MoreSettingsDetailRow(title: "STRAP AI Coach", icon: "bubble.left.and.text.bubble.right",
                                              subtitle: "Coaching chat and provider settings", accessory: .navigation)
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier("more.aiCoach")

                    Divider().overlay(Color.appLine)

                    NavigationLink { PersonalAICoreView() } label: {
                        MoreSettingsDetailRow(title: "STRAP AI Core", icon: "cpu",
                                              subtitle: "Personal learning and accuracy tools", accessory: .navigation)
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier("more.aiCore")

                    Divider().overlay(Color.appLine)

                    NavigationLink { DiagnosticsSupportView() } label: {
                        moreRow(.diagnosticsSupport, subtitle: "System diagnostics and documentation")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.diagnosticsSupport.accessibilityID)
                }

                // SECTION 4: ABOUT
                MoreSettingsCard("ABOUT") {
                    NavigationLink { AppInfoView() } label: {
                        moreRow(.appInformation, subtitle: "Version 1.0 (Build \(BuildInfo.revision))")
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .accessibilityIdentifier(MoreMenuItem.appInformation.accessibilityID)
                }
            }
        }
        .strapTabTypography("More")
    }

    private var deviceSettingsSubtitle: String {
        let name = store.band.bandName ?? store.band.preferredBandName ?? "STRAP Band"
        let status = store.band.connectionPresentation.title
        let battery = store.band.batteryPresentation
        if battery.percent != nil {
            return "\(name) · \(status) · \(battery.compactText)"
        }
        return "\(name) · \(status)"
    }

    private var bandAlarmsSubtitle: String {
        guard WakeAlarm.isEnabled else { return "Alarm off" }
        guard let next = WakeAlarm.nextWakeDate() else { return "Alarm off" }
        let timeStr = DateFormatter.localizedString(from: next, dateStyle: .none, timeStyle: .short)
        if store.band.isCurrentBandAlarmAcknowledged(for: next) {
            return "Band acknowledged · \(timeStr)"
        } else {
            return "Pending sync · \(timeStr)"
        }
    }

    private var profileHeaderCard: some View {
        NavigationLink(value: Route.profile) {
            HStack(spacing: 14) {
                ProfileAvatarView(size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName.isEmpty ? "Your profile" : displayName)
                        .font(StrapTypography.body(18, weight: .bold))
                        .foregroundStyle(Color.appFG)
                        .lineLimit(1)
                    Text("Edit name and avatar")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(StrapTypography.body(15, weight: .bold))
                    .foregroundStyle(Color.appMuted)
            }
            .padding(AppLayout.cardInset)
            .background(LinearGradient.appCard, in: RoundedRectangle(cornerRadius: AppLayout.cardRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(MoreSettingsPressStyle())
        .accessibilityIdentifier("more.profile")
    }

    private func moreRow(_ item: MoreMenuItem, subtitle: String) -> some View {
        MoreSettingsDetailRow(title: item.metadata.title, icon: item.metadata.icon,
                              subtitle: subtitle, accessory: .navigation)
    }
}

 
/// Explicit backup controls, with no claim of guaranteed background execution.
private struct BackupRestoreSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage(DailyLocalBackup.enabledKey) private var enabled = false
    @AppStorage(DailyLocalBackup.intervalKey) private var cadence = 86_400
    @AppStorage(DailyLocalBackup.retentionKey) private var retention = 30
    @AppStorage(DailyLocalBackup.repositoryLimitKey) private var repositoryLimit = 0
    @AppStorage(DailyLocalBackup.repositoryBudgetPauseKey) private var repositoryBudgetPause = ""
    @State private var openFilesAfterBackup = false
    @State private var lastHandoff: ExternalBackupTransport.Receipt?
    @State private var filesGate = ExternalBackupTransport.Gate()
    @State private var presentedFilesRequest: ExternalBackupTransport.Request?
    @ObservedObject private var coordinator = PortableBackupCoordinator.shared
    @State private var busy = false
    @State private var exported: URL?
    @State private var exportedIsMultipart = false
    @State private var exportedPartCount = 1
    @State private var message: String?
    @State private var portableStatus: PortableChunkedBackup.PendingStatus = .none
    @State private var confirmDiscardPortable = false
    @State private var expectedDiscardPortable: PortableChunkedBackup.PendingStatus?
    private var isBackupBusy: Bool { busy || coordinator.isRunning }
    private enum BackupMode: Equatable, Sendable { case legacy, portableFresh, portableResume }
    private struct PendingFilesConsent {
        let mode: BackupMode
        let expectedPortable: PortableChunkedBackup.PendingStatus?
    }
    @State private var pendingFilesConsent: PendingFilesConsent?
    @State private var confirmingFilesConsent = false

    var body: some View {
        Form {
            Section("Automatic backups") {
                Toggle("Enable automatic local backups", isOn: $enabled)
                Picker("Back Up When", selection: $cadence) {
                    Text("Hourly").tag(3_600)
                    Text("Every 6 hours").tag(21_600)
                    Text("Every 12 hours").tag(43_200)
                    Text("Daily").tag(86_400)
                    Text("Weekly").tag(604_800)
                    Text("Manual only").tag(0)
                }
                Picker("Automatic backup store limit", selection: $repositoryLimit) {
                    ForEach(DailyLocalBackup.repositoryLimitChoices, id: \.self) { gib in
                        Text(gib == 0 ? "No limit" : "\(gib) GiB").tag(gib)
                    }
                }
                Text("Limits logical stored bytes in the private automatic chunk repository only, not total app storage. With a limit selected, existing copies are preserved and new local backups pause when a generation cannot safely fit; no automatic pruning. Changes govern future generations; a backup already writing may finish. Preparing a snapshot can still need additional free space. Manual external backup and restore are unaffected.")
                    .font(.footnote)
                Picker("Keep Backups For", selection: $retention) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("Until I delete them").tag(0)
                }
                .disabled(repositoryLimit != 0)
                Text("Scheduled backups preserve committed records and retained evidence inside STRAP when the app is active. They do not verify the live capture fence. Create a manual backup after sync finishes for that verification. iOS does not guarantee exact background timing. The newest archive is protected.")
                    .font(.footnote)
            }
            Section("Optional Files / cloud handoff") {
                Toggle("Open Save to Files after the next manual backup", isOn: $openFilesAfterBackup)
                    .disabled(busy)
                Text("Off by default. Choose the destination each time in the system Files picker; previously saved export folders are not reused automatically. Select Google Drive, Dropbox or iCloud Drive if available. ZIPs contain private health data and are not app-encrypted. STRAP does not verify destination bytes or cloud upload.")
                    .font(.footnote)
                if let lastHandoff {
                    LabeledContent("Last Files handoff", value: lastHandoff.handedOffAt.formatted())
                    LabeledContent("Saved snapshot", value: lastHandoff.snapshotCreatedAt.formatted())
                    Text("Historical system handoff only. Check that the ZIP is available in your chosen provider. Use the existing Restore preview to validate it before relying on it.")
                        .font(.footnote)
                }
                Text("Local automatic backups remain unchanged. An exported ZIP is a temporary local file that iOS may reclaim; save it to a trusted destination. Files providers may also cache copies on this iPhone. There is no automatic or background cloud backup.")
                    .font(.footnote)
            }
            Section("Backup now") {
                Button(isBackupBusy ? "Creating backup…" : (openFilesAfterBackup ? "Create backup & open Files" : "Create backup ZIP")) {
                    requestBackup()
                }
                .disabled(isBackupBusy)
                if let exported {
                    ShareLink(exportedIsMultipart ? "Share backup folder (\(exportedPartCount) parts)" : "Share backup ZIP", item: exported)
                        .disabled(isBackupBusy)
                }
            }
            Section("Large history backup") {
                Text("For history larger than the standard ZIP limit. Creates a verified chunked ZIP using a consistent saved snapshot. The ZIP is private health data, not app-encrypted; choose a trusted destination.")
                    .font(.footnote)
                switch portableStatus {
                case .none:
                    Button(openFilesAfterBackup ? "Create large backup & open Files" : "Create large backup ZIP") { requestBackup(mode: .portableFresh) }
                        .disabled(isBackupBusy)
                case .ready(let date, let jobID):
                    Text("Saved backup snapshot: " + date.formatted() + ". Resume reuses verified chunks from this date; it does not include later changes.")
                        .font(.footnote)
                    Button(openFilesAfterBackup ? "Resume saved backup & open Files" : "Resume / export saved backup ZIP") {
                        let expected = PortableChunkedBackup.PendingStatus.ready(date, jobID)
                        requestBackup(mode: .portableResume, expectedPortable: expected)
                    }
                        .disabled(isBackupBusy)
                case .incomplete:
                    Text("Backup preparation was interrupted before a verified snapshot was saved. Discard the temporary preparation and start again.")
                        .font(.footnote)
                }
                if portableStatus != .none {
                    Button("Discard temporary backup preparation", role: .destructive) {
                        expectedDiscardPortable = portableStatus
                        confirmDiscardPortable = true
                    }
                        .disabled(isBackupBusy)
                }
                if coordinator.isRunning {
                    Button("Pause large backup (after current step)") { coordinator.cancelActiveJob() }
                }
                Text("Confirm that the ZIP is saved in your chosen provider before explicitly discarding temporary preparation. STRAP never removes it after the Files handoff. An interrupted ZIP may need to be rebuilt from the same saved snapshot.")
                    .font(.footnote)
            }
            Section("Restore") {
                NavigationLink("View and restore backups") { DataManagementView() }
                Text("Restores use STRAP's existing validated restore workflow. Review the archive before restoring.")
                    .font(.footnote)
            }
            Section("Status") {
                if let receipt = DailyLocalBackup.recordedReceipt() {
                    LabeledContent("Last verified automatic snapshot", value: receipt.capturedAt.formatted())
                    Text("Verified at " + receipt.verifiedAt.formatted() + ". Current restore availability is checked separately.")
                        .font(.footnote)
                } else if let date = UserDefaults.standard.object(forKey: DailyLocalBackup.lastSuccessKey) as? Date {
                    LabeledContent("Previous recorded backup (unverified)", value: date.formatted())
                } else {
                    Text("No verified automatic backup recorded yet")
                }
                if let raw = UserDefaults.standard.string(forKey: DailyLocalBackup.verificationStateKey),
                   let status = DailyLocalBackup.VerificationState(rawValue: raw) {
                    Text(status.explanation).font(.footnote)
                }
                if !repositoryBudgetPause.isEmpty {
                    Text("Last scheduled attempt: " + repositoryBudgetPause).font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let error = UserDefaults.standard.string(forKey: DailyLocalBackup.lastErrorKey) {
                    Text(error).foregroundStyle(.red)
                }
                if coordinator.state.phase != .idle && !coordinator.state.message.isEmpty {
                    LabeledContent("Last manual backup", value: coordinator.state.phase.rawValue.capitalized)
                    Text(coordinator.state.message)
                        .font(.footnote)
                        .foregroundStyle(coordinator.state.phase == .failed ? .red : .secondary)
                }
                if let message { Text(message).font(.footnote) }
            }
        }
        .navigationTitle("Backup & Restore")
        .onAppear { lastHandoff = ExternalBackupTransport.lastReceipt(); refreshPortableStatus() }
        // Privacy consent always needs an explicit, accessible Cancel action;
        // an adaptive action sheet may omit that control.
        .alert("Export a private backup using Files?", isPresented: $confirmingFilesConsent) {
            Button("Create backup & open Files") {
                guard let consent = pendingFilesConsent else { return }
                pendingFilesConsent = nil
                Task { await createBackup(mode: consent.mode, expectedPortable: consent.expectedPortable,
                                          useFilesExport: true) }
            }
            Button("Cancel", role: .cancel) {
                pendingFilesConsent = nil
                openFilesAfterBackup = false
            }
        } message: {
            Text("You choose the destination in the system picker. The provider may upload this unencrypted health-data ZIP. STRAP will retain your local backup and cannot confirm remote upload.")
        }
        .sheet(item: $presentedFilesRequest) { request in
            BackupFilesExportPicker(request: request) { completion in
                finishFilesHandoff(completion)
            }
        }
        .confirmationDialog("Discard only the temporary large backup preparation?", isPresented: $confirmDiscardPortable, titleVisibility: .visible) {
            Button("Discard preparation", role: .destructive) {
                guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                      let expected = expectedDiscardPortable else { return }
                expectedDiscardPortable = nil
                busy = true
                Task {
                    defer { busy = false; refreshPortableStatus() }
                    do {
                        let discarded = try await Task.detached(priority: .userInitiated) {
                            try PortableChunkedBackup.discardPending(support: support, expected: expected)
                        }.value
                        if !discarded { message = "Backup preparation changed; nothing was discarded." }
                    } catch { message = error.localizedDescription }
                }
            }
        } message: {
            Text("Live history, earlier backups and any already exported ZIP are unchanged.")
        }
    }

    private func refreshPortableStatus() {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        portableStatus = PortableChunkedBackup.pendingStatus(support: support)
        if message == nil, let persisted = UserDefaults.standard.string(forKey: Self.lastManualMessageKey), !persisted.isEmpty {
            message = persisted
        }
    }

    private static let lastManualMessageKey = "strap.backup.manual.lastMessage.v1"

    private func recordBackupMessage(_ text: String) {
        message = text
        UserDefaults.standard.set(text, forKey: Self.lastManualMessageKey)
    }

    @MainActor private func requestBackup(mode: BackupMode = .legacy,
                                          expectedPortable: PortableChunkedBackup.PendingStatus? = nil) {
        guard !isBackupBusy else { return }
        if openFilesAfterBackup {
            pendingFilesConsent = PendingFilesConsent(mode: mode, expectedPortable: expectedPortable)
            confirmingFilesConsent = true
        } else {
            Task { await createBackup(mode: mode, expectedPortable: expectedPortable) }
        }
    }

    @MainActor private func finishFilesHandoff(_ completion: ExternalBackupTransport.Completion) {
        guard let request = filesGate.take(completion.requestID) else { return }
        if presentedFilesRequest?.id == completion.requestID { presentedFilesRequest = nil }
        if completion.outcome == .cancelled {
            message = "Files export cancelled. STRAP did not remove your local backup or saved preparation; temporary ZIPs may be reclaimed by iOS."
            busy = false
            return
        }
        Task {
            defer { busy = false }
            do {
                guard let receipt = try await Task.detached(priority: .userInitiated, operation: {
                    try ExternalBackupTransport.receipt(for: request, outcome: completion.outcome,
                        callbackAt: completion.callbackAt)
                }).value else { return }
                if try ExternalBackupTransport.record(receipt) {
                    lastHandoff = ExternalBackupTransport.lastReceipt()
                }
                let label = request.isMultipart ? "multipart backup folder" : "ZIP"
                message = "System Files handoff completed; destination bytes and cloud upload are not verified. Check the saved \(label) in your selected provider before relying on it."
            } catch {
                let label = request.isMultipart ? "multipart backup" : "ZIP"
                message = "Files handoff could not be tied to the verified local \(label). Check the provider copy; no handoff receipt was recorded. " + error.localizedDescription
            }
        }
    }

    @MainActor private func createBackup(mode: BackupMode = .legacy,
                                        expectedPortable: PortableChunkedBackup.PendingStatus? = nil,
                                        useFilesExport: Bool = false) async {
        guard !isBackupBusy else { return }
        exported = nil
        exportedIsMultipart = false
        exportedPartCount = 1
        message = nil
        openFilesAfterBackup = false
        let backupProof: BackupCaptureVerification?
        let progress = mode == .legacy && !useFilesExport ? nil : Progress(totalUnitCount: 0)
        portableProgress = progress
        #if canImport(UIKit)
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "STRAPBackup") {
            progress?.cancel()
            UserDefaults.standard.set(
                "Backup paused because iOS ended background execution time. Saved preparation is retained; reopen STRAP to resume.",
                forKey: Self.lastManualMessageKey
            )
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        #endif
        defer {
            #if canImport(UIKit)
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
            #endif
            if filesGate.active == nil { busy = false }
            portableProgress = nil
            openFilesAfterBackup = false
            refreshPortableStatus()
        }
        do {
            // Fresh backups use the same strict asynchronous writer fence as
            // Data Management. Resume explicitly exports the older saved snapshot.
            backupProof = mode == .portableResume ? nil : try await store.band.flushPersistedCaches()
        } catch {
            message = "Backup failed before starting: " + error.localizedDescription
            return
        }
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            message = "Backup failed: application storage directory unavailable."
            return
        }
        let started = coordinator.start { progress, reportPhase in
            let (archive, identity, snapshotDate, isMultipart, partCount) = try await Task.detached(priority: .userInitiated) { () throws -> (URL, ExternalBackupTransport.Identity?, Date, Bool, Int) in
                switch mode {
                case .portableFresh:
                    guard let backupProof else { throw CocoaError(.fileReadUnknown) }
                    await reportPhase(.archiving, "Creating portable chunked backup…", 0)
                    let result = try PortableChunkedBackup.start(support: support, documents: documents,
                        backupProof: backupProof, cancellation: progress, reportStorage: { advisory in
                            Task { @MainActor in
                                reportPhase(.archiving, advisory, 0)
                            }
                        })
                    return (result.url, result.verifiedArchiveIdentity, result.snapshotCreatedAt, result.isMultipart, result.partCount)
                case .portableResume:
                    guard let expectedPortable else {
                        throw PersistenceDiagnostics.Failure(message: "Select the saved backup snapshot before resuming.")
                    }
                    await reportPhase(.archiving, "Resuming saved backup snapshot…", 0)
                    let result = try PortableChunkedBackup.resume(support: support,
                        expected: expectedPortable, cancellation: progress)
                    return (result.url, result.verifiedArchiveIdentity, result.snapshotCreatedAt, result.isMultipart, result.partCount)
                case .legacy:
                    await reportPhase(.archiving, "Creating backup ZIP…", 0)
                    let archive = try PersistenceDiagnostics.write(
                        support: support, documents: documents,
                        preferenceSource: { .defaults() }, fullBackup: true,
                        cancellation: progress, backupCaptureVerification: backupProof)
                    await reportPhase(.verifying, "Verifying backup ZIP…", 0)
                    let before = useFilesExport ? try ExternalBackupTransport.identity(of: archive, cancellation: progress) : nil
                    let inspected = try StrapBackup.inspect(archive)
                    defer { StrapBackup.discard(inspected) }
                    if let before, try ExternalBackupTransport.identity(of: archive, cancellation: progress) != before {
                        throw ExternalBackupTransport.Failure(message: "Local ZIP changed during validation.")
                    }
                    return (archive, before, inspected.manifest.createdAt, false, 1)
                }
            }.value
            await MainActor.run {
                exported = archive
                exportedIsMultipart = isMultipart
                exportedPartCount = partCount
                refreshPortableStatus()
            }
            if progress.isCancelled { throw CancellationError() }
            if useFilesExport {
                await reportPhase(.exporting, "Preparing Files export…", 0)
                guard let identity else { throw ExternalBackupTransport.Failure(message: "Missing verified backup identity.") }
                let request = try await Task.detached(priority: .userInitiated) {
                    if isMultipart {
                        return try ExternalBackupTransport.prepareMultipart(archive, expected: identity,
                            snapshotCreatedAt: snapshotDate, cancellation: progress)
                    }
                    return try ExternalBackupTransport.prepare(archive, expected: identity,
                        snapshotCreatedAt: snapshotDate, cancellation: progress)
                }.value
<<<<<<< HEAD
                if progress?.isCancelled == true { throw CancellationError() }
                let began = await MainActor.run { () -> Bool in
                    guard filesGate.begin(request) else { return false }
                    busy = true
                    presentedFilesRequest = request
                    return true
                }
                guard began else { throw ExternalBackupTransport.Failure(message: "A Files export is already open.") }
                return isMultipart
                    ? "Choose a destination in Files. Local multipart backup (\(partCount) parts) retained."
                    : "Choose a destination in Files. Local ZIP retained."
            } else {
                recordBackupMessage("Verified backup created. Use Share backup ZIP, or choose Files for the next backup.")
            }
        } catch {
            if progress?.isCancelled == true {
                recordBackupMessage("Backup paused. Resume the saved snapshot if available.")
            } else if exported != nil {
                recordBackupMessage("Local backup retained; no Files handoff was verified. Use Share or retry. " + error.localizedDescription)
            } else {
                recordBackupMessage("Backup failed: " + error.localizedDescription)
            }
            return isMultipart
                ? "Verified multipart backup created (\(partCount) parts). Use Share backup folder, or choose Files for the next backup."
                : "Verified backup created. Use Share backup ZIP, or choose Files for the next backup."
        }
        if !started {
            message = "A backup is already running."
        }
    }
}


/// System-owned export destination chooser. Copy, never move, the private ZIP.
private struct BackupFilesExportPicker: UIViewControllerRepresentable {
    let request: ExternalBackupTransport.Request
    let completion: (ExternalBackupTransport.Completion) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(requestID: request.id, completion: completion)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [request.localZIP], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: UIDocumentPickerViewController, coordinator: Coordinator) {
        // Interactive dismissal without a delegate callback is cancellation
        // for THIS picker, never whichever request happens to be active later.
        DispatchQueue.main.async { coordinator.dismissed() }
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let completion: (ExternalBackupTransport.Completion) -> Void
        private var lifecycle: ExternalBackupTransport.PickerLifecycle
        init(requestID: UUID, completion: @escaping (ExternalBackupTransport.Completion) -> Void) {
            self.lifecycle = ExternalBackupTransport.PickerLifecycle(requestID: requestID)
            self.completion = completion
        }

        func dismissed() { finish(.cancelled) }

        private func finish(_ outcome: ExternalBackupTransport.Outcome) {
            guard let result = lifecycle.finish(outcome) else { return }
            completion(result)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            // The selected URLs are not proof of upload or permission to
            // inspect the provider copy. Do not store or dereference them.
            finish(urls.count == 1 ? .handedOff : .cancelled)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(.cancelled) }
    }
}

/// Discoverability for already shipped WidgetKit / ActivityKit features.
/// No unsupported widget or refresh behavior is promised.
struct StrapWidgetGuideView: View {
    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 14) {
                Panel {
                    SectionTitle("HOME SCREEN")
                    Text("Captured Steps")
                        .font(StrapTypography.body(16, weight: .bold))
                        .foregroundStyle(Color.appFG)
                    Text("Touch and hold your iPhone Home Screen, choose Edit > Add Widget, search for STRAP, and select Captured Steps if available in your installed build.")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                    Hint("Displays band-recorded steps and last-sync status. iOS manages the widget refresh schedule.")
                    Divider()
                    Text("Daily Health")
                        .font(StrapTypography.body(16, weight: .bold))
                        .foregroundStyle(Color.appFG)
                    Text("Enable Share health metrics with widgets in App Preferences, then add Daily Health from the widget gallery.")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                Panel {
                    SectionTitle("LIVE ACTIVITIES")
                    Text("Workouts & captured steps")
                        .font(StrapTypography.body(16, weight: .bold))
                        .foregroundStyle(Color.appFG)
                    Text("During a recorded workout, the Lock Screen and Dynamic Island can display available session metrics. A fresh band step-counter increase may start the captured-steps Live Activity when STRAP is running and iOS permits it.")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                    Hint("Live Activities depend on your iPhone settings, installed extension and available sensor data. They do not guarantee continuous background updates.")
                }
            }
        }
        .navigationTitle("Widgets & Live Activities")
        .navigationBarTitleDisplayMode(.inline)
    }
}
/// A local voluntary timer, not a measured stress treatment.
struct StrapGuidedBreathingView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date?
    @State private var durationMinutes = 2
    @State private var completed = false

    var body: some View {
        Screen {
            Panel {
                SectionTitle("GUIDED BREATHING")
                Picker("Duration", selection: $durationMinutes) {
                    Text("1 min").tag(1)
                    Text("2 min").tag(2)
                    Text("5 min").tag(5)
                }
                .pickerStyle(.segmented)
                .disabled(startedAt != nil)

                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let elapsed = startedAt.map { max(0, Int(timeline.date.timeIntervalSince($0))) } ?? 0
                    let remaining = completed ? 0 : max(0, durationMinutes * 60 - elapsed)
                    let inhale = elapsed % 8 < 4
                    VStack(spacing: 16) {
                        Circle()
                            .fill(Color.appAccent.opacity(0.20))
                            .overlay(Circle().strokeBorder(Color.appAccent, lineWidth: 2))
                            .frame(width: 140, height: 140)
                            .scaleEffect(reduceMotion || startedAt == nil || remaining == 0 ? 1 : (inhale ? 1.15 : 0.85))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 3), value: inhale)
                            .accessibilityHidden(true)
                        Text(completed ? "Session complete" : startedAt == nil ? "Ready" : remaining == 0 ? "Complete" : inhale ? "Breathe in" : "Breathe out")
                            .font(StrapTypography.body(20, weight: .bold))
                        Text(String(format: "%d:%02d", remaining / 60, remaining % 60))
                            .font(StrapTypography.metric(28, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .onChange(of: remaining) { _, seconds in
                        if startedAt != nil && seconds == 0 { completed = true; startedAt = nil }
                    }
                }
                Button(startedAt == nil ? "Start session" : "Stop session") {
                    if startedAt == nil { completed = false; startedAt = Date() }
                    else { startedAt = nil; completed = false }
                }
                .buttonStyle(.borderedProminent)
                Hint("Breathe comfortably, without forcing or holding your breath. Stop if uncomfortable. This timer does not calculate or change your stress score.")
            }
        }
        .navigationTitle("Guided Breathing")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { startedAt = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { startedAt = nil }
        }
    }
}
