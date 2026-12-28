import SwiftUI
import UniformTypeIdentifiers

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
    @State private var selectedFolder: URL?
    @State private var choosingFolder = false
    @State private var busy = false
    @State private var exported: URL?
    @State private var message: String?
    @State private var portableStatus: PortableChunkedBackup.PendingStatus = .none
    @State private var portableProgress: Progress?
    @State private var confirmDiscardPortable = false
    @State private var expectedDiscardPortable: PortableChunkedBackup.PendingStatus?
    private enum BackupMode: Equatable, Sendable { case legacy, portableFresh, portableResume }
    private let bookmarkKey = "strap.backup.destinationBookmark"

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
                Picker("Keep Backups For", selection: $retention) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("Until I delete them").tag(0)
                }
                Text("Scheduled backups preserve committed records and retained evidence inside STRAP when the app is active. They do not verify the live capture fence. Use Create & export backup after sync finishes for that verification. iOS does not guarantee exact background timing. The newest archive is protected.")
                    .font(.footnote)
            }
            Section("Files / iCloud Drive") {
                Button("Choose export folder") { choosingFolder = true }
                Text(selectedFolder?.lastPathComponent ?? "No external folder selected")
                    .font(.footnote)
                Text("Choosing a folder does not move or delete STRAP's existing automatic backups.")
                    .font(.footnote)
            }
            Section("Backup now") {
                Button(busy ? "Creating backup…" : "Create & export backup") {
                    Task { await createBackup() }
                }
                .disabled(busy)
                if let exported {
                    ShareLink("Share backup ZIP", item: exported)
                }
            }
            Section("Large history backup") {
                Text("For history larger than the standard ZIP limit. Creates a verified chunked ZIP using a consistent saved snapshot. The ZIP is private health data, not app-encrypted; choose a trusted destination.")
                    .font(.footnote)
                switch portableStatus {
                case .none:
                    Button("Create large backup ZIP") { Task { await createBackup(mode: .portableFresh) } }
                        .disabled(busy)
                case .ready(let date, let jobID):
                    Text("Saved backup snapshot: " + date.formatted() + ". Resume reuses verified chunks from this date; it does not include later changes.")
                        .font(.footnote)
                    Button("Resume / export saved backup ZIP") {
                        let expected = PortableChunkedBackup.PendingStatus.ready(date, jobID)
                        Task { await createBackup(mode: .portableResume, expectedPortable: expected) }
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
                Text("After a verified external copy, the temporary preparation is removed. If using Share, confirm the ZIP is saved before discarding the preparation. An interrupted ZIP may need to be rebuilt from the same saved snapshot.")
                    .font(.footnote)
            }
            Section("Restore") {
                NavigationLink("View and restore backups") { DataManagementView() }
                Text("Restores use STRAP's existing validated restore workflow. Review the archive before restoring.")
                    .font(.footnote)
            }
            Section("Status") {
                if let date = UserDefaults.standard.object(forKey: DailyLocalBackup.lastSuccessKey) as? Date {
                    LabeledContent("Last automatic backup", value: date.formatted())
                } else {
                    Text("No automatic backup recorded yet")
                }
                if let error = UserDefaults.standard.string(forKey: DailyLocalBackup.lastErrorKey) {
                    Text(error).foregroundStyle(.red)
                }
                if let message { Text(message).font(.footnote) }
            }
        }
        .navigationTitle("Backup & Restore")
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                do {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                    UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
                    selectedFolder = url
                    message = "Export folder selected. Existing backups remain inside STRAP."
                } catch { message = error.localizedDescription }
            case .failure(let error): message = error.localizedDescription
            }
        }
        .onAppear { restoreFolder(); refreshPortableStatus() }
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
    }

    private func restoreFolder() {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale), !stale {
            selectedFolder = url
        } else {
            selectedFolder = nil
            message = "Folder permission expired. Please choose the folder again."
        }
    }

    @MainActor private func createBackup(mode: BackupMode = .legacy,
                                        expectedPortable: PortableChunkedBackup.PendingStatus? = nil) async {
        busy = true
        exported = nil
        message = nil
        let progress = mode == .legacy ? nil : Progress(totalUnitCount: 0)
        portableProgress = progress
        defer { busy = false; portableProgress = nil; refreshPortableStatus() }
        do {
            // Fresh backups use the same strict asynchronous writer fence as
            // Data Management. Resume explicitly exports the older saved snapshot.
            let backupProof = mode == .portableResume ? nil : try await store.band.flushPersistedCaches()
            let fm = FileManager.default
            guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                  let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw CocoaError(.fileNoSuchFile)
            }
            let (archive, portableReceipt) = try await Task.detached(priority: .userInitiated) { () throws -> (URL, PortableChunkedBackup.PreparedExport?) in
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
                    return (result.url, result)
                case .portableResume:
                    guard let expectedPortable else {
                        throw PersistenceDiagnostics.Failure(message: "Select the saved backup snapshot before resuming.")
                    }
                    let result = try PortableChunkedBackup.resume(support: support,
                        expected: expectedPortable, cancellation: progress)
                    return (result.url, result)
                case .legacy:
                    let archive = try PersistenceDiagnostics.write(
                        support: support, documents: documents,
                        preferenceSource: { .defaults() }, fullBackup: true,
                        backupCaptureVerification: backupProof)
                    let inspected = try StrapBackup.inspect(archive)
                    StrapBackup.discard(inspected)
                    return (archive, nil)
                }
            }.value
            exported = archive
            if let folder = selectedFolder {
                // External copy + verification can be several gigabytes.
                // Never run this I/O on the UI actor. A failed copy leaves the
                // prepared portable snapshot available for an explicit retry.
                let copied = try await Task.detached(priority: .userInitiated) {
                    let access = folder.startAccessingSecurityScopedResource()
                    defer { if access { folder.stopAccessingSecurityScopedResource() } }
                    guard access else { return false }
                    let prefix = mode == .legacy ? "STRAP-backup-" : "STRAP-large-backup-"
                    let target = folder.appendingPathComponent(prefix + UUID().uuidString + ".zip")
                    let partial = target.appendingPathExtension("partial")
                    var copiedPartial = false
                    do {
                        if progress?.isCancelled == true { throw CancellationError() }
                        try FileManager.default.copyItem(at: archive, to: partial)
                        copiedPartial = true
                        if progress?.isCancelled == true { throw CancellationError() }
                        let inspectedCopy = try StrapBackup.inspect(partial)
                        StrapBackup.discard(inspectedCopy)
                        let originalRecord = try PersistenceDiagnostics.fileRecord(archive, relativePath: "archive", cancellation: progress)
                        let copiedRecord = try PersistenceDiagnostics.fileRecord(partial, relativePath: "archive", cancellation: progress)
                        guard originalRecord.bytes == copiedRecord.bytes, originalRecord.sha256 == copiedRecord.sha256,
                              portableReceipt?.matchesArchive(copiedRecord) ?? true else {
                            throw PersistenceDiagnostics.Failure(message: "External backup copy does not match the verified local ZIP.")
                        }
                        if progress?.isCancelled == true { throw CancellationError() }
                        // Only a read-back-verified copy is published at the
                        // final path; never overwrite a prior backup. Check
                        // actual final provider bytes as well before reporting.
                        try FileManager.default.moveItem(at: partial, to: target)
                        let finalRecord = try PersistenceDiagnostics.fileRecord(target, relativePath: "archive", cancellation: progress)
                        guard finalRecord.bytes == copiedRecord.bytes, finalRecord.sha256 == copiedRecord.sha256 else {
                            throw PersistenceDiagnostics.Failure(message: "External provider changed the backup during publication. Do not restore that copy.")
                        }
                        if let portableReceipt {
                            // Only this exact private preparation; a delayed
                            // result cannot discard a newer job.
                            _ = try? PortableChunkedBackup.discardPending(support: support, matching: portableReceipt)
                        }
                        return true
                    } catch {
                        // If copyItem itself failed, ownership of an output
                        // path is not proven. Leave any incomplete .partial
                        // unadvertised rather than delete a preexisting file.
                        if copiedPartial { try? FileManager.default.removeItem(at: partial) }
                        throw error
                    }
                }.value
                if copied {
                    message = "Verified backup exported to " + folder.lastPathComponent
                } else {
                    message = "Backup created. Folder access unavailable; use Share backup ZIP."
                }
            } else {
                message = "Verified backup created. Use Share backup ZIP to save it to Files."
            }
        } catch {
            if progress?.isCancelled == true {
                message = "Large backup paused. Resume the saved snapshot if available."
            } else if exported != nil {
                message = "Local backup verified; external copy not verified. Use Share or retry. " + error.localizedDescription
            } else {
                message = "Backup failed: " + error.localizedDescription
            }
        }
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
