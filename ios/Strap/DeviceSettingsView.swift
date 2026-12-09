import SwiftUI
import UIKit
struct DeviceSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var selectedTab: Tab = .status
    private enum Tab { case status, advanced }

    private var band: BandLink { store.band }
    private var connection: BandConnectionPresentation { band.connectionPresentation }
    private var pairActionTitle: String { band.preferredBandID == nil ? "Pair a device" : "Search for another band" }
    @State private var showPairingSheet = false
    @State private var showUnpairConfirmation = false
    @State private var showSafetySheet = false
    @State private var showRebootConfirmation = false
    @State private var showClearCacheConfirmation = false

    var body: some View {
        Screen {
            VStack(spacing: 16) {
                segmentedTabBar
                    .padding(.top, 4)

                if selectedTab == .status {
                    statusTabView
                } else {
                    advancedTabView
                }
            }
        }
        .navigationTitle("DEVICE SETTINGS")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPairingSheet) {
            PairDeviceView()
                .environmentObject(store)
        }
        .sheet(isPresented: $showSafetySheet) {
            safetyAndRegulatorySheet
        }
        .confirmationDialog(
            "Are you sure?",
            isPresented: $showUnpairConfirmation,
            titleVisibility: .visible
        ) {
            Button("Unpair device", role: .destructive) {
                store.unpairBand()
            }
            Button("Cancel", role: .cancel) { }
        }
        .confirmationDialog(
            "Reboot WHOOP?",
            isPresented: $showRebootConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reboot", role: .destructive) {
                store.rebootBand()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("It will take a few moments to reboot your WHOOP. Historical data stored on your band and phone is preserved.")
        }
        .confirmationDialog(
            "Clear Local App Cache?",
            isPresented: $showClearCacheConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Cache", role: .destructive) {
                store.clearLocalData()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This clears downloaded health history on this phone. Data stored on your WHOOP band will re-sync upon connection.")
        }
    }

    private var segmentedTabBar: some View {
        HStack(spacing: 0) {
            tabButton("STATUS", tab: .status)
            tabButton("ADVANCED", tab: .advanced)
        }
        .background(Color.appRaised, in: RoundedRectangle(cornerRadius: AppLayout.controlRadius))
    }

    private func tabButton(_ title: String, tab: Tab) -> some View {
        Button {
            guard selectedTab != tab else { return }
            StrapFeedback.selection()
            withAnimation(reduceMotion ? nil : StrapMotion.selection) { selectedTab = tab }
        } label: {
            Text(title)
                .font(StrapTypography.body(13, weight: .semibold))
                .foregroundStyle(selectedTab == tab ? Color.appFG : Color.appMuted)
                .frame(maxWidth: .infinity, minHeight: AppLayout.actionMinHeight)
                .background {
                    if selectedTab == tab {
                        RoundedRectangle(cornerRadius: AppLayout.controlRadius)
                            .fill(Color.appAccent.opacity(0.16))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
    }

    private var statusTabView: some View {
        VStack(spacing: 0) {
            statusHeaderPanel
            batteryGaugePanel
            HistorySyncCard()
            broadcastHRPanel
            alarmHapticsPanel
        }
    }

    private var statusHeaderPanel: some View {
        BandDevicePanel {
            Label(deviceName, systemImage: StrapIcon.Device.bandSensor)
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)

            BandConnectionIndicator(connection: connection)
                .accessibilityIdentifier("deviceSettings.connectionStatus")

            if let detail = connection.detail {
                Text(detail)
                    .font(.body)
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(Color.appLine)
            infoRow(label: "Last successful history sync", value: band.lastHistorySyncAt.map {
                $0.formatted(date: .abbreviated, time: .shortened)
            } ?? "No completed sync")
            infoRow(label: "Firmware", value: band.firmwareRevision ?? "Unavailable")

            if connection == .ready && band.historySyncError == nil {
                Button {
                    band.readHistory()
                } label: {
                    Label("Sync now", systemImage: "arrow.clockwise")
                        .frame(minHeight: AppLayout.actionMinHeight)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("deviceSettings.sync")
            } else if band.preferredBandID != nil
                        && (connection == .disconnected || connectionFailed) {
                Button {
                    store.connectBand()
                } label: {
                    Label("Reconnect", systemImage: "link").frame(minHeight: AppLayout.actionMinHeight)
                }
                .buttonStyle(.bordered)
            }

            if connection == .permissionDenied,
               let settings = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(settings) }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }

            Button {
                showPairingSheet = true
            } label: {
                Label(pairActionTitle, systemImage: "magnifyingglass")
                    .frame(minHeight: AppLayout.actionMinHeight)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("deviceSettings.pair")
        }
    }

    private var deviceName: String {
        if band.isConnected { return band.bandName ?? band.modelNumber ?? "Your band" }
        return band.preferredBandName ?? "Your band"
    }

    private var connectionFailed: Bool {
        if case .failed = connection { return true }
        return false
    }

    private var batteryGaugePanel: some View {
        BandBatteryReading(band: band) { reading in
            BandDevicePanel {
                SectionTitle("Battery and wear")
                HStack(spacing: AppLayout.cardSpacing) {
                    BandBatteryGlyph(battery: reading, charging: band.chargingPresentation == true, animateCharging: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(reading.percent.map { "\($0)%" } ?? "Unavailable")
                            .font(reading.percent == nil ? .title3 : .largeTitle.monospacedDigit())
                            .fontWeight(.semibold)
                        if let observedAt = reading.observedAt {
                            Text(observedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.footnote)
                                .foregroundStyle(Color.appMuted)
                        }
                        if reading.percent != nil && !reading.isCurrent {
                            Text("Last reported level")
                                .font(.footnote)
                                .foregroundStyle(Color.appMuted)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if band.chargingPresentation == true {
                    Label("Charging", systemImage: "bolt.fill")
                        .foregroundStyle(Color.appGood)
                        .accessibilityIdentifier("deviceSettings.charging")
                } else if reading.isLow {
                    Label("Low battery", systemImage: "exclamationmark.circle")
                        .foregroundStyle(Color.appWarn)
                }
                Divider().overlay(Color.appLine)
                infoRow(label: "Charging status", value: chargingText)
                infoRow(label: "Battery pack", value: packText)
                infoRow(label: "Wrist contact", value: wristText)
            }
        }
    }

    private var chargingText: String {
        guard let charging = band.chargingPresentation else { return "Unavailable" }
        return charging ? "Confirmed by band" : "Off"
    }

    private var packText: String {
        guard band.isConnected, let attached = band.batteryPackAttached else { return "Unavailable" }
        if attached, let pct = band.batteryPackPercent {
            return String(format: "Attached (%.0f%%)", pct)
        }
        return attached ? "Attached" : "Removed"
    }

    private var wristText: String {
        guard band.isConnected else { return "Unavailable" }
        switch band.wristState {
        case .onWrist: return "On wrist"
        case .offWrist: return "Off wrist"
        case .uncertain: return "Checking contact"
        case .unknown: return "Unavailable"
        }
    }

    private var broadcastHRPanel: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(
                    get: { store.band.isBroadcastingHR },
                    set: { store.setBroadcastHeartRate(enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BROADCAST HEART RATE")
                            .font(StrapTypography.metric(12, weight: .bold))
                            .foregroundStyle(Color.appFG)

                        Text("TO COMPATIBLE APPS & DEVICES")
                            .font(StrapTypography.metric(9, weight: .semibold))
                            .foregroundStyle(Color.appMuted)
                    }
                }
                .disabled(!connection.isReady)
                .tint(Color.appGood)

                Text(connection.isReady
                    ? "Shares live heart rate with compatible Bluetooth devices."
                    : "Connect your band to configure heart rate broadcast.")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
        }
    }

    private var alarmHapticsPanel: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("WAKE ALARM HAPTICS")
                            .font(StrapTypography.metric(11, weight: .bold))
                            .foregroundStyle(Color.appFG)

                        Text(store.band.bandAlarmMessage)
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                }

                if store.band.canTestBuzz {
                    Button {
                        store.band.testBuzz()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform")
                            Text("Test Vibration Buzz")
                        }
                        .font(StrapTypography.body(11, weight: .bold))
                        .foregroundStyle(Color.appAccent)
                        .frame(minHeight: StrapDesign.Layout.minimumTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - ADVANCED TAB VIEW

    private var advancedTabView: some View {
        VStack(spacing: 16) {
            // 1. Hardware Details (Device ID, Firmware Version)
            advancedHardwareSection

            // 2. Connectivity & Pairing (Pair, Unpair)
            advancedConnectivitySection

            // 3. Maintenance Controls (Firmware Check, Reboot, Erase)
            advancedMaintenanceSection

            // 4. Regulatory & Compliance
            advancedRegulatorySection

            // 5. Diagnostics & Telemetry
            diagnosticsTelemetrySection
        }
    }

    private var advancedHardwareSection: some View {
        MoreSettingsCard("HARDWARE DETAILS") {

            infoRow(
                label: "DEVICE ID",
                value: store.band.serialNumber ?? (store.band.isConnected ? "Reading from strap…" : "Unavailable offline")
            )

            Divider().background(Color.appLine)

            infoRow(
                label: "FIRMWARE",
                value: store.band.firmwareRevision ?? (store.band.isConnected ? "Reading from strap…" : "Unavailable offline")
            )

            Divider().background(Color.appLine)

            infoRow(
                label: "HARDWARE REVISION",
                value: store.band.hardwareRevision ?? "Unavailable"
            )

            Divider().background(Color.appLine)

            infoRow(
                label: "SAVED PERIPHERAL ID",
                value: store.band.preferredBandID ?? "None"
            )

            if let hello = store.band.gen5HelloInfo {
                Divider().background(Color.appLine)

                infoRow(
                    label: "HARDWARE CAPABILITY",
                    value: "Fam \(hello.hardwareFamily) · PCBA \(hello.pcbaRevision) · Opt \(hello.opticalDiscriminator)"
                )

                Divider().background(Color.appLine)

                infoRow(
                    label: "SIGPROC VERSION",
                    value: hello.sigprocVersion
                )
            }
        }
    }

    private var advancedConnectivitySection: some View {
        MoreSettingsCard("CONNECTIVITY & PAIRING") {
            Button {
                showPairingSheet = true
            } label: {
                MoreSettingsDetailRow(title: pairActionTitle, icon: "link",
                    subtitle: "Find your own nearby WHOOP. The saved band changes only after successful pairing.",
                    accessory: .navigation)
            }
            .buttonStyle(MoreSettingsPressStyle())

            if store.band.preferredBandID != nil || store.band.isConnected {
                Divider().overlay(Color.appLine)
                Button {
                    showUnpairConfirmation = true
                } label: {
                    MoreSettingsDetailRow(title: "UNPAIR DEVICE", icon: "xmark.circle",
                        subtitle: "Remove this band from STRAP and disconnect Bluetooth.",
                        titleColor: .appHigh, accessory: .action("UNPAIR", .appHigh))
                }
                .buttonStyle(MoreSettingsPressStyle())
            }
        }
    }

    private var advancedMaintenanceSection: some View {
        MoreSettingsCard("MAINTENANCE CONTROLS") {
            NavigationLink {
                FirmwareImageLabView()
            } label: {
                MoreSettingsDetailRow(title: "FIRMWARE LAB", icon: "cpu",
                    subtitle: "Inspect a local image and run a simulation. Hardware installation disabled.",
                    titleColor: .appAccent, accessory: .navigation)
            }
            .buttonStyle(MoreSettingsPressStyle())
            .accessibilityIdentifier("deviceSettings.firmwareLab")

            Divider().overlay(Color.appLine)
            NavigationLink {
                ResearchBridgeDiagnosticsView(band: store.band)
            } label: {
                MoreSettingsDetailRow(title: "RESEARCH BRIDGE", icon: "desktopcomputer",
                    subtitle: "Inspect live contact and power, export diagnostics, and test a secure PC collector.",
                    accessory: .navigation)
            }
            .buttonStyle(MoreSettingsPressStyle())
            .accessibilityIdentifier("deviceSettings.researchBridge")

            Divider().overlay(Color.appLine)
            Button {
                showRebootConfirmation = true
            } label: {
                MoreSettingsDetailRow(title: "REBOOT DEVICE", icon: "arrow.clockwise",
                    subtitle: store.band.rebootMessage ?? "Reboot your WHOOP to restart the device without losing stored flash data.",
                    accessory: store.band.isRebooting ? .progress :
                        .action(store.band.isConnected ? "REBOOT" : "OFFLINE",
                                store.band.isConnected ? .appAccent : .appMuted))
            }
            .buttonStyle(MoreSettingsPressStyle())
            .disabled(!store.band.isConnected || store.band.isRebooting)

            Divider().overlay(Color.appLine)
            Button {
                showClearCacheConfirmation = true
            } label: {
                MoreSettingsDetailRow(title: "CLEAR LOCAL APP CACHE", icon: "trash",
                    subtitle: "Clear cached history and recalculations on this phone. On-band data remains untouched.",
                    accessory: .action("RESET", .appHigh))
            }
            .buttonStyle(MoreSettingsPressStyle())

            Divider().overlay(Color.appLine)
            MoreSettingsDetailRow(title: "ON-BAND FLASH ERASE", icon: "lock.shield",
                subtitle: "Destructive hardware flash wipe (FORCE_TRIM 0x19) is quarantined. Restricted to factory calibration harnesses.",
                titleColor: .appMuted, accessory: .restricted("QUARANTINED"))
        }
    }

    private var advancedRegulatorySection: some View {
        MoreSettingsCard("LEGAL & REGULATORY") {
            NavigationLink {
                RegulatoryLabelsView()
                    .environmentObject(store)
            } label: {
                MoreSettingsDetailRow(title: "REGULATORY LABELS", icon: "doc.text",
                    subtitle: "View regulatory labels and compliance information for your WHOOP device.",
                    accessory: .navigation)
            }
            .buttonStyle(MoreSettingsPressStyle())

            Divider().overlay(Color.appLine)
            Button {
                showSafetySheet = true
            } label: {
                MoreSettingsDetailRow(title: "SAFETY & REGULATORY", icon: "checkmark.shield",
                    subtitle: "Important safety information, regulatory statements and product compliance details.",
                    accessory: .navigation)
            }
            .buttonStyle(MoreSettingsPressStyle())
        }
    }

    private var diagnosticsTelemetrySection: some View {
        MoreSettingsCard("DIAGNOSTICS & TELEMETRY") {

            VStack(alignment: .leading, spacing: 6) {
                Text(store.band.hrConnectionDiagnostic)
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)

                if let msg = store.band.lastMessage {
                    Text(msg)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appWarn)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Text(store.band.hrBondConfirmed ? "Handshake confirmed" : "Handshake unconfirmed")
                    Spacer()
                    Text(store.band.connectionRSSI.map { "\($0) dBm" } ?? "RSSI unavailable")
                }
                .font(StrapTypography.body(10))
                .foregroundStyle(Color.appMuted)
                if store.band.isBonded {
                    Text("Band reported a Bluetooth bond event")
                        .font(StrapTypography.body(10))
                        .foregroundStyle(Color.appMuted)
                }
                if let packet = store.band.lastPacketReceivedAt {
                    Text("Last BLE packet: \(packet.formatted(date: .omitted, time: .standard))")
                        .font(StrapTypography.body(10))
                        .foregroundStyle(Color.appMuted)
                }
                if let repair = store.band.lastConnectionRepair {
                    Text(repair)
                        .font(StrapTypography.body(10))
                        .foregroundStyle(Color.appMuted)
                }

                HStack {
                    Text("Type-40 Packets: \(store.band.type40HRPackets)")
                    Spacer()
                    Text("Standard HR: \(store.band.standardHRPackets)")
                }
                .font(StrapTypography.body(10))
                .foregroundStyle(Color.appMuted)
                .padding(.top, 4)

                if let mv = store.band.batteryVoltageMV {
                    Text("Cell voltage: \(mv) mV")
                        .font(StrapTypography.body(10))
                        .foregroundStyle(Color.appMuted)
                }
                if let pages = store.band.conditionPagesBehind {
                    Text("Condition backlog: \(pages) page(s)")
                        .font(StrapTypography.body(10))
                        .foregroundStyle(Color.appMuted)
                }
                if let confirmedEpoch = WakeAlarm.bandConfirmedEpoch {
                    let date = Date(timeIntervalSince1970: Double(confirmedEpoch))
                    Text("Alarm confirmed on band: \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(StrapTypography.body(10))
                        .foregroundStyle(Color.appMuted)
                }
                let activeLeases = store.band.activeSensorStreamPlan.activeConsumerKinds.map(\.rawValue).sorted()
                Text("Live stream leases: \(activeLeases.isEmpty ? "idle" : activeLeases.joined(separator: ", ")) (\(store.band.currentPowerBudget.tier.rawValue))")
                    .font(StrapTypography.body(10))
                    .foregroundStyle(Color.appMuted)
                if !store.band.durableRevisionFrameCounts.isEmpty {
                    let revSummary = store.band.durableRevisionFrameCounts
                        .sorted { $0.key < $1.key }
                        .map { "V\($0.key)=\($0.value)" }
                        .joined(separator: " · ")
                    Text("Durable revision frames: \(revSummary)")
                        .font(StrapTypography.body(10))
                        .foregroundStyle(Color.appMuted)
                }
            }
        }
    }

    private var safetyAndRegulatorySheet: some View {
        NavigationStack {
            Screen {
                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("IMPORTANT SAFETY INSTRUCTIONS")
                            .font(StrapTypography.body(14, weight: .bold))
                            .foregroundStyle(Color.appFG)

                        Text("• WHOOP is not a medical device and is not intended to diagnose, treat, mitigate, cure, or prevent any disease.\n• Do not wear during MRI scans or near high-intensity magnetic fields.\n• Keep battery pack and charging contacts clean and dry.\n• Discontinue use if skin irritation or rash occurs around sensor.")
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appMuted)
                            .lineSpacing(4)
                    }
                }
                .padding(.top, 12)
            }
            .navigationTitle("Safety & Regulatory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        showSafetySheet = false
                    }
                    .font(StrapTypography.body(13, weight: .bold))
                    .foregroundStyle(Color.appAccent)
                }
            }
        }
    }


    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .font(StrapTypography.body(12, weight: .medium))
                .foregroundStyle(Color.appMuted)
            Spacer()
            Text(value)
                .font(StrapTypography.body(12, weight: .semibold))
                .foregroundStyle(Color.appFG)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 9)
    }
}


/// Research-only panel. No background or automatic physiological data upload.
private struct ResearchBridgeDiagnosticsView: View {
    @ObservedObject var band: BandLink
    @State private var endpoint = ""
    @State private var token = ""
    @State private var result = "Not tested"
    @State private var testing = false

    private var diagnosticSummary: String {
        [
            "STRAP research snapshot",
            "Connection: \(band.connectionPresentation.title)",
            "Bluetooth link: \(band.isConnected)",
            "Contact: \(band.isConnected ? band.wristState.rawValue : "unknown")",
            "Charging: \(band.chargingPresentation.map { String($0) } ?? "unknown")",
            "Battery: \(band.batteryPresentation.accessibilityText)",
            "Live HR notifications: \(band.liveHRNotificationCount)"
        ].joined(separator: "\n")
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 16) {
                Panel {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("LIVE BAND DIAGNOSTICS").font(StrapTypography.metric(12, weight: .bold))
                        Text(diagnosticSummary).font(StrapTypography.body(13))
                            .accessibilityIdentifier("researchBridge.liveDiagnostics")
                        ShareLink(item: diagnosticSummary) {
                            Label("SHARE DIAGNOSTIC SNAPSHOT", systemImage: "square.and.arrow.up")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("SECURE PC COLLECTOR").font(StrapTypography.metric(12, weight: .bold))
                        TextField("https://collector.example", text: $endpoint)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .textFieldStyle(.roundedBorder)
                        SecureField("Pairing token", text: $token)
                            .textFieldStyle(.roundedBorder)
                        Button(testing ? "TESTING…" : "TEST CONNECTION") {
                            testConnection()
                        }
                        .disabled(testing || endpoint.isEmpty || token.isEmpty)
                        Text(result).font(StrapTypography.body(12))
                        Text("Sends a synthetic probe only. Live HR, RR, IMU and optical streaming are not enabled. The collector must use trusted HTTPS; the old HTTP prototype is not supported.")
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .navigationTitle("RESEARCH BRIDGE")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func testConnection() {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host != nil, url.user == nil,
              url.password == nil, url.query == nil, url.fragment == nil else {
            result = "Enter a trusted HTTPS collector URL."
            return
        }
        testing = true
        result = "Testing synthetic probe…"
        let pairingToken = token
        Task { @MainActor in
            defer { testing = false }
            do {
                // Never upload live physiological data from this diagnostics screen.
                let sender = try ResearchBridgeSender(endpoint: url, token: pairingToken, deviceID: "strap-research-probe")
                let event = ResearchBridgeSender.Event(timestamp_ms: Int64(Date().timeIntervalSince1970 * 1000),
                    type: "bridge_probe", heart_rate_bpm: nil, rr_intervals_ms: nil)
                _ = try await sender.send([event])
                result = "HTTPS probe accepted."
            } catch {
                result = "Probe failed. Check TLS trust, collector support and token."
            }
        }
    }
}
