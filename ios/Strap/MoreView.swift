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
    @Environment(\.scenePhase) private var recoveryScenePhase
    @AppStorage(DailyLocalBackup.enabledKey) private var enabled = false
    @AppStorage(DailyLocalBackup.intervalKey) private var cadence = 86_400
    @AppStorage(DailyLocalBackup.retentionKey) private var retention = 30
    @AppStorage(DailyLocalBackup.repositoryLimitKey) private var repositoryLimit = 0
    @AppStorage(DailyLocalBackup.repositoryBudgetPauseKey) private var repositoryBudgetPause = ""
    @State private var openFilesAfterBackup = false
    @State private var lastHandoff: ExternalBackupTransport.Receipt?
    @State private var filesGate = ExternalBackupTransport.Gate()
    @State private var presentedFilesRequest: ExternalBackupTransport.Request?
    @State private var busy = false
    @State private var exported: URL?
    @State private var message: String?
    @State private var portableStatus: PortableChunkedBackup.PendingStatus = .none
    @State private var portableProgress: Progress?
    @State private var confirmDiscardPortable = false
    @State private var expectedDiscardPortable: PortableChunkedBackup.PendingStatus?
    private enum BackupMode: Equatable, Sendable { case legacy, portableFresh, portableResume }
    private struct PendingFilesConsent {
        let mode: BackupMode
        let expectedPortable: PortableChunkedBackup.PendingStatus?
    }
    @State private var pendingFilesConsent: PendingFilesConsent?
    @State private var confirmingFilesConsent = false
    @State private var recoveryPreviewTask: Task<Void,Never>?
    @State private var recoveryPreview: BackupRecoveryPreview.Report?
    @State private var datedStatus:DatedArchiveHandoff.PendingStatus = .none
    @State private var datedMessage:String?
    @State private var datedChecksum:String?
    @State private var datedTask:Task<Void,Never>?
    @State private var datedToken:ChunkedBackupRepository.ReceiptProofCancellation?
    @State private var datedFilesRequest:DatedArchiveHandoff.FilesRequest?
    @State private var datedReadbackGate=DatedExternalReadback.Gate()
    @State private var presentedDatedReadback:DatedExternalReadback.Request?
    @State private var datedReadbackObservation:DatedExternalReadback.Observation?
    @State private var datedReadinessReport:DatedNativeProtectionProbe.Report?
    private enum DatedConsent {
        case prepare(DailyLocalBackup.VerifiedReceipt)
        case files(UUID,Date)
        case readback(UUID,Date)

        var confirmLabel:String {
            switch self {
            case .prepare:return "Prepare older ZIP"
            case .files:return "Verify & open Files"
            case .readback:return "Select saved ZIP"
            }
        }
        var explanation:String {
            switch self {
            case .prepare(let receipt):
                return "Create a local ZIP only from the recorded snapshot dated "+receipt.capturedAt.formatted()
                    + ". It excludes data saved later and is not a current backup. The ZIP is unencrypted private health data. Preparing it needs free storage; STRAP will not delete or upload anything."
            case .files(_,let date):
                return "Reverify and copy the older dated ZIP from "+date.formatted()
                    + ". It does not include later changes. Choose a new trusted Files destination and do not replace an earlier backup. The unencrypted health-data ZIP may be uploaded by that provider. No automatic upload or destination verification occurs."
            case .readback(_,let date):
                return "Select an already saved ZIP for the older snapshot "+date.formatted()
                    + " from Files, outside STRAP's own storage. STRAP reads and compares its exact bytes and checksum only. Your Files provider may need to make the file available locally. No upload, restore, deletion, or proof of off-device availability occurs."
            }
        }
    }
    @State private var pendingDatedConsent:DatedConsent?
    @State private var confirmingDatedConsent=false
    private var backupRoutePresentation:DatedArchiveHandoff.RoutePresentation {
        .init(busy:busy,recoveryActive:recoveryPreviewTask != nil,
            datedTaskActive:datedTask != nil,datedTokenActive:datedToken != nil,
            datedFilesActive:datedFilesRequest != nil || datedReadbackGate.active != nil || presentedDatedReadback != nil,
            datedConsentActive:confirmingDatedConsent)
    }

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
                Button(backupRoutePresentation.showsCurrentCreating ? "Creating backup…" : (openFilesAfterBackup ? "Create backup & open Files" : "Create backup ZIP")) {
                    requestBackup()
                }
                .disabled(busy)
                if let exported {
                    ShareLink("Share backup ZIP", item: exported).disabled(busy)
                }
            }
            Section("Large history backup") {
                Text("For history larger than the standard ZIP limit. Creates a verified chunked ZIP using a consistent saved snapshot. The ZIP is private health data, not app-encrypted; choose a trusted destination.")
                    .font(.footnote)
                switch portableStatus {
                case .none:
                    Button(openFilesAfterBackup ? "Create large backup & open Files" : "Create large backup ZIP") { requestBackup(mode: .portableFresh) }
                        .disabled(busy)
                case .ready(let date, let jobID):
                    Text("Saved backup snapshot: " + date.formatted() + ". Resume reuses verified chunks from this date; it does not include later changes.")
                        .font(.footnote)
                    Button(openFilesAfterBackup ? "Resume saved backup & open Files" : "Resume / export saved backup ZIP") {
                        let expected = PortableChunkedBackup.PendingStatus.ready(date, jobID)
                        requestBackup(mode: .portableResume, expectedPortable: expected)
                    }
                        .disabled(busy)
                case .incomplete:
                    Text("Backup preparation was interrupted before a verified snapshot was saved. Discard the temporary preparation and start again.")
                        .font(.footnote)
                }
                if portableStatus != .none {
                    Button("Discard temporary backup preparation", role: .destructive) {
                        expectedDiscardPortable = portableStatus
                        confirmDiscardPortable = true
                    }
                        .disabled(busy)
                }
                if let portableProgress, busy {
                    Button("Pause large backup (after current step)") { portableProgress.cancel() }
                }
                Text("Confirm that the ZIP is saved in your chosen provider before explicitly discarding temporary preparation. STRAP never removes it after the Files handoff. An interrupted ZIP may need to be rebuilt from the same saved snapshot.")
                    .font(.footnote)
            }
            datedSection
            Section("Restore") {
                NavigationLink("View and restore backups") { DataManagementView() }
                    .disabled(backupRoutePresentation.restoreDisabled)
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
                if let message { Text(message).font(.footnote) }
            }
            Section("Backup recovery evidence") {
                Text("If backup verification is blocked, check one supported older capture against the last recorded local automatic backup. This read-only check temporarily reconstructs the prior history database and needs free storage. It does not upload, restore, repair or create a backup.")
                    .font(.footnote)
                Button(recoveryPreviewTask == nil ? "Check backup recovery evidence" : "Checking recovery evidence…") {
                    startRecoveryPreview()
                }
                .disabled(busy || confirmingFilesConsent || confirmingDatedConsent || confirmDiscardPortable || presentedFilesRequest != nil)
                .accessibilityIdentifier("backup.recoveryEvidence.check")
                if recoveryPreviewTask != nil {
                    Button("Cancel recovery evidence check") { recoveryPreviewTask?.cancel() }
                }
                if let recoveryPreview { Text(recoveryPreview.message).font(.footnote) }
            }
        }
        .navigationTitle("Backup & Restore")
        .onDisappear { recoveryPreviewTask?.cancel(); cancelDatedWork() }
        .onChange(of:recoveryScenePhase) { _,phase in
            if phase == .background { recoveryPreviewTask?.cancel(); cancelDatedWork() }
        }
        .onAppear {
            lastHandoff = ExternalBackupTransport.lastReceipt()
            refreshPortableStatus();refreshDatedStatus()
        }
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
        .sheet(item:$presentedDatedReadback) { request in
            DatedReadbackPicker(requestID:request.id) { id,url in
                finishDatedReadbackSelection(id,selected:url)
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

    @MainActor private func startRecoveryPreview() {
        guard !busy, recoveryPreviewTask == nil, !confirmingFilesConsent,!confirmingDatedConsent,
              !confirmDiscardPortable, presentedFilesRequest == nil else { return }
        recoveryPreview=nil
        busy=true
        recoveryPreviewTask=Task {
            let report=await store.band.checkBackupRecoveryEvidenceReport()
            recoveryPreview=Task.isCancelled ? BackupRecoveryPreview.Report(.cancelled) : report
            recoveryPreviewTask=nil
            busy=false
        }
    }

    private func refreshPortableStatus() {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        portableStatus = PortableChunkedBackup.pendingStatus(support: support)
    }

    @MainActor private func requestBackup(mode: BackupMode = .legacy,
                                          expectedPortable: PortableChunkedBackup.PendingStatus? = nil) {
        guard !busy,!confirmingDatedConsent else { return }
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
        if let dated=datedFilesRequest {
            datedFilesRequest=nil
            guard dated.transport==request else {
                datedMessage="The dated Files request changed. No handoff was verified."
                busy=false;refreshDatedStatus();return
            }
            finishDatedFilesHandoff(dated,outcome:completion.outcome)
            return
        }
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
                message = "System Files handoff completed; destination bytes and cloud upload are not verified. Check the saved ZIP in your selected provider before relying on it."
            } catch {
                message = "Files handoff could not be tied to the verified local ZIP. Check the provider copy; no handoff receipt was recorded. " + error.localizedDescription
            }
        }
    }

    private var datedSection:some View {
        // A deliberately separate dated rescue route. It never uses
        // the current/live backup button, live writer fence, automatic
        // Files toggle, or a current-backup success message.
        Section("Older dated backup rescue") {
            Text("If the current backup is blocked, a previously recorded automatic snapshot may be exportable. This is older data only, not a replacement for a verified current backup.")
                .font(.footnote)
            Button("Check native private-file readiness (empty probe)") {startDatedReadiness()}
                .disabled(busy || confirmingDatedConsent || confirmingFilesConsent || confirmDiscardPortable || presentedFilesRequest != nil)
                .accessibilityIdentifier("backup.dated.readiness")
            Text("Checks actual private-file protection on a new empty folder and file only. No backup data is read.")
                .font(.caption)
            if let datedReadinessReport {
                Text(datedReadinessReport.message).font(.footnote)
                    .accessibilityIdentifier("backup.dated.readinessStatus")
            }
            switch datedStatus {
            case .none:
                if let receipt=DailyLocalBackup.recordedReceipt() {
                    Text("Recorded older snapshot: "+receipt.capturedAt.formatted()+". Later changes are excluded.")
                        .font(.footnote)
                    Button("Prepare older dated backup ZIP") {
                        requestDatedConsent(.prepare(receipt))
                    }
                    .disabled(busy || confirmingDatedConsent || confirmingFilesConsent || confirmDiscardPortable || presentedFilesRequest != nil)
                    .accessibilityIdentifier("backup.dated.prepare")
                } else {
                    Text("No recorded older snapshot is available.").font(.footnote)
                }
            case .recorded(let operationID,let date,let bytes):
                Text("Saved dated preparation: "+date.formatted()+" · "
                     + ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
                     + ". This recorded preparation must be reverified before Files. It is not a current backup.")
                    .font(.footnote)
                Button("Verify & save older ZIP to Files") {
                    requestDatedConsent(.files(operationID,date))
                }
                .disabled(busy || confirmingDatedConsent || confirmingFilesConsent || confirmDiscardPortable || presentedFilesRequest != nil)
                .accessibilityIdentifier("backup.dated.verifyFiles")
                Button("Verify saved ZIP bytes") {
                    requestDatedConsent(.readback(operationID,date))
                }
                .disabled(busy || confirmingDatedConsent || confirmingFilesConsent || confirmDiscardPortable || presentedFilesRequest != nil)
                .accessibilityIdentifier("backup.dated.verifySavedBytes")
            case .held:
                Text("A dated preparation is interrupted, changed or has no trusted local identity. STRAP will not overwrite, adopt or delete it.")
                    .font(.footnote).foregroundStyle(.orange)
                    .accessibilityIdentifier("backup.dated.held")
            }
            if datedTask != nil {
                Button("Cancel dated backup work"){cancelDatedWork()}
                    .accessibilityIdentifier("backup.dated.cancel")
            }
            if let datedMessage {
                Text(datedMessage).font(.footnote)
                    .accessibilityIdentifier("backup.dated.status")
            }
            if let datedChecksum {
                Text("Expected dated ZIP SHA-256: "+datedChecksum)
                    .font(.caption.monospaced()).textSelection(.enabled)
            }
            if let matched=datedReadbackObservation {
                Text("Selected ZIP bytes matched the older snapshot "+matched.date.formatted() +
                    " at "+matched.matchedAt.formatted()+". Exact length and SHA-256 matched when read. This does not prove off-device availability, future provider access, a restored backup, or current backup coverage.")
                    .font(.footnote).accessibilityIdentifier("backup.dated.readbackMatched")
            }
            Text("A Files handoff does not prove destination bytes, off-device availability or cloud upload. Keep STRAP installed and your existing data until an independent saved copy matches the ZIP checksum and an isolated restore is verified. No automatic cleanup is offered for this dated preparation.")
                .font(.footnote)
        }
        .alert("Older dated snapshot export",isPresented:$confirmingDatedConsent) {
            Button(pendingDatedConsent?.confirmLabel ?? "Continue"){
                guard let consent=pendingDatedConsent else {return}
                pendingDatedConsent=nil
                startDatedWork(consent)
            }
            Button("Cancel",role:.cancel){pendingDatedConsent=nil}
        } message: {
            Text(pendingDatedConsent?.explanation ?? "")
        }
    }

    @MainActor private func refreshDatedStatus() {
        guard let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first else {
            datedStatus = .held;datedChecksum=nil;datedReadbackObservation=nil;return
        }
        datedStatus=DatedArchiveHandoff.pendingStatus(support:support)
        if case .held=datedStatus {datedChecksum=nil}
        if case .none=datedStatus {datedChecksum=nil}
        if let matched=datedReadbackObservation {
            let expected=DatedArchiveHandoff.PendingStatus.recorded(operationID:matched.request.artifact.operationID,
                date:matched.date,bytes:matched.identity.bytes)
            if datedStatus != expected || !matched.matches(DatedArchiveHandoff.recorded(.standard)) {
                datedReadbackObservation=nil
                datedMessage="The dated local identity changed. No saved-copy observation is retained."
            }
        }
    }

    @MainActor private func requestDatedConsent(_ consent:DatedConsent) {
        guard !busy,!confirmingDatedConsent,!confirmingFilesConsent,!confirmDiscardPortable,
              recoveryPreviewTask==nil,presentedFilesRequest==nil,
              datedReadbackGate.active==nil,presentedDatedReadback==nil else {return}
        pendingDatedConsent=consent;confirmingDatedConsent=true
    }

    @MainActor private func cancelDatedWork() {
        // Real UI cancellation always reaches the monotonic locked token,
        // including the terminal indivisible proofs. No external Progress
        // getter is relied on as the terminal cancellation authority.
        datedToken?.cancel();datedTask?.cancel()
        datedReadbackObservation=nil;datedReadinessReport=nil
        if let request=datedReadbackGate.active {
            _=datedReadbackGate.take(request.id);presentedDatedReadback=nil
            if datedTask==nil && filesGate.active==nil {busy=false}
            datedMessage="Saved ZIP selection cancelled. No copy was verified."
        }
    }

    @MainActor private func startDatedWork(_ consent:DatedConsent) {
        guard !busy,datedTask==nil,filesGate.active==nil,presentedFilesRequest==nil,
              datedReadbackGate.active==nil,presentedDatedReadback==nil else {return}
        let token=ChunkedBackupRepository.ReceiptProofCancellation()
        datedToken=token;busy=true;datedMessage=nil;datedChecksum=nil;datedReadbackObservation=nil
        datedTask=Task {
            defer {
                datedTask=nil;datedToken=nil
                if filesGate.active==nil && datedReadbackGate.active==nil {busy=false}
                refreshDatedStatus()
            }
            do {
                switch consent {
                case .prepare(let receipt):
                    datedMessage="Preparing the older snapshot only. Keep STRAP open."
                    let result=try await DailyLocalBackup.shared.prepareRecordedPriorDatedArchive(
                        expectedReceipt:receipt,confirmedOlderPlaintextExport:true,cancellation:token)
                    if token.isCancelled || Task.isCancelled {throw CancellationError()}
                    datedChecksum=result.sha256
                    datedMessage="Verified local dated ZIP prepared from "+result.capturedAt.formatted()
                        + ". Not a current backup. Use Verify & save older ZIP to Files."
                case .files(let operationID,_):
                    datedMessage="Reverifying the exact saved dated ZIP…"
                    let request=try await DailyLocalBackup.shared.prepareDatedFilesHandoff(
                        expectedOperationID:operationID,confirmedOlderPlaintextExport:true,cancellation:token)
                    if token.isCancelled || Task.isCancelled {throw CancellationError()}
                    guard filesGate.begin(request.transport) else {throw DatedArchiveHandoff.Failure.held}
                    datedFilesRequest=request;datedChecksum=request.transport.archive.sha256
                    datedMessage="Choose a new trusted Files destination for the older snapshot. Do not replace earlier backups. Local ZIP retained."
                    presentedFilesRequest=request.transport
                case .readback(let operationID,_):
                    let request=try await DailyLocalBackup.shared.prepareDatedReadback(expectedOperationID:operationID,
                        confirmedReadOnlySelection:true,cancellation:token)
                    if token.isCancelled || Task.isCancelled {throw CancellationError()}
                    guard datedReadbackGate.begin(request) else {throw DatedExternalReadback.Failure.staleArtifact}
                    datedChecksum=request.artifact.identity.sha256
                    datedMessage="Choose the already saved ZIP to compare its bytes. No restore or upload."
                    presentedDatedReadback=request
                }
            } catch {
                if token.isCancelled || Task.isCancelled || error is CancellationError {
                    datedMessage="Dated work cancelled. Any existing saved preparation is retained; no current backup was created."
                } else if let readback=error as? DatedExternalReadback.Failure {
                    datedMessage=readback.message
                } else if (error as? ChunkedBackupRepository.DatedCopyFailure) == .insufficientSpace
                    || (error as? DatedPortableZIP32.Failure) == .insufficientSpace {
                    datedMessage="Not enough free storage for the dated preparation. Existing data and backups are retained."
                } else {
                    // No raw filesystem paths, source identifiers or private
                    // metadata in a user-facing error. Remain fail-closed.
                    datedMessage="The dated preparation or exact local ZIP could not be verified. Existing data and backups are retained. No current backup was created."
                }
            }
        }
    }

    @MainActor private func startDatedReadiness() {
        guard !busy,datedTask==nil,recoveryPreviewTask==nil,filesGate.active==nil,
              datedReadbackGate.active==nil,presentedFilesRequest==nil,presentedDatedReadback==nil,
              !confirmingDatedConsent,!confirmingFilesConsent,!confirmDiscardPortable else {return}
        let token=ChunkedBackupRepository.ReceiptProofCancellation()
        datedToken=token;busy=true;datedReadinessReport=nil;datedReadbackObservation=nil
        datedMessage="Checking empty native private-file metadata only…"
        datedTask=Task {
            defer {datedTask=nil;datedToken=nil;busy=false;refreshDatedStatus()}
            let report=await Task.detached(priority:.userInitiated){
                DatedNativeProtectionProbe.run(token:token)
            }.value
            datedMessage=nil
            datedReadinessReport=(token.isCancelled || Task.isCancelled)
                ? .init(stage:.cancelled,cleanup:report.cleanup):report
        }
    }

    @MainActor private func finishDatedReadbackSelection(_ id:UUID,selected:URL?) {
        guard let request=datedReadbackGate.take(id) else {return}
        presentedDatedReadback=nil
        datedReadbackObservation=nil
        guard let selected else {
            datedMessage="Saved ZIP selection cancelled. No copy was verified."
            busy=false;refreshDatedStatus();return
        }
        let token=ChunkedBackupRepository.ReceiptProofCancellation()
        datedToken=token;busy=true
        datedMessage="Reading the selected ZIP and comparing its exact bytes…"
        datedTask=Task {
            defer {datedTask=nil;datedToken=nil;busy=false;refreshDatedStatus()}
            do {
                let matched=try await DailyLocalBackup.shared.verifyDatedSelectedCopy(request,
                    selected:selected,cancellation:token)
                guard !token.isCancelled,!Task.isCancelled else {throw CancellationError()}
                datedChecksum=matched.identity.sha256
                datedReadbackObservation=matched
                // Only the identity-bound observation renders a match; a
                // later local receipt mismatch must not leave success text.
                datedMessage=nil
            } catch {
                datedReadbackObservation=nil
                if token.isCancelled || Task.isCancelled || error is CancellationError {
                    datedMessage="Saved ZIP readback cancelled. No copy was verified."
                } else if let failure=error as? DatedExternalReadback.Failure {
                    datedMessage=failure.message
                } else {
                    datedMessage="The selected ZIP could not be verified. No copy was verified, restored or deleted."
                }
            }
        }
    }

    @MainActor private func finishDatedFilesHandoff(_ request:DatedArchiveHandoff.FilesRequest,
                                                    outcome:ExternalBackupTransport.Outcome) {
        if outcome == .cancelled {
            datedMessage="Files copy cancelled. The local older ZIP is retained; nothing was deleted."
            busy=false;refreshDatedStatus();return
        }
        let token=ChunkedBackupRepository.ReceiptProofCancellation()
        datedToken=token
        datedTask=Task {
            defer {datedTask=nil;datedToken=nil;busy=false;refreshDatedStatus()}
            do {
                guard try await DailyLocalBackup.shared.finishDatedFilesHandoff(request,outcome:outcome,cancellation:token),
                      !token.isCancelled,!Task.isCancelled else {throw CancellationError()}
                datedChecksum=request.transport.archive.sha256
                datedMessage="System Files handoff completed for the older snapshot "
                    + request.transport.snapshotCreatedAt.formatted()
                    + ". Destination bytes, off-device availability and cloud upload are NOT verified. Keep STRAP and existing data until an independent copy and isolated restore are verified."
            } catch {
                datedMessage="STRAP could not reverify the local dated ZIP after Files handoff. No destination verification or deletion occurred."
            }
        }
    }

    @MainActor private func createBackup(mode: BackupMode = .legacy,
                                        expectedPortable: PortableChunkedBackup.PendingStatus? = nil,
                                        useFilesExport: Bool = false) async {
        guard !busy else { return }
        busy = true
        exported = nil
        message = nil
        let progress = mode == .legacy && !useFilesExport ? nil : Progress(totalUnitCount: 0)
        portableProgress = progress
        defer {
            if filesGate.active == nil { busy = false }
            portableProgress = nil
            openFilesAfterBackup = false
            refreshPortableStatus()
        }
        do {
            // Fresh backups use the same strict asynchronous writer fence as
            // Data Management. Resume explicitly exports the older saved snapshot.
            let backupProof = mode == .portableResume ? nil : try await store.band.flushPersistedCaches()
            let fm = FileManager.default
            guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                  let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw CocoaError(.fileNoSuchFile)
            }
            let (archive, identity, snapshotDate) = try await Task.detached(priority: .userInitiated) { () throws -> (URL, ExternalBackupTransport.Identity?, Date) in
                switch mode {
                case .portableFresh:
                    guard let backupProof else { throw CocoaError(.fileReadUnknown) }
                    let result = try PortableChunkedBackup.start(support: support, documents: documents,
                        backupProof: backupProof, cancellation: progress, reportStorage: { advisory in
                            guard let progress else { return }
                            DispatchQueue.main.async {
                                if portableProgress === progress { message = advisory }
                            }
                        })
                    return (result.url, result.verifiedArchiveIdentity, result.snapshotCreatedAt)
                case .portableResume:
                    guard let expectedPortable else {
                        throw PersistenceDiagnostics.Failure(message: "Select the saved backup snapshot before resuming.")
                    }
                    let result = try PortableChunkedBackup.resume(support: support,
                        expected: expectedPortable, cancellation: progress)
                    return (result.url, result.verifiedArchiveIdentity, result.snapshotCreatedAt)
                case .legacy:
                    let archive = try PersistenceDiagnostics.write(
                        support: support, documents: documents,
                        preferenceSource: { .defaults() }, fullBackup: true,
                        cancellation: progress, backupCaptureVerification: backupProof)
                    let before = useFilesExport ? try ExternalBackupTransport.identity(of: archive, cancellation: progress) : nil
                    let inspected = try StrapBackup.inspect(archive)
                    defer { StrapBackup.discard(inspected) }
                    if let before, try ExternalBackupTransport.identity(of: archive, cancellation: progress) != before {
                        throw ExternalBackupTransport.Failure(message: "Local ZIP changed during validation.")
                    }
                    return (archive, before, inspected.manifest.createdAt)
                }
            }.value
            exported = archive
            if progress?.isCancelled == true { throw CancellationError() }
            if useFilesExport {
                guard let identity else { throw ExternalBackupTransport.Failure(message: "Missing verified backup identity.") }
                let request = try await Task.detached(priority: .userInitiated) {
                    try ExternalBackupTransport.prepare(archive, expected: identity,
                        snapshotCreatedAt: snapshotDate, cancellation: progress)
                }.value
                if progress?.isCancelled == true { throw CancellationError() }
                guard filesGate.begin(request) else { throw ExternalBackupTransport.Failure(message: "A Files export is already open.") }
                message = "Choose a destination in Files. Local ZIP retained."
                presentedFilesRequest = request
            } else {
                message = "Verified backup created. Use Share backup ZIP, or choose Files for the next backup."
            }
        } catch {
            if progress?.isCancelled == true {
                message = "Backup paused. Resume the saved snapshot if available."
            } else if exported != nil {
                message = "Local backup retained; no Files handoff was verified. Use Share or retry. " + error.localizedDescription
            } else {
                message = "Backup failed: " + error.localizedDescription
            }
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

/// Open one explicitly selected saved ZIP in place for readback. Unlike
/// export, this never infers a destination or stores the provider URL.
private struct DatedReadbackPicker:UIViewControllerRepresentable {
    let requestID:UUID
    let completion:(UUID,URL?)->Void
    func makeCoordinator()->Coordinator {Coordinator(requestID:requestID,completion:completion)}
    func makeUIViewController(context:Context)->UIDocumentPickerViewController {
        let picker=UIDocumentPickerViewController(forOpeningContentTypes:[.zip],asCopy:false)
        picker.allowsMultipleSelection=false
        picker.delegate=context.coordinator
        return picker
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context) {}
    static func dismantleUIViewController(_ controller:UIDocumentPickerViewController,coordinator:Coordinator) {
        DispatchQueue.main.async {coordinator.finish(nil)}
    }
    final class Coordinator:NSObject,UIDocumentPickerDelegate {
        let requestID:UUID
        private let completion:(UUID,URL?)->Void
        private var finished=false
        init(requestID:UUID,completion:@escaping (UUID,URL?)->Void) {
            self.requestID=requestID;self.completion=completion
        }
        func finish(_ selected:URL?) {
            guard !finished else {return}
            finished=true;completion(requestID,selected)
        }
        func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
            finish(urls.count==1 ? urls.first:nil)
        }
        func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) {finish(nil)}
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
