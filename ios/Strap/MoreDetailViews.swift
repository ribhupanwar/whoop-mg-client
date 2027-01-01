import SwiftUI
import ZIPFoundation
import UniformTypeIdentifiers
import UserNotifications
import UIKit

// MARK: - 1. Connection & Sync View

struct ConnectionSyncView: View {
    @EnvironmentObject private var store: AppStore

    private var band: BandLink { store.band }
    private var connection: BandConnectionPresentation { band.connectionPresentation }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 0) {
                BandBatteryReading(band: band) { battery in
                    BandDevicePanel {
                        SectionTitle("Band status")
                        BandConnectionIndicator(connection: connection)
                            .accessibilityIdentifier("connectionSync.status")
                        if let detail = connection.detail {
                            Text(detail)
                                .font(.body)
                                .foregroundStyle(Color.appMuted)
                        }
                        Divider().overlay(Color.appLine)
                        metricDiagnosticsRow("Battery", value: battery.accessibilityText)
                        if band.chargingPresentation == true {
                            Label("Charging", systemImage: "bolt.fill")
                                .foregroundStyle(Color.appGood)
                        }
                        metricDiagnosticsRow("Device serial number", value: band.serialNumber ?? "Unavailable")
                        metricDiagnosticsRow(
                            "Last successful history sync",
                            value: band.lastHistorySyncAt?.formatted(date: .abbreviated, time: .shortened)
                                ?? "No completed sync"
                        )
                        if case .reconnecting(let attempt) = band.status {
                            metricDiagnosticsRow("Reconnect attempt", value: attempt.formatted())
                        }
                    }
                }

                HistorySyncCard()

                BandDevicePanel {
                    SectionTitle("Sync actions")
                    Button {
                        band.readHistory()
                    } label: {
                        Label("Sync band history now", systemImage: "arrow.clockwise")
                            .frame(minHeight: AppLayout.actionMinHeight)
                    }
                    .buttonStyle(.bordered)
                    .disabled(connection != .ready || band.historySyncError != nil)

                    Button {
                        band.autoConnectIfNeeded()
                    } label: {
                        Label("Reconnect band session", systemImage: "link")
                            .frame(minHeight: AppLayout.actionMinHeight)
                    }
                    .buttonStyle(.bordered)
                    .disabled(band.preferredBandID == nil || connection.inProgress || connection.isReady)
                }

                if band.status == .draining || band.drainStats.acks > 0 {
                    BandDevicePanel {
                        SectionTitle("Band history transfer")
                        Text("\(band.drainStats.acks) chunks acknowledged · \(band.drainStats.samples) records received")
                            .font(.footnote)
                        if band.historyDurableRecords > 0 {
                            Text("\(band.historyDurableRecords) records saved")
                                .font(.footnote)
                                .foregroundStyle(Color.appMuted)
                        }
                    }
                }

                if let progress = band.historyProgress, progress.reused > 0 {
                    BandDevicePanel {
                        SectionTitle("Historical analysis")
                        Text("\(progress.reused) saved results reused")
                            .font(.footnote)
                    }
                }

                Panel {
                    SectionTitle("CAPTURE & PACKET DIAGNOSTICS")
                    Text("Indicators evaluate the latest analyzed capture window.")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                        .padding(.bottom, 6)

                    ForEach(DataQuality.inspect(store.lastCapture, snapshot: store.band.featureProviderSnapshot)) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(item.name)
                                    .font(StrapTypography.body(13, weight: .medium))
                                    .foregroundStyle(Color.appFG)
                                Spacer()
                                Text(item.total == 0 ? "No data" : "\(item.available)/\(item.total)")
                                    .font(StrapTypography.body(11))
                                    .foregroundStyle(Color.appMuted)
                            }
                            Text(item.reason)
                                .font(StrapTypography.body(10.5))
                                .foregroundStyle(Color.appMuted)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Panel {
                    SectionTitle("STREAM INTEGRITY & PACKET ERRORS")
                    VStack(alignment: .leading, spacing: 6) {
                        metricDiagnosticsRow("Packet Gap Drops", value: "\(store.band.packetGapCount)")
                        Divider().background(Color.appLine)
                        metricDiagnosticsRow("Duplicate Packets", value: "\(store.band.duplicatePacketCount)")
                        Divider().background(Color.appLine)
                        metricDiagnosticsRow("Undecodable Frames", value: "\(store.band.historyUndecodableFrames)")
                        Divider().background(Color.appLine)
                        metricDiagnosticsRow("Live Packets Processed", value: "\(store.band.type40HRPackets + store.band.standardHRPackets)")
                        Divider().background(Color.appLine)
                        metricDiagnosticsRow("History Records With R-R Data", value: "\(store.band.historyRRRecords)")
                        Divider().background(Color.appLine)
                        metricDiagnosticsRow("Sync Stream Error", value: store.band.historySyncError ?? "No error recorded")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Connection & Sync")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func metricDiagnosticsRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(StrapTypography.body(12, weight: .medium))
                .foregroundStyle(Color.appMuted)
            Spacer()
            Text(value)
                .font(StrapTypography.body(12, weight: .semibold))
                .foregroundStyle(Color.appFG)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 2. Band Alarms View

struct BandAlarmsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var alarmOn = WakeAlarm.isEnabled
    @State private var wakeMinutes = WakeAlarm.wakeMinutes
    @State private var schedule = WakeAlarm.schedule
    @State private var editingWeekday: Int? = nil
    @State private var editingMinutes = 7 * 60
    @State private var savedConfirmation = false

    private var nextWake: Date? {
        WakeAlarm.nextWakeDate()
    }

    private var isBandConfirmed: Bool {
        store.band.isCurrentBandAlarmAcknowledged(for: nextWake)
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 6) {
                // Section 1: Master Wake Alarm Card
                Panel {
                    SectionTitle("WAKE ALARM")
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Silent Haptic Alarm")
                                .font(StrapTypography.body(14, weight: .bold))
                                .foregroundStyle(Color.appFG)
                            Text("Wakes you with gentle wrist vibrations")
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                        }
                        Spacer()
                        Toggle("", isOn: $alarmOn)
                            .labelsHidden()
                            .tint(Color.appGood)
                            .onChange(of: alarmOn) { _, newValue in
                                WakeAlarm.isEnabled = newValue
                                store.band.syncWakeAlarm(force: true)
                                savedConfirmation = true
                            }
                    }
                    .padding(.vertical, 4)

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    // Next Armed Alarm Status Banner
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Next Scheduled Wake")
                                .font(StrapTypography.body(13, weight: .medium))
                                .foregroundStyle(Color.appFG)
                            if alarmOn, let next = nextWake {
                                Text(next.formatted(date: .abbreviated, time: .shortened))
                                    .font(StrapTypography.body(11))
                                    .foregroundStyle(Color.appMuted)
                            } else {
                                Text("No alarm set")
                                    .font(StrapTypography.body(11))
                                    .foregroundStyle(Color.appMuted)
                            }
                        }
                        Spacer()
                        if alarmOn, nextWake != nil {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(isBandConfirmed ? Color.appGood : Color.appWarn)
                                    .frame(width: 7, height: 7)
                                Text(isBandConfirmed ? "Band acknowledged" : "Pending sync")
                                    .font(StrapTypography.body(11, weight: .semibold))
                                    .foregroundStyle(isBandConfirmed ? Color.appGood : Color.appWarn)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.appRaised))
                        }
                    }
                    .padding(.vertical, 4)

                    if savedConfirmation {
                        Text(alarmOn ? "Alarm preference updated. Synchronizing with strap…" : "Alarm disabled.")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appGood)
                            .padding(.top, 2)
                    }
                }

                // Section 2: 7-Day Weekly Repeat Schedule
                Panel {
                    SectionTitle("WEEKLY SCHEDULE (7 DAYS)")
                    Text("Configure different wake targets for weekdays and weekends. Reconnect strap to upload updated schedules.")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                        .padding(.bottom, 6)

                    ForEach(schedule) { dayEntry in
                        VStack(spacing: 0) {
                            HStack(spacing: 12) {
                                // Day Name
                                Text(dayEntry.weekdayShort.uppercased())
                                    .font(StrapTypography.body(12, weight: .bold))
                                    .foregroundStyle(dayEntry.isEnabled ? Color.appFG : Color.appMuted)
                                    .frame(width: 36, alignment: .leading)

                                Text(dayEntry.weekdayName)
                                    .font(StrapTypography.body(13, weight: .medium))
                                    .foregroundStyle(dayEntry.isEnabled ? Color.appFG : Color.appMuted)

                                Spacer()

                                // Time Picker Trigger
                                Button {
                                    editingWeekday = dayEntry.weekday
                                    editingMinutes = dayEntry.wakeMinutes
                                } label: {
                                    Text(CoachFormat.clock(dayEntry.wakeMinutes))
                                        .font(StrapTypography.metric(15, weight: .bold))
                                        .foregroundStyle(dayEntry.isEnabled ? Color.appFG : Color.appMuted)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.appRaised))
                                }
                                .disabled(!dayEntry.isEnabled || !alarmOn)

                                // Individual Day Toggle
                                Toggle("", isOn: Binding(
                                    get: { dayEntry.isEnabled },
                                    set: { newEnabled in
                                        WakeAlarm.updateSchedule(weekday: dayEntry.weekday, isEnabled: newEnabled, wakeMinutes: dayEntry.wakeMinutes)
                                        schedule = WakeAlarm.schedule
                                        store.band.syncWakeAlarm(force: true)
                                    }
                                ))
                                .labelsHidden()
                                .tint(Color.appGood)
                                .disabled(!alarmOn)
                            }
                            .padding(.vertical, 6)

                            if dayEntry.weekday != 7 {
                                Divider().background(Color.appLine).padding(.vertical, 2)
                            }
                        }
                    }
                }

                // Section 3: Band Haptic Vibration Test
                Panel {
                    SectionTitle("BAND HAPTIC SYNC & TEST")
                    Text(store.band.bandAlarmMessage)
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                        .padding(.vertical, 4)

                    if store.band.canTestBuzz {
                        Divider().background(Color.appLine).padding(.vertical, 4)
                        Button {
                            store.band.testBuzz()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: StrapIcon.Device.vibrationBuzz)
                                Text(store.band.testingBuzz ? "Sending buzz…" : "Test Band Vibration Buzz")
                                    .font(StrapTypography.body(13, weight: .semibold))
                            }
                            .foregroundStyle(Color.appAccent)
                            .padding(.vertical, 6)
                        }
                        .disabled(store.band.testingBuzz)

                        if !store.band.buzzMessage.isEmpty {
                            Text(store.band.buzzMessage)
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                        }
                    }
                }

                // Section 4: Emergency Backup Notification
                Panel {
                    SectionTitle("EMERGENCY PHONE BACKUP")
                    Text("When notifications are allowed, your phone schedules an alert for every enabled wake time. This backup does not check the band's battery and can sound even when the band alarm is working.")
                        .font(StrapTypography.body(11.5))
                        .foregroundStyle(Color.appMuted)
                }
            }
        }
        .navigationTitle("Band Alarms")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: Binding(
            get: { editingWeekday.map { DayIdentifiable(id: $0) } },
            set: { editingWeekday = $0?.id }
        )) { dayIdent in
            NavigationStack {
                VStack(spacing: 16) {
                    DatePicker("Wake time", selection: Binding(
                        get: {
                            var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
                            c.hour = (editingMinutes / 60) % 24
                            c.minute = editingMinutes % 60
                            return Calendar.current.date(from: c) ?? Date()
                        },
                        set: { newDate in
                            let c = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                            editingMinutes = (c.hour ?? 7) * 60 + (c.minute ?? 0)
                        }
                    ), displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .padding()

                    Spacer()
                }
                .navigationTitle("Set \(schedule.first(where: { $0.weekday == dayIdent.id })?.weekdayName ?? "") Wake")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            WakeAlarm.updateSchedule(weekday: dayIdent.id, isEnabled: true, wakeMinutes: editingMinutes)
                            schedule = WakeAlarm.schedule
                            editingWeekday = nil
                            store.band.syncWakeAlarm(force: true)
                        }
                        .font(StrapTypography.body(16, weight: .bold))
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { editingWeekday = nil }
                    }
                }
            }
            .presentationDetents([.height(320)])
        }
    }
}

private struct DayIdentifiable: Identifiable {
    let id: Int
}

/// Shared by the two diagnostic entry points; full backups are never filtered.
private struct DiagnosticRangeControls: View {
    @Binding var selection: DiagnosticDateScope.Selection
    @Binding var from: Date
    @Binding var through: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Diagnostic range", selection: $selection) {
                ForEach(DiagnosticDateScope.Selection.allCases) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
            .pickerStyle(.menu)
            if selection == .custom {
                DatePicker("From", selection: $from, in: ...Date(), displayedComponents: .date)
                DatePicker("To (inclusive)", selection: $through, in: ...Date(), displayedComponents: .date)
            }
            Text(selection == .fullHistory
                 ? "Full history includes retained diagnostic evidence across dates and can be large. It is not a restorable backup. ZIPs contain private records that may identify you or the band."
                 : "Selected dates include timestamped history, complete attributed day metrics and BLE logs. Mixed-date raw captures and untimed caches are omitted. ZIPs can still contain identifying sensor records and logs; use Quick Diagnostic Report for status only.")
                .font(StrapTypography.body(10.5))
                .foregroundStyle(Color.appMuted)
        }
    }
}

private struct QuickDiagnosticShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct QuickDiagnosticShareController: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            DispatchQueue.main.async { dismiss() }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// One tap prepares a small local status receipt and opens the system chooser.
/// Actual sharing/saving is the user's decision; no automatic transmission.
private struct QuickDiagnosticReportControl: View {
    @EnvironmentObject private var store: AppStore
    @State private var progress: Progress?
    @State private var shareItem: QuickDiagnosticShareItem?
    @State private var error: String?
    let exportBusy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                makeReport()
            } label: {
                HStack {
                    Image(systemName: "doc.text.magnifyingglass")
                    Text("Quick Diagnostic Report")
                        .font(StrapTypography.body(13.5, weight: .semibold))
                    Spacer()
                    if progress != nil { ProgressView().controlSize(.small) }
                }
                .foregroundStyle(Color.appAccent)
                .padding(.vertical, 6)
            }
            .accessibilityIdentifier("diagnostics.quickReport")
            .disabled(exportBusy || progress != nil || shareItem != nil)
            Text("Small local JSON: build, sync state, reason codes, memory and file metadata only. No raw records, logs, food diary or hardware identifiers. Opens the system save/share menu; not a backup or integrity validation.")
                .font(StrapTypography.body(10.5))
                .foregroundStyle(Color.appMuted)
            if let error {
                Text(error).font(StrapTypography.body(11)).foregroundStyle(Color.appWarn)
            }
        }
        .sheet(item: $shareItem) { item in
            QuickDiagnosticShareController(url: item.url)
        }
        .onDisappear { progress?.cancel() }
    }

    @MainActor private func makeReport() {
        guard !exportBusy, progress == nil, shareItem == nil else { return }
        error = nil
        let cancellation = Progress(totalUnitCount: 0)
        progress = cancellation
        let now = Date()
        let snapshot = QuickDiagnosticReport.Snapshot(sampledAt: now,
            build: .capture(algorithmVersion: SleepSession.algorithmVersion),
            band: store.band.quickDiagnosticState(at: now),
            metrics: .init(store.healthMonitor))
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        Task {
            defer { progress = nil }
            do {
                let url = try await Task.detached(priority: .utility) {
                    try QuickDiagnosticReport.write(snapshot: snapshot, support: support, cancellation: cancellation)
                }.value
                if cancellation.isCancelled {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                shareItem = .init(url: url)
            } catch is CancellationError {
                // Leaving the screen or cancelling does not publish a file.
            } catch {
                self.error = QuickDiagnosticReport.Failure().localizedDescription
            }
        }
    }
}

@MainActor
private func makeDiagnosticContext(store: AppStore, anonymized: Bool) -> PersistenceDiagnostics.SkipAndAvailabilitySummary {
    let pipeline = store.band.rawPipelineDiagnostics
    let monitor = store.healthMonitor
    var unavailableReasons: [String: String] = [:]
    for vital in HealthVital.allCases {
        if let reason = monitor[vital].unavailableReason {
            unavailableReasons[String(describing: vital)] = reason
        }
    }
    if let sleepReason = store.band.summary?.sleepStaging?.reason {
        unavailableReasons["sleep"] = sleepReason
    }
    if !store.band.isConnected { unavailableReasons["bleLink"] = "offline" }
    var rejectedCounters = pipeline.rejectedByRoute
    for (reason, count) in pipeline.passiveWireCoverage?.rejectedByReason ?? [:] {
        rejectedCounters["wire_" + reason, default: 0] += count
    }
    return PersistenceDiagnostics.SkipAndAvailabilitySummary(
        generatedAt: Date(), anonymized: anonymized, bandMetricsDatabasePresent: false,
        incompleteHistory: store.band.hasIncompleteHistoryForContract,
        incompleteHistoryReason: store.band.incompleteHistoryReason,
        missingRawIMUStage: pipeline.diagnoseRawIMUPipeline().rawValue,
        totalDataNotifications: pipeline.totalDataNotifications,
        totalDataReassemblyDrops: pipeline.totalDataReassemblyDrops,
        rejectedByReason: rejectedCounters, unavailableReasons: unavailableReasons,
        firmwareRevision: store.band.firmwareRevision, hardwareRevision: store.band.hardwareRevision,
        model: PersistenceDiagnostics.diagnosticModelLabel(modelNumber: store.band.modelNumber,
            bandName: store.band.bandName, preferredBandName: store.band.preferredBandName, anonymized: anonymized),
        hardwareModelNumber: store.band.modelNumber)
}

// MARK: - 3. Data Management View

struct DataManagementView: View {
    @EnvironmentObject private var store: AppStore
    @State private var exportURL: URL?
    @State private var diagnosticSelection: DiagnosticDateScope.Selection = DiagnosticDateScope.defaultSelection
    @State private var diagnosticFrom = Date()
    @State private var diagnosticThrough = Date()
    @State private var exportError: String?
    @State private var preparingExport = false
    @State private var exportingBackup = false
    @State private var diagnosticProgress: Progress?
    @State private var diagnosticStage: PersistenceDiagnostics.Stage?
    @State private var showRestoreImporter = false
    @State private var restorePreview: StrapBackup.Preview?
    @State private var restoreStatus: String?
    @State private var restoreBusy = false
    @State private var restoreProgress: Progress?
    @State private var showWhoopImporter = false
    @State private var importingWhoop = false
    @State private var whoopImportStatus = "No WHOOP file imported"
    @State private var showPortablePreview = false
    @State private var portableBusy = false
    @State private var portableStatus: String?

    private var backupUnavailable: Bool {
        preparingExport || store.band.isConnected || store.band.isAnalyzingHistory || store.band.isSavingHistory
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 6) {
                StorageUsagePanel()

                // SECTION 1: WHOOP DATA IMPORT
                Panel {
                    SectionTitle("WHOOP ARCHIVE IMPORT")
                    Button {
                        showWhoopImporter = true
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.down")
                            Text(importingWhoop ? "Importing…" : "Import WHOOP ZIP or CSV")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            if importingWhoop { ProgressView().controlSize(.small) }
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }
                    .disabled(importingWhoop)

                    if !whoopImportStatus.isEmpty {
                        Text(whoopImportStatus)
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                            .padding(.top, 2)
                    }

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    NavigationLink { ImportHistoryView() } label: {
                        HStack {
                            Image(systemName: "list.bullet.rectangle")
                            Text("Inspect Past Import Records")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Color.appFG)
                        .padding(.vertical, 6)
                    }
                }

                Panel {
                    SectionTitle("WOOP / NOOP PORTABLE BACKUP")
                    Button {
                        showPortablePreview = true
                    } label: {
                        Label(portableBusy ? "Inspecting…" : "Inspect portable backup", systemImage: "doc.text.magnifyingglass")
                            .font(StrapTypography.body(13.5, weight: .semibold))
                            .foregroundStyle(Color.appAccent)
                    }
                    .disabled(portableBusy)
                    Hint("Read-only schema preview for NOOP SQLite or .noopbak. No records are merged. Other Woop formats require validation.")
                    if let portableStatus {
                        Text(portableStatus).font(StrapTypography.body(11)).foregroundStyle(Color.appMuted)
                    }
                }

                // SECTION 2: BACKUP & RESTORE
                Panel {
                    SectionTitle("STRAP BACKUP & RESTORE")
                    Button {
                        prepareFourCSVExport()
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.up")
                            Text("Export WHOOP-style Data (ZIP)")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }
                    .disabled(preparingExport || store.band.isAnalyzingHistory || store.band.isSavingHistory)
                    Text("Four compact CSV summaries. No raw sensor history; not a full restore backup.")
                        .font(StrapTypography.body(10.5))
                        .foregroundStyle(Color.appMuted)
                    Divider().background(Color.appLine).padding(.vertical, 4)
                    Text("Food Diary is separate from STRAP backups and iOS device backup. Use Health → Food Diary → Export private food diary JSON before reinstalling.")
                        .font(StrapTypography.body(10.5))
                        .foregroundStyle(Color.appMuted)
                        .accessibilityIdentifier("dataManagement.foodDiaryScope")
                    Button {
                        prepareExport(fullBackup: true)
                    } label: {
                        HStack {
                            Image(systemName: "externaldrive.badge.checkmark")
                            Text("Export Full STRAP Backup (ZIP)")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            if preparingExport && exportingBackup { ProgressView().controlSize(.small) }
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }
                    .disabled(backupUnavailable)
                    Text("For history larger than 1 GB per file, use More → Backup & Restore → Create large backup ZIP. Both ZIP formats use the same verified restore option below.")
                        .font(StrapTypography.body(10.5))
                        .foregroundStyle(Color.appMuted)

                    if backupUnavailable && store.band.isConnected {
                        Text("Disconnect band before full database backup to guarantee SQLite snapshot integrity.")
                            .font(StrapTypography.body(10.5))
                            .foregroundStyle(Color.appMuted)
                    }

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    QuickDiagnosticReportControl(exportBusy: preparingExport)

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    DiagnosticRangeControls(selection: $diagnosticSelection,
                                            from: $diagnosticFrom, through: $diagnosticThrough)
                        .disabled(preparingExport)
                        .onChange(of: diagnosticSelection) { _, _ in exportURL = nil }
                        .onChange(of: diagnosticFrom) { _, _ in exportURL = nil }
                        .onChange(of: diagnosticThrough) { _, _ in exportURL = nil }

                    Button {
                        prepareExport(fullBackup: false)
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.up")
                            Text("Export Diagnostics ZIP")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            if preparingExport && !exportingBackup { ProgressView().controlSize(.small) }
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }
                    .disabled(preparingExport)

                    if let diagnosticProgress {
                        HStack {
                            Text(diagnosticStage?.label ?? "Preparing diagnostics")
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                            Spacer()
                            Button("Cancel") { diagnosticProgress.cancel() }
                                .font(StrapTypography.body(12, weight: .semibold))
                        }
                    }

                    if let exportURL {
                        Divider().background(Color.appLine).padding(.vertical, 4)
                        ShareLink(item: exportURL) {
                            HStack {
                                Image(systemName: "square.and.arrow.up.fill")
                                Text("Save Export File to Files / iCloud")
                                    .font(StrapTypography.body(13.5, weight: .bold))
                                Spacer()
                            }
                            .foregroundStyle(Color.appGood)
                            .padding(.vertical, 6)
                        }
                    }

                    if let exportError {
                        Text(exportError).font(StrapTypography.body(11)).foregroundStyle(Color.appWarn)
                    }

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    Button {
                        showRestoreImporter = true
                    } label: {
                        HStack {
                            Image(systemName: "arrow.counterclockwise")
                            Text("Restore STRAP Backup (ZIP)")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }
                    .disabled(restoreBusy || restorePreview != nil)
                    Text("Select a fully available ZIP from local Files, iCloud Drive, Google Drive or Dropbox. STRAP verifies the archive before staging any restore.")
                        .font(StrapTypography.body(10.5))
                        .foregroundStyle(Color.appMuted)

                    Button {
                        guard !restoreBusy, restorePreview == nil else { return }
                        restoreBusy = true
                        restoreStatus = "Verifying latest automatic backup…"
                        Task {
                            defer { restoreBusy = false }
                            do {
                                let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                                restorePreview = try await Task.detached(priority: .userInitiated) {
                                    try StrapBackup.inspectLatestAutomatic(support: support)
                                }.value
                                restoreStatus = nil
                            } catch { restoreStatus = error.localizedDescription }
                        }
                    } label: {
                        HStack {
                            Image(systemName: "clock.arrow.circlepath")
                            Text("Restore Latest Automatic Backup")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }
                    .disabled(restoreBusy || restorePreview != nil)

                    if let restoreProgress {
                        Button("Cancel restore preparation") {
                            restoreProgress.cancel()
                            restoreStatus = "Canceling restore preparation…"
                        }
                        .font(StrapTypography.body(12, weight: .semibold))
                        .foregroundStyle(Color.appAccent)
                    }
                    if let restoreStatus {
                        Text(restoreStatus)
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appGood)
                            .padding(.top, 2)
                    }
                }

                // SECTION 3: REVISIONS & CORRECTIONS
                Panel {
                    SectionTitle("REVISIONS & CORRECTIONS")
                    NavigationLink { SleepRecoveryView() } label: {
                        HStack {
                            Image(systemName: "clock.arrow.circlepath")
                            Text("Preview & Recover Saved Sleep")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Color.appFG)
                        .padding(.vertical, 6)
                    }

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    NavigationLink { ManualActivityHistoryView() } label: {
                        HStack {
                            Image(systemName: "figure.run.circle")
                            Text("Manual Activity History & Merges")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Color.appFG)
                        .padding(.vertical, 6)
                    }

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    NavigationLink(value: Route.sleepAnalysis) {
                        HStack {
                            StrapIconView(asset: .healthSleep, size: 16, frameWidth: 16, color: .appFG)
                            Text("Sleep Staging Epoch Export (CSV)")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Color.appFG)
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .navigationTitle("Data Import & Export")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showPortablePreview, allowedContentTypes: [.item]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                portableBusy = true
                Task {
                    defer { portableBusy = false; if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let report = try await Task.detached(priority: .userInitiated) {
                            try PortableBackupInspection.inspect(url)
                        }.value
                        portableStatus = report.description
                    } catch { portableStatus = error.localizedDescription }
                }
            } catch { portableStatus = error.localizedDescription }
        }
        .fileImporter(isPresented: $showWhoopImporter, allowedContentTypes: [.zip, .commaSeparatedText, .plainText]) { result in
            importWhoopFile(result)
        }
        .fileImporter(isPresented: $showRestoreImporter, allowedContentTypes: [.zip, .json]) { result in
            guard !restoreBusy, restorePreview == nil else { return }
            do {
                let url = try result.get()
                restoreBusy = true
                restoreStatus = "Reading and verifying selected backup…"
                Task {
                    defer { restoreBusy = false }
                    do {
                        restorePreview = try await Task.detached(priority: .userInitiated) { () throws -> StrapBackup.Preview in
                            if url.pathExtension.lowercased() == "json" {
                                // Preserve the existing local repository manifest
                                // route (its sibling chunks require repository access).
                                let scoped = url.startAccessingSecurityScopedResource()
                                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                                return try StrapBackup.inspect(url)
                            }
                            return try ExternalBackupTransport.withPickedZIP(url) {
                                var preview: StrapBackup.Preview?
                                do {
                                    try ExternalBackupTransport.coordinatedRead(url) { coordinated in
                                        guard coordinated.pathExtension.lowercased() != "json" else {
                                            throw ExternalBackupTransport.Failure(message: "Files provider changed the selected archive.")
                                        }
                                        preview = try StrapBackup.inspect(coordinated)
                                    }
                                    guard let preview else {
                                        throw ExternalBackupTransport.Failure(message: "Selected backup could not be read.")
                                    }
                                    return preview
                                } catch {
                                    if let preview { StrapBackup.discard(preview) }
                                    throw error
                                }
                            }
                        }.value
                        restoreStatus = nil
                    } catch { restoreStatus = error.localizedDescription }
                }
            } catch { restoreStatus = error.localizedDescription }
        }
        .alert("Restore preview", isPresented: Binding(get: { restorePreview != nil }, set: { if !$0 { restorePreview = nil } })) {
            Button("Stage for next launch") {
                guard let preview = restorePreview, !restoreBusy else { return }
                restorePreview = nil
                prepareRestore(preview)
            }
            Button("Cancel", role: .cancel) {
                if let preview = restorePreview {
                    restorePreview = nil
                    // Do not remove a multi-file extracted tree on the UI actor.
                    Task.detached { StrapBackup.discard(preview) }
                }
            }
        } message: { Text(restorePreview?.description ?? "") }
    }

    @MainActor private func prepareRestore(_ preview: StrapBackup.Preview) {
        guard !restoreBusy else { return }
        restoreBusy = true
        let progress = Progress(totalUnitCount: 0)
        restoreProgress = progress
        restoreStatus = "Verifying and staging copied backup…"
        Task {
            defer {
                restoreProgress = nil
                restoreBusy = false
            }
            do {
                let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                try await Task.detached(priority: .userInitiated) {
                    do {
                        try StrapBackup.stage(preview, support: support, cancellation: progress) { stage in
                            Task { @MainActor in
                                guard restoreProgress === progress, !progress.isCancelled else { return }
                                restoreStatus = stage.label
                            }
                        }
                    } catch {
                        // The source export is unchanged. The UI no longer
                        // owns this extracted private preview on either path.
                        StrapBackup.discard(preview)
                        throw error
                    }
                }.value
                // A later Cancel cannot undo an already published pending
                // restore. Stage itself only observes cancellation pre-rename.
                restoreStatus = "Backup validated and staged. Restart STRAP to complete restore. Existing records take precedence."
            } catch {
                restoreStatus = error is CancellationError
                    ? "Restore preparation canceled. Existing records are unchanged."
                    : error.localizedDescription
            }
        }
    }

    private func importWhoopFile(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            importingWhoop = true
            whoopImportStatus = "Reading and validating WHOOP export…"
            Task {
                defer { if scoped { url.stopAccessingSecurityScopedResource() }; importingWhoop = false }
                do {
                    let plan = try await Task.detached(priority: .userInitiated) {
                        try WhoopImportBatch.prepare(url, fromDate: nil, throughDate: nil)
                    }.value
                    try plan.commit()
                    let updated = store.band.importWhoopHistory(plan.biometricRows)
                    store.refreshWhoopImportedHistory()
                    whoopImportStatus = plan.summary(updatedDays: updated)
                } catch { whoopImportStatus = "Import failed: " + error.localizedDescription }
            }
        } catch { whoopImportStatus = "Import failed: " + error.localizedDescription }
    }

    private func prepareFourCSVExport() {
        exportURL = nil
        exportError = nil
        exportingBackup = false
        preparingExport = true
        let days = store.band.days
        let allDetected = (store.band.summary?.activities ?? []) + store.detectedBandActivities
        var seen = Set<Int>()
        let detected = allDetected.filter {
            !store.activities.isDetectedDeleted($0) && seen.insert($0.startUnix).inserted
        }
        let live = store.liveActivities
        let manual = store.manualActivities
        let journal = Array(store.journalEntries.values)
        Task {
            defer { preparingExport = false }
            do {
                exportURL = try await Task.detached(priority: .userInitiated) {
                    try StrapFourCSVExport.write(StrapFourCSVExport.files(
                        days: days, detected: detected, live: live, manual: manual, journal: journal))
                }.value
            } catch { exportError = error.localizedDescription }
        }
    }

    @MainActor private func prepareExport(fullBackup: Bool) {
        exportURL = nil
        exportError = nil
        exportingBackup = fullBackup
        preparingExport = true
        // The already separate manual backup keeps its existing lifecycle.
        let progress = fullBackup ? nil : Progress(totalUnitCount: 0)
        diagnosticProgress = progress
        diagnosticStage = nil
        Task {
            defer {
                diagnosticProgress = nil
                diagnosticStage = nil
                preparingExport = false
            }
            do {
                let scope: DiagnosticDateScope?
                if fullBackup { scope = nil }
                else {
                    scope = try DiagnosticDateScope.make(diagnosticSelection,
                        from: diagnosticFrom, through: diagnosticThrough)
                }
                let backupProof = fullBackup ? try await store.band.flushPersistedCaches() : nil
                let context = fullBackup ? nil : makeDiagnosticContext(store: store, anonymized: true)
                let fm = FileManager.default
                let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let url = try await Task.detached(priority: .userInitiated) {
                    try PersistenceDiagnostics.write(support: support, documents: documents,
                        preferenceSource: { .defaults(excluding: fullBackup ? [] : PersistenceDiagnostics.anonymizedExclusions) },
                        fullBackup: fullBackup, diagnosticScope: scope, cancellation: progress, skipSummary: context,
                        report: { stage in
                            if let progress {
                                DispatchQueue.main.async {
                                    if diagnosticProgress === progress { diagnosticStage = stage }
                                }
                            }
                        }, backupCaptureVerification: backupProof)
                }.value
                if progress?.isCancelled == true {
                    try? fm.removeItem(at: url)
                    throw CancellationError()
                }
                exportURL = url
            } catch {
                exportError = progress?.isCancelled == true ? "Diagnostics export canceled." : error.localizedDescription
            }
        }
    }
}

// MARK: - 4. Notification Settings View

struct NotificationSettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("strap.rhrTrendAlertsEnabled") private var rhrTrendAlertsEnabled = false
    @AppStorage("strap.journalReminderEnabled") private var journalReminderEnabled = false
    @AppStorage("strap.journalReminderMinutes") private var journalReminderMinutes = 480
    @AppStorage("strap.lowBatteryNoticeEnabled") private var lowBatteryNoticeEnabled = false
    @AppStorage("strap.recoveryRecapNoticeEnabled") private var recoveryRecapNoticeEnabled = false
    @AppStorage("strap.workoutSavedNoticeEnabled") private var workoutSavedNoticeEnabled = false
    @State private var denied = false
    @State private var permissionStatus: String = "Checking permissions…"
    @State private var authorized = false

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 6) {
                Panel {
                    SectionTitle("SYSTEM NOTIFICATION STATUS")
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(permissionStatus)
                                .font(StrapTypography.body(14, weight: .bold))
                                .foregroundStyle(Color.appFG)
                            Text("Local notifications require iOS authorization")
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                        }
                        Spacer()
                        Circle()
                            .fill(authorized ? Color.appGood : Color.appWarn)
                            .frame(width: 10, height: 10)
                    }
                    .padding(.vertical, 4)

                    if !authorized {
                        Divider().background(Color.appLine).padding(.vertical, 4)
                        Button {
                            if denied, let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            } else {
                                requestPermission()
                            }
                        } label: {
                            Text(denied ? "Open iOS Settings" : "Request Notification Access")
                                .font(StrapTypography.body(13, weight: .semibold))
                                .foregroundStyle(Color.appAccent)
                        }
                    }
                }

                Panel {
                    SectionTitle("WAKE ALARM")
                    NavigationLink {
                        BandAlarmsView()
                    } label: {
                        MoreSettingsDetailRow(title: "Edit wake alarm schedule",
                            subtitle: "Configure your band alarm and weekly schedule.",
                            titleColor: .appAccent, accessory: .navigation)
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                }

                Panel {
                    SectionTitle("BAND & ACTIVITY")
                    Toggle("Low band battery reminder", isOn: $lowBatteryNoticeEnabled)
                        .tint(Color.appAccent)
                    Hint("At most once per local day for a newly received battery reading of 15% or less while connected and not charging.")
                    Divider().overlay(Color.appLine).padding(.vertical, 10)
                    Toggle("Morning recovery recap", isOn: $recoveryRecapNoticeEnabled)
                        .tint(Color.appAccent)
                    Hint("Once today's recorded recovery is available.")
                    Divider().overlay(Color.appLine).padding(.vertical, 10)
                    Toggle("Workout saved reminder", isOn: $workoutSavedNoticeEnabled)
                        .tint(Color.appAccent)
                    Hint("Only after a recording is successfully saved. No personal metrics in notification text.")
                }

                Panel {
                    SectionTitle("JOURNAL REMINDER")
                    Toggle("Daily journal reminder", isOn: $journalReminderEnabled)
                        .tint(Color.appAccent)
                    if journalReminderEnabled {
                        DatePicker("Reminder time", selection: Binding(
                            get: {
                                let parts = JournalReminderSchedule.components(minutes: journalReminderMinutes)
                                return Calendar.current.date(bySettingHour: parts.hour ?? 8, minute: parts.minute ?? 0, second: 0, of: Date()) ?? Date()
                            },
                            set: { date in
                                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                                journalReminderMinutes = (parts.hour ?? 8) * 60 + (parts.minute ?? 0)
                            }
                        ), displayedComponents: .hourAndMinute)
                    }
                    Hint("Uses iPhone local time and notification permission. The reminder does not read or change your journal answers.")
                }

                Panel {
                    SectionTitle("RESTING HEART RATE TREND")
                    Toggle("Resting HR trend alert", isOn: $rhrTrendAlertsEnabled)
                        .tint(Color.appAccent)
                    Hint("Optional wellness reminder: at least 10 bpm above the median of seven or more qualifying prior nights. At most once per recorded day; not a medical alarm. iOS notification permission required.")
                }

                Panel {
                    SectionTitle("LOCAL PRIVACY")
                    Text("STRAP notification triggers are evaluated and scheduled entirely on your iPhone using local notification scheduling. No network requests or notification servers are ever contacted.")
                        .font(StrapTypography.body(11.5))
                        .foregroundStyle(Color.appMuted)
                }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { checkPermission() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { checkPermission() }
        }
    }

    private func checkPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                denied = settings.authorizationStatus == .denied
                switch settings.authorizationStatus {
                case .authorized, .provisional, .ephemeral:
                    permissionStatus = "Notifications Allowed"
                    authorized = true
                case .denied:
                    permissionStatus = "Notifications Denied in iOS Settings"
                    authorized = false
                case .notDetermined:
                    permissionStatus = "Permission Not Yet Requested"
                    authorized = false
                @unknown default:
                    permissionStatus = "Status Unknown"
                    authorized = false
                }
            }
        }
    }

    private func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                checkPermission()
                Task { await JournalReminderSchedule.refresh(enabled: journalReminderEnabled, minutes: journalReminderMinutes) }
            }
        }
    }
}

// MARK: - 5. App Preferences View

struct AppPreferencesView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("strap.appearanceMode") private var appearanceMode = "system"
    @AppStorage("strap.navigationGlass") private var navigationGlass = false
    @AppStorage("strap.workout.keepScreenOn") private var keepScreenOn = false
    @AppStorage("strap.healthWidgetEnabled") private var healthWidgetEnabled = false
    @AppStorage("strap.spo2ResearchEnabled") private var spo2ResearchEnabled = false
    @AppStorage("strap.spo2ResearchReport") private var spo2ResearchReport = "No research capture yet."

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 6) {
                Panel {
                    SectionTitle("APPEARANCE & DISPLAY")
                    Picker("Appearance", selection: $appearanceMode) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .pickerStyle(.segmented)
                    .padding(.bottom, 12)
                    Toggle("Keep workout screen awake", isOn: $keepScreenOn)
                        .tint(Color.appAccent)
                    Hint("Optional. Keeps the display awake only while actively recording on the workout screen. Normal sleep is restored when paused, backgrounded or leaving the screen.")
                    Divider().overlay(Color.appLine).padding(.vertical, 10)
                    Toggle("Liquid Glass navigation", isOn: $navigationGlass)
                        .tint(Color.appAccent)
                    Divider().overlay(Color.appLine).padding(.vertical, 10)
                    Toggle("Share health metrics with widgets", isOn: $healthWidgetEnabled)
                        .tint(Color.appAccent)
                    Hint("Off by default. Enabling makes your daily score snapshot available to your installed Home Screen widget. Turning off removes the shared snapshot; iOS controls widget refresh.")
                    Divider().overlay(Color.appLine).padding(.vertical, 10)
                    Text("Measurements are shown in metric units. Localized times follow your iPhone settings.")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }

                Panel {
                    SectionTitle("RESEARCH & EXPERIMENTAL")
                    Toggle(isOn: $spo2ResearchEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Collect SpO₂ Research Candidates")
                                .font(StrapTypography.body(13.5, weight: .medium))
                                .foregroundStyle(Color.appFG)
                            Text("Extract candidate pulses from V18 Gen5 hardware packets")
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                        }
                    }
                    .tint(Color.appGood)
                    .padding(.vertical, 4)

                    if spo2ResearchEnabled {
                        Text(spo2ResearchReport)
                            .font(StrapTypography.body(10.5))
                            .foregroundStyle(Color.appMuted)
                            .padding(.top, 4)
                    }
                }

                Panel {
                    SectionTitle("PREVIEW & TESTING")
                    Toggle("Design preview with sample data", isOn: $store.settings.designPreview)
                        .font(StrapTypography.body(13.5, weight: .medium))
                        .tint(Color.appAccent)
                        .padding(.vertical, 4)

                    Text("OFF: every unmeasured metric shows — and waiting states explain what data is needed. ON: labelled sample values fill the layout behind a visible banner.")
                        .font(StrapTypography.body(10.5))
                        .foregroundStyle(Color.appMuted)
                        .padding(.top, 2)
                }

                PrivateTypographySettings()
            }
        }
        .navigationTitle("App Preferences")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 6. App Information View

struct AppInfoView: View {
    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 6) {
                Panel {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("STRAP")
                            .font(StrapTypography.metric(28, weight: .bold))
                            .foregroundStyle(Color.appFG)
                        Text("LOCAL-FIRST BIOMETRIC CLIENT")
                            .font(StrapTypography.body(11, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(Color.appAccent)
                        Text("Version 1.0 (Build \(BuildInfo.revision))")
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appMuted)
                    }
                    .padding(.vertical, 8)
                }

                Panel {
                    SectionTitle("LOCAL-FIRST ARCHITECTURE")
                    Text("STRAP is an offline-capable, clean-room client engineered for WHOOP 5.0 and WHOOP MG devices. All signal processing, heart rate tracking, HRV analysis, strain accumulation, and sleep calculations run directly on your iPhone. These calculations do not require a cloud service. Data may leave your device through optional integrations you enable (such as Apple Health, Strava or cloud AI health sharing) or exports you choose. The optional Files backup handoff is manual and off by default. Backup ZIPs are not app-encrypted; your chosen Files provider may upload them, and STRAP cannot verify that upload.")
                        .font(StrapTypography.body(12.5))
                        .foregroundStyle(Color.appMuted)
                        .padding(.vertical, 4)
                }

                Panel {
                    SectionTitle("DEVELOPER ICON REGISTRY")
                    NavigationLink {
                        IconGalleryView()
                    } label: {
                        HStack {
                            Image(systemName: "square.grid.3x3.fill")
                            Text("Developer Icon Gallery & Contact Sheet")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }
                }

                Panel {
                    SectionTitle("COMMUNITY & REPOSITORY")
                    ShareLink(item: "Experience offline health tracking with STRAP: https://github.com/ribhupanwar/whoop-mg-client") {
                        HStack {
                            Image(systemName: "square.and.arrow.up")
                            Text("Share STRAP with Friends")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    Link(destination: URL(string: "https://github.com/ribhupanwar/whoop-mg-client")!) {
                        HStack {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                            Text("Open GitHub Repository")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Color.appFG)
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .navigationTitle("App Information")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 7. Diagnostics & Support View

struct DiagnosticsSupportView: View {
    @EnvironmentObject private var store: AppStore
    @State private var exportURL: URL?
    @State private var diagnosticSelection: DiagnosticDateScope.Selection = DiagnosticDateScope.defaultSelection
    @State private var diagnosticFrom = Date()
    @State private var diagnosticThrough = Date()
    @State private var activityDecisionURL: URL?
    @State private var pipelineDiagnosticsURL: URL?
    @State private var exportError: String?
    @State private var preparingExport = false
    @State private var diagnosticProgress: Progress?
    @State private var diagnosticStage: PersistenceDiagnostics.Stage?
    @State private var exportOperationReportURL: URL?
    @State private var anonymizeDiagnostics = true
    @State private var rawCaptureDurationSeconds: Double = 60
    @State private var rawCaptureLabel: String = "rest"
    @State private var confirmLegacyRecovery = false
    @State private var registeringLegacyRecovery = false
    @State private var legacyRecoveryStatus: String?
    @State private var legacyBackfillProgress: HistoryDatabase.OwnerLegacyBackfillProgress?
    @State private var refreshingLegacyProgress = false

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 6) {
                // Section 1: CoreBluetooth & Central State
                Panel {
                    SectionTitle("COREBLUETOOTH RESTORATION & LINK")
                    infoRow("Bluetooth Central State", value: "Powered On")
                    Divider().background(Color.appLine)
                    infoRow("Restoration Identifier", value: "strap.central.restore")
                    Divider().background(Color.appLine)
                    infoRow("Active Connection", value: store.band.isConnected ? "Connected" : store.band.status.title)
                    Divider().background(Color.appLine)
                    infoRow("HR Bond Status", value: store.band.hrBondConfirmed ? "Bond Confirmed" : "Not Bonded")
                }

                // Section 2: Hardware Details
                Panel {
                    SectionTitle("HARDWARE IDENTITY")
                    infoRow("Device Serial Number", value: store.band.serialNumber ?? (store.band.isConnected ? "Reading from strap…" : "Unavailable offline"))
                    Divider().background(Color.appLine)
                    infoRow("Device Model", value: store.band.modelNumber ?? store.band.bandName ?? store.band.preferredBandName ?? "WHOOP 5.0 / MG")
                    Divider().background(Color.appLine)
                    infoRow("Firmware Revision", value: store.band.firmwareRevision ?? "Reading from strap…")
                    Divider().background(Color.appLine)
                    infoRow("Hardware Revision", value: store.band.hardwareRevision ?? "WHOOP MG")
                }

                // Section 3: Historical Sync & Packet Stream
                Panel {
                    SectionTitle("STREAM & PACKET INTEGRITY")
                    infoRow("Last Packet Received", value: store.band.lastPacketReceivedAt?.formatted(date: .abbreviated, time: .standard) ?? "None")
                    Divider().background(Color.appLine)
                    infoRow("Last History Sync", value: store.band.lastHistorySyncAt?.formatted(date: .abbreviated, time: .shortened) ?? "None")
                    Divider().background(Color.appLine)
                    infoRow("Packet Decoder Format", value: "V18 Gen5 Maverick / R24")
                    Divider().background(Color.appLine)
                    infoRow("Live RR Packets Processed", value: "\(store.band.type40RRPackets + store.band.standardRRPackets)")
                    Divider().background(Color.appLine)
                    infoRow("History Records With R-R Data", value: "\(store.band.historyRRRecords)")
                    Divider().background(Color.appLine)
                    let pipeline = store.band.rawPipelineDiagnostics
                    infoRow("Raw IMU Missing Stage", value: pipeline.diagnoseRawIMUPipeline().rawValue)
                    Divider().background(Color.appLine)
                    infoRow("BLE Chunks / Frames / Drops", value: "\(pipeline.totalDataNotifications) / \(pipeline.reassembledFramesByCharacteristic["fd4b0005_data", default: 0]) / \(pipeline.totalDataReassemblyDrops)")
                    Divider().background(Color.appLine)
                    infoRow("0x2B / 0x33 / 0x34 Frames", value: "\(store.band.remainingNativeRoutes.type43Frames) / \(store.band.remainingNativeRoutes.type51Frames) / \(store.band.remainingNativeRoutes.type52Frames)")
                    Divider().background(Color.appLine)
                    NavigationLink(value: Route.dataQuality) {
                        HStack {
                            Text("Capture Data Quality")
                                .font(StrapTypography.body(13, weight: .medium))
                                .foregroundStyle(Color.appFG)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(StrapTypography.body(11, weight: .semibold))
                                .foregroundStyle(Color.appMuted)
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("diagnostics.dataQuality")
                }

                // Section 3b: Experimental Bounded Raw IMU Capture (WHOOP 5/MG)
                Panel {
                    SectionTitle("EXPERIMENTAL RAW IMU CAPTURE")
                    Toggle(isOn: Binding(
                        get: { store.band.rawIMUCaptureFeatureEnabled },
                        set: { store.band.setRawIMUCaptureFeatureEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Enable Bounded Raw IMU Research Capture")
                                .font(StrapTypography.body(13, weight: .medium))
                                .foregroundStyle(Color.appFG)
                            Text("Off by default. Uses verified 0x51 + 0x6A sequence; does not affect sleep/HRV/Recovery scoring.")
                                .font(StrapTypography.body(10.5))
                                .foregroundStyle(Color.appMuted)
                        }
                    }
                    .tint(Color.appSleep)
                    .padding(.vertical, 4)

                    if store.band.rawIMUCaptureFeatureEnabled {
                        Picker("Activity Label", selection: $rawCaptureLabel) {
                            Text("Rest").tag("rest")
                            Text("Walk").tag("walk")
                            Text("Run").tag("run")
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: rawCaptureLabel) { _, label in
                            store.band.markBoundedRawIMUCapture(label)
                        }

                        Picker("Duration Limit", selection: $rawCaptureDurationSeconds) {
                            Text("30s").tag(30.0)
                            Text("60s").tag(60.0)
                            Text("120s").tag(120.0)
                            Text("300s").tag(300.0)
                        }
                        .pickerStyle(.segmented)

                        HStack(spacing: 10) {
                            if store.band.rawIMUCaptureActive {
                                Button("Stop Raw Capture") {
                                    store.band.stopBoundedRawIMUCapture(reason: "user_stopped")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.appWarn)
                            } else {
                                Button("Start Bounded Capture") {
                                    store.band.startBoundedRawIMUCapture(
                                        durationSeconds: rawCaptureDurationSeconds,
                                        label: rawCaptureLabel
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.appAccent)
                                .disabled(!store.band.isConnected || !store.band.hrBondConfirmed)
                            }
                        }
                        .padding(.top, 4)

                        if let status = store.band.rawIMUCaptureStatus {
                            Text(status)
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                        }
                    }
                }

                // Section 4: Sensor Feeds
                Panel {
                    SectionTitle("SENSOR STATUS & FEEDS")
                    sensorFeedRow(name: "Optical PPG (Green / Red / IR)", status: store.band.isConnected ? "Active" : "Idle")
                    Divider().background(Color.appLine)
                    sensorFeedRow(name: "3-Axis Accelerometer (25-50 Hz)", status: store.band.isConnected ? "Active" : "Idle")
                    Divider().background(Color.appLine)
                    sensorFeedRow(name: "Capacitive Contact (CapSense)", status: store.band.isConnected ? "Monitoring" : "Idle")
                    Divider().background(Color.appLine)
                    sensorFeedRow(name: "Battery Fuel Gauge", status: store.band.batteryPercent.map { "\($0)%" } ?? "Unknown")
                }

                // Section 5: Diagnostics Export
                Panel {
                    SectionTitle("DIAGNOSTICS EXPORT")
                    Toggle(isOn: $anonymizeDiagnostics) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Anonymize Hardware Identifiers")
                                .font(StrapTypography.body(13, weight: .medium))
                                .foregroundStyle(Color.appFG)
                            Text("Hides paired identity in the summary. Raw sensor records and BLE logs can still identify the device.")
                                .font(StrapTypography.body(10.5))
                                .foregroundStyle(Color.appMuted)
                        }
                    }
                    .tint(Color.appGood)
                    .padding(.vertical, 4)
                    .disabled(preparingExport)
                    .onChange(of: anonymizeDiagnostics) { _, _ in exportURL = nil }

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    QuickDiagnosticReportControl(exportBusy: preparingExport)

                    Divider().background(Color.appLine).padding(.vertical, 4)

                    DiagnosticRangeControls(selection: $diagnosticSelection,
                                            from: $diagnosticFrom, through: $diagnosticThrough)
                        .disabled(preparingExport)
                        .onChange(of: diagnosticSelection) { _, _ in exportURL = nil }
                        .onChange(of: diagnosticFrom) { _, _ in exportURL = nil }
                        .onChange(of: diagnosticThrough) { _, _ in exportURL = nil }

                    Button {
                        prepareDiagnosticExport()
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.up")
                            Text("Generate Diagnostics Archive")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                            if preparingExport { ProgressView().controlSize(.small) }
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }
                    .disabled(preparingExport)

                    if let diagnosticProgress {
                        HStack {
                            Text(diagnosticStage?.label ?? "Preparing diagnostics")
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                            Spacer()
                            Button("Cancel") { diagnosticProgress.cancel() }
                                .font(StrapTypography.body(12, weight: .semibold))
                        }
                    }

                    if let exportURL {
                        Divider().background(Color.appLine).padding(.vertical, 4)
                        ShareLink(item: exportURL) {
                            HStack {
                                Image(systemName: "square.and.arrow.up.fill")
                                Text("Save Diagnostics Bundle")
                                    .font(StrapTypography.body(13.5, weight: .bold))
                                Spacer()
                            }
                            .foregroundStyle(Color.appGood)
                            .padding(.vertical, 6)
                        }
                    }

                    Button("Generate Export Failure Report") {
                        exportError = nil
                        do {
                            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                            exportOperationReportURL = try PersistenceDiagnostics.exportOperationReport(support: support)
                        } catch { exportError = error.localizedDescription }
                    }
                    if let exportOperationReportURL {
                        ShareLink("Share Export Failure JSON", item: exportOperationReportURL)
                    }
                    Text("Small operation log with sampled memory and last export stage. An incomplete operation is not proof of a crash.")
                        .font(StrapTypography.body(10.5))
                        .foregroundStyle(Color.appMuted)

                    Button("Generate Activity Decision Report") {
                        preparingExport = true
                        exportError = nil
                        activityDecisionURL = nil
                        Task {
                            defer { preparingExport = false }
                            do { activityDecisionURL = try await store.band.exportActivityDecisions() }
                            catch { exportError = error.localizedDescription }
                        }
                    }
                    .disabled(preparingExport)
                    if let activityDecisionURL {
                        ShareLink("Share Activity Decision JSON", item: activityDecisionURL)
                    }

                    Button("Recover Legacy Sensor Captures") {
                        confirmLegacyRecovery = true
                    }
                    .disabled(registeringLegacyRecovery)
                    Button("Refresh Legacy Recovery Progress") {
                        refreshLegacyRecoveryProgress()
                    }
                    .disabled(refreshingLegacyProgress || registeringLegacyRecovery)
                    if let progress = legacyBackfillProgress {
                        infoRow("Legacy captures registered", value: String(progress.registeredFiles))
                        infoRow("Legacy captures scanned", value: String(progress.scannedFiles))
                        infoRow("Legacy captures pending", value: String(progress.pendingFiles))
                        infoRow("New revision records inserted", value: String(progress.insertedRecords))
                        infoRow("Exact / cross-transport duplicates", value: "\(progress.exactDuplicates) / \(progress.crossTransportDuplicates)")
                        infoRow("Conflicts / rejected records", value: "\(progress.conflicts) / \(progress.rejectedRecords)")
                        infoRow("Failed transactions", value: String(progress.failedTransactions))
                    }
                    if let legacyRecoveryStatus {
                        Text(legacyRecoveryStatus)
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                    }

                    Button("Generate Raw Pipeline Diagnostics JSON") {
                        exportError = nil
                        pipelineDiagnosticsURL = nil
                        do { pipelineDiagnosticsURL = try store.band.exportPipelineDiagnostics() }
                        catch { exportError = error.localizedDescription }
                    }
                    if let pipelineDiagnosticsURL {
                        ShareLink("Share Pipeline Diagnostics JSON", item: pipelineDiagnosticsURL)
                    }

                    if let capture = store.band.backlogHistoryCaptureShareURL {
                        ShareLink("Share Failed Backlog Capture", item: capture)
                        Text("Contains private sensor data from the failed backlog pass. Share only with someone you trust.")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                    }

                    if let capture = store.band.failedHistoryCaptureShareURL {
                        ShareLink("Share Failed History Capture", item: capture)
                        Text("This file contains sensor data. Share only with someone you trust.")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                    }

                    if let rawPath = store.band.lastRawCapturePath ?? store.band.lastCapturePath,
                       FileManager.default.fileExists(atPath: rawPath) {
                        ShareLink("Share Latest Raw Capture JSONL", item: URL(fileURLWithPath: rawPath))
                    }

                    Divider().background(Color.appLine).padding(.vertical, 4)
                    ShareLink(item: BLEDiagnosticLog.shared.exportURL()) {
                        HStack {
                            Image(systemName: "waveform.path.ecg")
                            Text("Export BLE Logs")
                                .font(StrapTypography.body(13.5, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.vertical, 6)
                    }

                    if let exportError {
                        Text(exportError).font(StrapTypography.body(11)).foregroundStyle(Color.appWarn)
                    }
                }

                // Section 6: Hardware Support Guidelines
                Panel {
                    SectionTitle("OFFLINE HARDWARE SUPPORT")
                    Text("• Sensor Placement: Position the optical sensor 1 finger-width above the wrist bone with snug band tension.\n• Double-Tap Pairing: Firmly double-tap the top of your WHOOP band until the blue LED blinks to advertise.\n• Reconnection: STRAP automatically reconnects to your paired band in the background when in range using bounded exponential backoff.")
                        .font(StrapTypography.body(11.5))
                        .foregroundStyle(Color.appMuted)
                        .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Diagnostics & Support")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Confirm legacy capture ownership", isPresented: $confirmLegacyRecovery,
                            titleVisibility: .visible) {
            Button("Confirm same band and recover") {
                registeringLegacyRecovery = true
                legacyRecoveryStatus = "Checking local capture identity..."
                store.band.recoverOwnerConfirmedLegacyCaptures { result in
                    registeringLegacyRecovery = false
                    switch result {
                    case .success(let count):
                        legacyRecoveryStatus = count > 0
                            ? "\(count) closed captures registered. Replay is queued; registration is not a recovered-record count."
                            : "No additional eligible legacy captures found."
                        refreshLegacyRecoveryProgress()
                    case .failure(let error):
                        legacyRecoveryStatus = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Confirm only if every older local STRAP capture came from this same paired physical band, with no imported captures or other bands. Raw records will be validated and deduplicated by STRAP. If unsure, cancel.")
        }
    }

    private func refreshLegacyRecoveryProgress() {
        refreshingLegacyProgress = true
        store.band.readOwnerLegacyBackfillProgress { result in
            refreshingLegacyProgress = false
            switch result {
            case .success(let progress):
                legacyBackfillProgress = progress
            case .failure(let error):
                legacyBackfillProgress = nil
                legacyRecoveryStatus = error.localizedDescription
            }
        }
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(StrapTypography.body(12, weight: .medium))
                .foregroundStyle(Color.appMuted)
            Spacer()
            Text(value)
                .font(StrapTypography.body(12, weight: .semibold))
                .foregroundStyle(Color.appFG)
        }
        .padding(.vertical, 4)
    }

    private func sensorFeedRow(name: String, status: String) -> some View {
        HStack {
            Text(name)
                .font(StrapTypography.body(12, weight: .medium))
                .foregroundStyle(Color.appFG)
            Spacer()
            Text(status)
                .font(StrapTypography.body(11, weight: .semibold))
                .foregroundStyle(status == "Active" || status == "Monitoring" ? Color.appGood : Color.appMuted)
        }
        .padding(.vertical, 3)
    }

    @MainActor private func prepareDiagnosticExport() {
        exportURL = nil
        exportError = nil
        preparingExport = true
        let progress = Progress(totalUnitCount: 0)
        diagnosticProgress = progress
        Task {
            defer {
                diagnosticProgress = nil
                diagnosticStage = nil
                preparingExport = false
            }
            do {
                let anonymize = anonymizeDiagnostics
                let scope = try DiagnosticDateScope.make(diagnosticSelection,
                    from: diagnosticFrom, through: diagnosticThrough)
                let skipSummary = makeDiagnosticContext(store: store, anonymized: anonymize)
                let fm = FileManager.default
                let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let url = try await Task.detached(priority: .utility) {
                    try PersistenceDiagnostics.write(support: support, documents: documents,
                        preferenceSource: {
                            .defaults(excluding: anonymize ? PersistenceDiagnostics.anonymizedExclusions : [])
                        }, fullBackup: false, diagnosticScope: scope, cancellation: progress, skipSummary: skipSummary) { stage in
                            DispatchQueue.main.async {
                                if diagnosticProgress === progress { diagnosticStage = stage }
                            }
                        }
                }.value
                if progress.isCancelled {
                    try? fm.removeItem(at: url)
                    throw CancellationError()
                }
                exportURL = url
            } catch {
                exportError = progress.isCancelled ? "Diagnostics export canceled." : error.localizedDescription
            }
        }
    }
}

/// A single opt-in repeating local notification. No health data in its content.
enum JournalReminderSchedule {
    static let identifier = "strap.journal.dailyReminder"

    static func components(minutes: Int) -> DateComponents {
        let safe = (0..<1440).contains(minutes) ? minutes : 480
        return DateComponents(hour: safe / 60, minute: safe % 60)
    }

    @MainActor
    static func refresh(enabled: Bool, minutes: Int) async {
        let center = UNUserNotificationCenter.current()
        if !enabled {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            return
        }
        let settings = await center.notificationSettings()
        guard !Task.isCancelled else { return }
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "STRAP Journal"
        content.body = "Take a moment for your daily check-in."
        let trigger = UNCalendarNotificationTrigger(dateMatching: components(minutes: minutes), repeats: true)
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        } catch {
            // Keep permission and actual scheduling distinct; the next active
            // scene refresh retries rather than claiming delivery.
            print("STRAP journal reminder scheduling failed: \(error.localizedDescription)")
        }
    }
}

/// Local, generic notices. No biometric values in lock-screen text.
enum LocalWellnessNotice: String {
    case battery, recovery, workout

    var enabledKey: String {
        switch self {
        case .battery: return "strap.lowBatteryNoticeEnabled"
        case .recovery: return "strap.recoveryRecapNoticeEnabled"
        case .workout: return "strap.workoutSavedNoticeEnabled"
        }
    }
    var title: String {
        switch self {
        case .battery: return "STRAP · Band battery"
        case .recovery: return "STRAP · Morning recap"
        case .workout: return "STRAP · Workout saved"
        }
    }
    var message: String {
        switch self {
        case .battery: return "Your band battery is low. Open STRAP to check charging."
        case .recovery: return "Your recorded recovery is ready to review."
        case .workout: return "Open STRAP to review your saved session."
        }
    }
    static func lowBattery(_ value: Int) -> Bool { (0...15).contains(value) }

    @MainActor private static var inFlight = Set<String>()

    @MainActor
    static func post(_ kind: Self, id: String, defaults: UserDefaults = .standard,
                     stillValid: () -> Bool) async {
        let key = "strap.localNotice.last." + kind.rawValue
        let requestID = "strap.localNotice." + kind.rawValue + "." + id
        guard defaults.bool(forKey: kind.enabledKey), defaults.string(forKey: key) != id,
              stillValid(), inFlight.insert(requestID).inserted else { return }
        defer { inFlight.remove(requestID) }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard !Task.isCancelled, defaults.bool(forKey: kind.enabledKey), stillValid(),
              [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
        let content = UNMutableNotificationContent()
        content.title = kind.title
        content.body = kind.message
        do {
            try await center.add(UNNotificationRequest(identifier: requestID, content: content, trigger: nil))
            defaults.set(id, forKey: key)
        } catch {
            // A failed submission remains eligible for a later fresh event.
        }
    }
}
