import SwiftUI
import UIKit

/// Presentation only. The same resolved model supplies both title and artwork.
/// A generic BLE name never overrides a serial-matched authenticated HELLO.
enum DeviceBandAppearance: Equatable {
    case mg, five, unknown

    static func resolve(hello: Gen5HelloInfo?, serial: String?,
                        hardware: String?, model: String?) -> Self {
        if let hello, let serial, !serial.isEmpty, hello.serial == serial {
            if hello.isMaverick { return .mg }
            if hello.isWhoop5 { return .five }
        }
        let hardware = hardware?.uppercased() ?? ""
        let model = model?.uppercased() ?? ""
        if hardware == "WS50_R00" { return .mg }
        if hardware == "WG50_R45" { return .five }
        if model == "WHOOP MG" || model == "MG" { return .mg }
        if model == "WHOOP 5.0" || model == "5.0" { return .five }
        return .unknown
    }

    var title: String? {
        switch self {
        case .mg: return "WHOOP MG"
        case .five: return "WHOOP 5.0"
        case .unknown: return nil
        }
    }
}

struct DeviceSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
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
    @State private var showDeviceInfo = false

    var body: some View {
        // A screen-owned header avoids iOS 26/27 toolbar glass grouping and
        // keeps the two controls symmetric on modal and pushed routes.
        VStack(spacing: 0) {
            deviceNavigationHeader
            Screen(canvas: LinearGradient(colors: [.clear, .clear],
                                          startPoint: .top, endPoint: .bottom)) {
                VStack(alignment: .leading, spacing: 18) {
                    deviceOverviewHeader
                    segmentedTabBar
                        .padding(.top, 4)

                    if selectedTab == .status {
                        statusTabView
                    } else {
                        advancedTabView
                    }
                }
            }
        }
        .background(LinearGradient.appCanvas.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showDeviceInfo) {
            NavigationStack {
                Screen { advancedHardwareSection }
                    .navigationTitle("DEVICE INFORMATION")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showDeviceInfo = false }
                        }
                    }
            }
        }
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

    private var deviceNavigationHeader: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close device settings")
            .accessibilityIdentifier("deviceSettings.close")

            Text("DEVICE SETTINGS")
                .font(StrapTypography.body(15, weight: .bold))
                .tracking(1.2)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("deviceSettings.title")

            Button { showDeviceInfo = true } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 27, weight: .regular))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Device information")
            .accessibilityIdentifier("deviceSettings.info")
        }
        .foregroundStyle(Color.appFG)
        .padding(.horizontal, AppLayout.screenInset)
        .padding(.vertical, 4)
    }

    private var deviceOverviewHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(connection.isReady ? "CONNECTED TO" : connection.title.uppercased())
                    .font(StrapTypography.body(11, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(connection.tint)
                    .accessibilityIdentifier("deviceSettings.connectionStatus")
                Text(deviceDisplayName.uppercased())
                    .font(StrapTypography.body(15, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color.appFG)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text("LAST SYNC")
                    .font(StrapTypography.body(10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color.appMuted)
                HStack(spacing: 6) {
                    Text(band.lastHistorySyncAt.map { date in
                        Calendar.current.isDateInToday(date)
                            ? date.formatted(date: .omitted, time: .shortened)
                            : date.formatted(date: .abbreviated, time: .shortened)
                    } ?? "Not synced")
                        .font(StrapTypography.body(11, weight: .semibold))
                        .multilineTextAlignment(.trailing)
                    Image(systemName: band.lastHistorySyncAt == nil ? "icloud" : "checkmark.icloud")
                        .foregroundStyle(Color.appMuted)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color.appFG)
            }
        }
        .padding(.top, 12)
    }

    private var segmentedTabBar: some View {
        HStack(spacing: 34) {
            tabButton("STATUS", tab: .status)
            tabButton("ADVANCED", tab: .advanced)
            Spacer(minLength: 0)
        }
    }

    private func tabButton(_ title: String, tab: Tab) -> some View {
        Button {
            guard selectedTab != tab else { return }
            StrapFeedback.selection()
            withAnimation(reduceMotion ? nil : StrapMotion.selection) { selectedTab = tab }
        } label: {
            VStack(spacing: 7) {
                Text(title)
                    .font(StrapTypography.body(12, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(selectedTab == tab ? Color.appFG : Color.appMuted)
                Rectangle()
                    .fill(selectedTab == tab ? Color.appFG : Color.clear)
                    .frame(height: 2)
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: AppLayout.actionMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
    }

    private var statusTabView: some View {
        VStack(spacing: 20) {
            deviceHeroPanel
            broadcastHRPanel
            HistorySyncCard()
            statusHeaderPanel
            batteryGaugePanel
            alarmHapticsPanel
        }
    }

    private var deviceHeroPanel: some View {
        BandBatteryReading(band: band) { reading in
            let charging = band.chargingPresentation == true
            let color: Color = !reading.isCurrent ? .appMuted :
                (charging ? .appGood : ((reading.percent ?? 100) < 20 ? .appHigh :
                    ((reading.percent ?? 100) < 50 ? .appWarn : .appGood)))
            HStack(alignment: .center, spacing: 10) {
                DeviceBandArtwork(appearance: deviceAppearance)
                    .aspectRatio(0.9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text(reading.percent.map { String($0) } ?? "—")
                                .font(StrapTypography.metric(34, weight: .bold))
                                .monospacedDigit()
                            if reading.percent != nil {
                                Text("%").font(StrapTypography.metric(17, weight: .bold))
                            }
                        }
                        .foregroundStyle(Color.appFG)
                        .accessibilityLabel(reading.accessibilityText)
                        .accessibilityIdentifier("deviceSettings.heroBattery")
                        Text(charging ? "CHARGING" : (reading.isCurrent ? (deviceAppearance.title ?? "BATTERY") : (reading.percent == nil ? "UNAVAILABLE" : "LAST REPORTED")))
                            .font(StrapTypography.body(10, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(Color.appMuted)
                            .multilineTextAlignment(.trailing)
                    }
                    ZStack(alignment: .bottom) {
                        Capsule().fill(Color.appFG.opacity(0.12))
                        if let percent = reading.percent, percent > 0 {
                            Capsule().fill(color)
                                .frame(height: 136 * CGFloat(min(100, max(0, percent))) / 100)
                        }
                    }
                    .frame(width: 5, height: 136)
                    .accessibilityHidden(true)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.vertical, 26)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("deviceSettings.bandHero")
        }
    }

    private var statusHeaderPanel: some View {
        BandDevicePanel {
            SectionTitle("Connection details")
            BandConnectionIndicator(connection: connection)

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

    private var deviceAppearance: DeviceBandAppearance {
        guard band.isConnected else { return .unknown }
        return DeviceBandAppearance.resolve(
            hello: band.hrBondConfirmed ? band.gen5HelloInfo : nil,
            serial: band.serialNumber,
            hardware: band.hardwareRevision,
            model: band.modelNumber
        )
    }

    private var deviceDisplayName: String {
        deviceAppearance.title ?? deviceName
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
                        if let source = reading.sourceLabel {
                            Text(source)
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
                infoRow(label: "Battery forecast", value: batteryForecastValue(
                    percent: reading.percent,
                    isCharging: band.chargingPresentation,
                    observedAt: reading.observedAt,
                    deviceID: band.preferredBandID ?? band.serialNumber ?? "default-band"
                ))
            }
        }
    }

    private func batteryForecastValue(percent: Int?, isCharging: Bool?, observedAt: Date?, deviceID: String) -> String {
        if isCharging == true { return "Charging" }
        let res = BatteryIntelligenceStore.shared.currentForecast(
            percent: percent,
            isCharging: isCharging,
            observedAt: observedAt,
            deviceID: deviceID
        )
        if let forecast = res.forecast {
            return res.isStale ? "\(forecast.text) (stale reading)" : forecast.text
        }
        return res.isStale ? "Stale reading — waiting for fresh drain segment" : "Collecting drain history"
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
        Panel(fill: .appRaised) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(
                    get: { store.band.isBroadcastingHR },
                    set: { store.setBroadcastHeartRate(enabled: $0) }
                )) {
                    HStack(spacing: 12) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.appFG)
                            .frame(width: 27, height: 27)
                            .background(Color.appFG.opacity(0.10), in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("BROADCAST HEART RATE")
                                .font(StrapTypography.body(12, weight: .bold))
                                .tracking(0.5)
                                .foregroundStyle(Color.appFG)
                            Text("TO COMPATIBLE APPS & DEVICES")
                                .font(StrapTypography.body(10, weight: .semibold))
                                .foregroundStyle(Color.appMuted)
                        }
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
        VStack(alignment: .leading, spacing: 28) {
            if band.preferredBandID != nil || band.isConnected {
                Button {
                    showUnpairConfirmation = true
                } label: {
                    deviceAction("UNPAIR DEVICE", icon: "link.badge.minus",
                                 subtitle: "Unpair your WHOOP from STRAP. This will remove the Bluetooth connection.")
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    showPairingSheet = true
                } label: {
                    deviceAction("PAIR A DEVICE", icon: "link",
                                 subtitle: "Find your own nearby WHOOP.")
                }
                .buttonStyle(.plain)
            }
            NavigationLink {
                RegulatoryLabelsView()
                    .environmentObject(store)
                    .toolbar(.visible, for: .navigationBar)
            } label: {
                deviceAction("REGULATORY LABELS", icon: "tag",
                             subtitle: "View regulatory labels and compliance information for your WHOOP device.")
            }
            .buttonStyle(.plain)
            Button {
                showSafetySheet = true
            } label: {
                deviceAction("SAFETY & REGULATORY", icon: "tag",
                             subtitle: "Important safety information, regulatory statements and product compliance details.")
            }
            .buttonStyle(.plain)
            NavigationLink {
                firmwareCheckView
                    .toolbar(.visible, for: .navigationBar)
            } label: {
                deviceAction("FIRMWARE CHECK", icon: "cpu",
                             subtitle: "View current firmware and official update availability.")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("deviceSettings.firmwareCheck")
            Button {
                showRebootConfirmation = true
            } label: {
                deviceAction("REBOOT DEVICE", icon: "power",
                             subtitle: band.rebootMessage ?? "Reboot your WHOOP to restart the device.")
            }
            .buttonStyle(.plain)
            .disabled(!band.isConnected || band.isRebooting)
            deviceAction("ERASE DEVICE DATA", icon: "trash",
                         subtitle: "Irreversible on-band erase is quarantined (FORCE_TRIM 0x19). No data will be erased.")
                .opacity(0.65)
                .accessibilityIdentifier("deviceSettings.eraseQuarantined")

            // Keep all existing hardware information and research tools reachable.
            advancedHardwareSection
            advancedMaintenanceSection
            diagnosticsTelemetrySection
        }
    }

    private func deviceAction(_ title: String, icon: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 15) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(Color.appMuted)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Text(title)
                    .font(StrapTypography.body(13, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(Color.appFG)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minHeight: 52)
            .background(Color.appFG.opacity(0.095), in: RoundedRectangle(cornerRadius: 4))
            Text(subtitle)
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var firmwareCheckView: some View {
        Screen {
            VStack(spacing: 16) {
                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("FIRMWARE UPDATE", systemImage: "cpu")
                            .font(StrapTypography.metric(18, weight: .bold))
                            .foregroundStyle(Color.appFG)
                            .accessibilityAddTraits(.isHeader)
                        infoRow(label: "DEVICE", value: deviceDisplayName)
                        infoRow(label: "CURRENT FIRMWARE", value: band.firmwareRevision ?? "Unavailable")
                        infoRow(label: "HARDWARE REVISION", value: band.hardwareRevision ?? "Unavailable")
                        Divider().overlay(Color.appLine)
                        FirmwarePublicReleaseCheck(observedVersion: band.firmwareRevision)
                    }
                }

                BandBatteryReading(band: band) { reading in
                    MoreSettingsCard("UPDATE READINESS") {
                        infoRow(label: "CONNECTION", value: connection.isReady ? "Ready" : "Not ready")
                        infoRow(label: "BATTERY", value: reading.percent.map {
                            reading.isCurrent ? "\($0)%" : "\($0)% · last reported"
                        } ?? "Unavailable")
                        infoRow(label: "LAST COMPLETED SYNC", value: band.lastHistorySyncAt.map {
                            $0.formatted(date: .abbreviated, time: .shortened)
                        } ?? "No completed sync")
                        if connection.isReady, reading.isCurrent, let percent = reading.percent {
                            infoRow(label: "OFFICIAL BATTERY GUIDANCE", value: percent < 20
                                ? "Charge before updating"
                                : percent < 50 ? "Initial minimum met · charge for retry" : "Initial and retry minimums met")
                        } else {
                            infoRow(label: "OFFICIAL BATTERY GUIDANCE", value: "Fresh connected reading required")
                        }
                        Text("WHOOP specifies at least 20% charge for the first attempt and 50% before a failed-update retry. Keep the band close and sync first. This is informational, not permission to install.")
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                MoreSettingsCard("OFFICIAL APP UPDATE") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Until STRAP has an authorized firmware provider and validated installer, use the official app if you choose to update.")
                            .font(StrapTypography.body(13))
                            .foregroundStyle(Color.appFG)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Update the WHOOP app first if needed. In its Device Settings, open Advanced, then Firmware Check and follow any device-specific offer.")
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appMuted)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Keep the phone within 10 feet (3 m). A restart may briefly interrupt Bluetooth. Firmware changes can affect third-party syncing; a public release listing is not a reason to update a working band.")
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appWarn)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("firmwareUpdate.officialHandoff")
                    }
                }

                MoreSettingsCard("UPDATE PROCESS") {
                    VStack(alignment: .leading, spacing: 12) {
                        firmwareStage("1", title: "PACKAGE DOWNLOAD", detail: "Authorized source required")
                        firmwareStage("2", title: "PACKAGE VERIFICATION", detail: "Trusted signature and hardware compatibility required")
                        firmwareStage("3", title: "BAND INSTALLATION", detail: "Disabled — hardware validation required")
                        firmwareStage("4", title: "RESTART AND RESYNC", detail: "Not started — no firmware sent")
                        Divider().overlay(Color.appLine)
                        Text("No update is running. STRAP does not install firmware or send bootloader commands.")
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appWarn)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("firmwareUpdate.installationUnavailable")
                        NavigationLink {
                            FirmwareUpdateWorkflowPreview()
                        } label: {
                            MoreSettingsDetailRow(title: "PREVIEW UPDATE FLOW", icon: "play.rectangle",
                                subtitle: "Explore progress, interruption and restart screens without touching the band.",
                                accessory: .navigation)
                        }
                        .buttonStyle(MoreSettingsPressStyle())
                        .accessibilityIdentifier("firmwareUpdate.preview")
                        NavigationLink {
                            FirmwareImageLabView()
                        } label: {
                            MoreSettingsDetailRow(title: "LOCAL FIRMWARE LAB", icon: "doc.text.magnifyingglass",
                                subtitle: "Inspect a local image without installing it.", accessory: .navigation)
                        }
                        .buttonStyle(MoreSettingsPressStyle())
                        .accessibilityIdentifier("firmwareUpdate.localLab")
                        if let instructions = URL(string: "https://support.whoop.com/s/article/WHOOP-3-0-and-4-0-How-to-Update-Your-Product-s-Firmware") {
                            Link(destination: instructions) {
                                Label("OFFICIAL UPDATE INSTRUCTIONS", systemImage: "arrow.up.right.square")
                                    .font(StrapTypography.body(12, weight: .bold))
                                    .foregroundStyle(Color.appAccent)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("FIRMWARE CHECK")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func firmwareStage(_ number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(StrapTypography.metric(12, weight: .bold))
                .foregroundStyle(Color.appMuted)
                .frame(width: 30, height: 30)
                .background(Color.appRaised, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(StrapTypography.body(12, weight: .bold))
                    .foregroundStyle(Color.appFG)
                Text(detail)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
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

    private var advancedMaintenanceSection: some View {
        MoreSettingsCard("RESEARCH & MAINTENANCE") {
            NavigationLink {
                FirmwareImageLabView()
                    .toolbar(.visible, for: .navigationBar)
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
                    .toolbar(.visible, for: .navigationBar)
            } label: {
                MoreSettingsDetailRow(title: "RESEARCH BRIDGE", icon: "desktopcomputer",
                    subtitle: "Inspect live contact and power, export diagnostics, and test a secure PC collector.",
                    accessory: .navigation)
            }
            .buttonStyle(MoreSettingsPressStyle())
            .accessibilityIdentifier("deviceSettings.researchBridge")

            Divider().overlay(Color.appLine)
            Button {
                showClearCacheConfirmation = true
            } label: {
                MoreSettingsDetailRow(title: "CLEAR LOCAL APP CACHE", icon: "trash",
                    subtitle: "Clear cached history and recalculations on this phone. On-band data remains untouched.",
                    accessory: .action("RESET", .appHigh))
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
                if let confirmedEpoch = store.band.currentBandAlarmAcknowledgedEpoch {
                    let date = Date(timeIntervalSince1970: Double(confirmedEpoch))
                    Text("Band acknowledged alarm: \(date.formatted(date: .abbreviated, time: .shortened))")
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



/// Independently drawn, unbranded wearable artwork. No extracted app images.
/// The illustration never represents a measured sensor or connection state.
private struct DeviceBandArtwork: View {
    let appearance: DeviceBandAppearance

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 240, size.height / 270)
            guard scale > 0 else { return }
            let ox = (size.width - 240 * scale) / 2
            let oy = (size.height - 270 * scale) / 2
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * scale, y: oy + y * scale)
            }
            func ink(_ gray: Double) -> Color {
                Color(red: gray, green: gray, blue: gray)
            }
            if appearance == .mg {
                // Independent side-profile illustration of the MG-style clasp:
                // a thicker rounded side rail, inset fabric and layered metal
                // end cap, rather than the standard flat rectangular frame.
                let loop = Path { p in
                    p.move(to: pt(86, 10))
                    p.addCurve(to: pt(181, 19), control1: pt(122, 2), control2: pt(160, 7))
                    p.addCurve(to: pt(228, 132), control1: pt(216, 42), control2: pt(237, 88))
                    p.addCurve(to: pt(192, 234), control1: pt(226, 188), control2: pt(219, 216))
                    p.addCurve(to: pt(79, 260), control1: pt(163, 265), control2: pt(124, 270))
                    p.addCurve(to: pt(11, 191), control1: pt(36, 255), control2: pt(15, 222))
                    p.addCurve(to: pt(4, 71), control1: pt(-3, 146), control2: pt(-5, 98))
                    p.addCurve(to: pt(86, 10), control1: pt(18, 35), control2: pt(47, 14))
                    p.closeSubpath()
                    p.move(to: pt(79, 65))
                    p.addCurve(to: pt(48, 135), control1: pt(58, 83), control2: pt(46, 107))
                    p.addCurve(to: pt(102, 216), control1: pt(49, 183), control2: pt(69, 211))
                    p.addCurve(to: pt(174, 182), control1: pt(130, 226), control2: pt(160, 206))
                    p.addCurve(to: pt(145, 71), control1: pt(187, 148), control2: pt(167, 99))
                    p.addQuadCurve(to: pt(79, 65), control: pt(114, 46))
                    p.closeSubpath()
                }
                context.fill(loop, with: .linearGradient(
                    Gradient(stops: [.init(color: ink(0.035), location: 0),
                                     .init(color: ink(0.12), location: 0.48),
                                     .init(color: ink(0.035), location: 1)]),
                    startPoint: pt(14, 30), endPoint: pt(210, 253)),
                    style: FillStyle(eoFill: true))
                var textile = context
                textile.clip(to: loop, style: FillStyle(eoFill: true))
                var weaveA = Path()
                var weaveB = Path()
                for x in stride(from: -200, through: 280, by: 4) {
                    weaveA.move(to: pt(CGFloat(x), 0))
                    weaveA.addLine(to: pt(CGFloat(x + 110), 270))
                }
                for y in stride(from: -100, through: 390, by: 4) {
                    weaveB.move(to: pt(0, CGFloat(y)))
                    weaveB.addLine(to: pt(240, CGFloat(y - 85)))
                }
                textile.stroke(weaveA, with: .color(ink(0.27).opacity(0.32)), lineWidth: 1.0 * scale)
                textile.stroke(weaveB, with: .color(.black.opacity(0.58)), lineWidth: 1.5 * scale)

                let shell = Path { p in
                    p.move(to: pt(86, 18))
                    p.addQuadCurve(to: pt(100, 13), control: pt(89, 10))
                    p.addLine(to: pt(172, 22))
                    p.addQuadCurve(to: pt(185, 34), control: pt(179, 24))
                    p.addLine(to: pt(228, 142))
                    p.addQuadCurve(to: pt(228, 159), control: pt(233, 151))
                    p.addLine(to: pt(144, 168))
                    p.addQuadCurve(to: pt(133, 155), control: pt(137, 167))
                    p.addLine(to: pt(82, 34))
                    p.addQuadCurve(to: pt(86, 18), control: pt(77, 23))
                    p.closeSubpath()
                }
                context.fill(shell, with: .linearGradient(
                    Gradient(colors: [ink(0.84), ink(0.29), ink(0.07), ink(0.56)]),
                    startPoint: pt(90, 18), endPoint: pt(225, 170)))
                let insert = Path { p in
                    p.move(to: pt(99, 16))
                    p.addQuadCurve(to: pt(174, 27), control: pt(138, 12))
                    p.addLine(to: pt(218, 136))
                    p.addLine(to: pt(137, 134))
                    p.closeSubpath()
                }
                context.fill(insert, with: .linearGradient(
                    Gradient(colors: [ink(0.09), ink(0.035), ink(0.11)]),
                    startPoint: pt(97, 12), endPoint: pt(220, 138)))
                var insertTexture = context
                insertTexture.clip(to: insert)
                insertTexture.stroke(weaveA, with: .color(ink(0.28).opacity(0.38)), lineWidth: 1.1 * scale)
                insertTexture.stroke(weaveB, with: .color(.black.opacity(0.58)), lineWidth: 1.5 * scale)
                let endCap = Path { p in
                    p.move(to: pt(134, 132))
                    p.addLine(to: pt(219, 135))
                    p.addQuadCurve(to: pt(226, 151), control: pt(227, 143))
                    p.addLine(to: pt(143, 154))
                    p.closeSubpath()
                }
                context.fill(endCap, with: .linearGradient(
                    Gradient(stops: [.init(color: ink(0.96), location: 0),
                                     .init(color: ink(0.63), location: 0.55),
                                     .init(color: ink(0.15), location: 1)]),
                    startPoint: pt(170, 131), endPoint: pt(175, 156)))
                let sideRail = Path { p in
                    p.move(to: pt(89, 17))
                    p.addQuadCurve(to: pt(102, 24), control: pt(98, 11))
                    p.addLine(to: pt(149, 143))
                    p.addQuadCurve(to: pt(140, 160), control: pt(157, 158))
                    p.addQuadCurve(to: pt(127, 147), control: pt(131, 158))
                    p.addLine(to: pt(82, 34))
                    p.addQuadCurve(to: pt(89, 17), control: pt(76, 22))
                    p.closeSubpath()
                }
                context.fill(sideRail, with: .linearGradient(
                    Gradient(colors: [ink(0.94), ink(0.66), ink(0.26), ink(0.78)]),
                    startPoint: pt(83, 25), endPoint: pt(151, 150)))
                let sideDetail = Path { p in
                    p.move(to: pt(124, 116))
                    p.addQuadCurve(to: pt(137, 121), control: pt(129, 110))
                    p.addLine(to: pt(148, 149))
                    p.addQuadCurve(to: pt(140, 158), control: pt(151, 157))
                    p.addQuadCurve(to: pt(130, 145), control: pt(135, 155))
                    p.closeSubpath()
                }
                context.fill(sideDetail, with: .linearGradient(
                    Gradient(colors: [ink(0.38), ink(0.75), ink(0.46)]),
                    startPoint: pt(125, 118), endPoint: pt(149, 155)))
                return
            }
            let loop = Path { p in
                p.move(to: pt(87, 12))
                p.addCurve(to: pt(204, 63), control1: pt(128, 0), control2: pt(181, 17))
                p.addCurve(to: pt(221, 190), control1: pt(228, 111), control2: pt(235, 158))
                p.addCurve(to: pt(117, 260), control1: pt(203, 233), control2: pt(168, 264))
                p.addCurve(to: pt(28, 220), control1: pt(68, 263), control2: pt(42, 247))
                p.addCurve(to: pt(8, 98), control1: pt(5, 182), control2: pt(0, 134))
                p.addCurve(to: pt(87, 12), control1: pt(17, 54), control2: pt(39, 20))
                p.closeSubpath()
                p.move(to: pt(87, 65))
                p.addCurve(to: pt(49, 139), control1: pt(59, 75), control2: pt(48, 105))
                p.addCurve(to: pt(103, 212), control1: pt(48, 183), control2: pt(71, 209))
                p.addCurve(to: pt(163, 180), control1: pt(134, 218), control2: pt(156, 201))
                p.addCurve(to: pt(142, 77), control1: pt(176, 139), control2: pt(158, 103))
                p.addQuadCurve(to: pt(87, 65), control: pt(123, 54))
                p.closeSubpath()
            }
            context.fill(loop, with: .linearGradient(Gradient(colors: [ink(0.17), ink(0.038), ink(0.12)]),
                                                       startPoint: pt(8, 42), endPoint: pt(218, 235)),
                         style: FillStyle(eoFill: true))
            var fabric = context
            fabric.clip(to: loop, style: FillStyle(eoFill: true))
            // Fine woven crosshatch, clipped to the textile rather than the opening.
            var warp = Path()
            for x in stride(from: -260, through: 260, by: 4) {
                warp.move(to: pt(CGFloat(x), 0))
                warp.addLine(to: pt(CGFloat(x + 160), 270))
            }
            var weft = Path()
            for y in stride(from: -100, through: 420, by: 4) {
                weft.move(to: pt(0, CGFloat(y)))
                weft.addLine(to: pt(240, CGFloat(y - 120)))
            }
            fabric.stroke(warp, with: .color(ink(0.24).opacity(0.32)), lineWidth: 1.1 * scale)
            fabric.stroke(weft, with: .color(ink(0.01).opacity(0.65)), lineWidth: 1.4 * scale)

            // A separately modeled angled metal clasp and dark textile insert.
            let clasp = Path { p in
                p.move(to: pt(87, 23))
                p.addQuadCurve(to: pt(108, 17), control: pt(96, 13))
                p.addLine(to: pt(164, 32))
                p.addQuadCurve(to: pt(177, 46), control: pt(174, 35))
                p.addLine(to: pt(222, 153))
                p.addQuadCurve(to: pt(216, 171), control: pt(228, 166))
                p.addLine(to: pt(158, 183))
                p.addQuadCurve(to: pt(143, 171), control: pt(147, 184))
                p.addLine(to: pt(83, 41))
                p.addQuadCurve(to: pt(87, 23), control: pt(79, 28))
                p.closeSubpath()
            }
            context.fill(clasp, with: .linearGradient(Gradient(colors: [ink(0.90), ink(0.40), ink(0.12), ink(0.74)]),
                                                       startPoint: pt(89, 19), endPoint: pt(223, 183)))
            let insert = Path { p in
                p.move(to: pt(103, 23))
                p.addLine(to: pt(162, 37))
                p.addLine(to: pt(207, 150))
                p.addLine(to: pt(153, 158))
                p.closeSubpath()
            }
            context.fill(insert, with: .linearGradient(Gradient(colors: [ink(0.15), ink(0.055)]),
                                                        startPoint: pt(100, 20), endPoint: pt(210, 160)))
            var insertTexture = context
            insertTexture.clip(to: insert)
            insertTexture.stroke(warp, with: .color(ink(0.30).opacity(0.34)), lineWidth: 1.1 * scale)
            insertTexture.stroke(weft, with: .color(.black.opacity(0.55)), lineWidth: 1.4 * scale)
            let crossbar = Path { p in
                p.move(to: pt(149, 159))
                p.addLine(to: pt(214, 148))
                p.addLine(to: pt(220, 162))
                p.addLine(to: pt(158, 176))
                p.closeSubpath()
            }
            context.fill(crossbar, with: .linearGradient(Gradient(colors: [ink(0.86), ink(0.35), ink(0.17)]),
                                                         startPoint: pt(158, 148), endPoint: pt(163, 178)))
            let rail = Path { p in
                p.move(to: pt(89, 29))
                p.addLine(to: pt(151, 168))
            }
            context.stroke(rail, with: .color(ink(0.88)),
                           style: StrokeStyle(lineWidth: 5 * scale, lineCap: .round))
        }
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


/// Navigation-only UI walkthrough; no BandLink, network, package or BLE access.
/// Each step is explicitly hypothetical and advances only on a user tap.
private struct FirmwareUpdateWorkflowPreview: View {
    private enum Phase: Int, CaseIterable {
        case prepare, download, verify, transfer, restart, complete, interrupted, unknown
        var title: String {
            switch self {
            case .prepare: return "PREPARE UPDATE"
            case .download: return "DOWNLOADING FIRMWARE"
            case .verify: return "VERIFYING PACKAGE"
            case .transfer: return "UPDATING DEVICE"
            case .restart: return "RESTARTING AND RECONNECTING"
            case .complete: return "UPDATE COMPLETE"
            case .interrupted: return "UPDATE INTERRUPTED"
            case .unknown: return "INSTALLATION OUTCOME UNKNOWN"
            }
        }
        var icon: String {
            switch self {
            case .prepare: return "checklist"
            case .download: return "arrow.down.circle"
            case .verify: return "checkmark.shield"
            case .transfer: return "cpu"
            case .restart: return "arrow.triangle.2.circlepath"
            case .complete: return "checkmark.circle"
            case .interrupted, .unknown: return "exclamationmark.triangle"
            }
        }
        var detail: String {
            switch self {
            case .prepare: return "A real update requires a fresh device identity, adequate battery, durable history and an authorized compatible package."
            case .download: return "A real update downloads only the authenticated package for the exact device model and hardware."
            case .verify: return "A real update verifies trusted signatures, package integrity, compatibility and target version before writing."
            case .transfer: return "A real update reports only acknowledged transfer progress. Keep the phone and band close."
            case .restart: return "A real update must reconnect to the same device and confirm the installed version and new durable history."
            case .complete: return "Example of the success screen only. No firmware was installed and no device checks were performed."
            case .interrupted: return "A real interruption requires assessing the last confirmed state before any recovery. Do not blindly retry."
            case .unknown: return "If installation acceptance is uncertain, reconnect and establish the actual installed state. Never repeat a commit automatically."
            }
        }
        var isTerminal: Bool { self == .complete || self == .interrupted || self == .unknown }
    }

    @State private var phase: Phase = .prepare

    var body: some View {
        Screen {
            VStack(spacing: 16) {
                MoreSettingsCard("PREVIEW ONLY") {
                    Text("Interactive layout walkthrough. No download, device command, reboot or firmware installation occurs.")
                        .font(StrapTypography.body(13, weight: .semibold))
                        .foregroundStyle(Color.appWarn)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("firmwarePreview.disclaimer")
                }
                Panel {
                    VStack(spacing: 18) {
                        Image(systemName: phase.icon)
                            .font(.system(size: 48, weight: .light))
                            .foregroundStyle(Color.appAccent)
                            .accessibilityHidden(true)
                        Text("SIMULATED SCREEN")
                            .font(StrapTypography.body(11, weight: .bold))
                            .foregroundStyle(Color.appMuted)
                        Text(phase.title)
                            .font(StrapTypography.metric(22, weight: .bold))
                            .foregroundStyle(Color.appFG)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("firmwarePreview.phase")
                        if !phase.isTerminal {
                            ProgressView(value: Double(phase.rawValue + 1), total: 6)
                                .tint(Color.appAccent)
                                .accessibilityLabel("Preview steps, not transfer progress")
                            Text("Preview step \(phase.rawValue + 1) of 6")
                                .font(StrapTypography.body(12))
                                .foregroundStyle(Color.appMuted)
                        }
                        Text(phase.detail)
                            .font(StrapTypography.body(13))
                            .foregroundStyle(Color.appMuted)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                if !phase.isTerminal {
                    previewButton("NEXT PREVIEW STEP", identifier: "firmwarePreview.next") {
                        if let next = Phase(rawValue: phase.rawValue + 1) { phase = next }
                    }
                    if phase == .download || phase == .transfer {
                        previewButton("PREVIEW INTERRUPTION", identifier: "firmwarePreview.interruption") {
                            phase = .interrupted
                        }
                    }
                    if phase == .transfer || phase == .restart {
                        previewButton("PREVIEW UNKNOWN OUTCOME", identifier: "firmwarePreview.unknown") {
                            phase = .unknown
                        }
                    }
                }
                previewButton("RESTART PREVIEW", identifier: "firmwarePreview.reset") {
                    phase = .prepare
                }
            }
        }
        .navigationTitle("UPDATE PREVIEW")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func previewButton(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(StrapTypography.body(12, weight: .bold))
                .foregroundStyle(Color.appFG)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.appRaised, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
