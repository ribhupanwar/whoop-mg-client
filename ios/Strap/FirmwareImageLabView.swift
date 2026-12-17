import SwiftUI
import UniformTypeIdentifiers

/// Read-only laboratory. No actual firmware write is available.
struct FirmwareImageLabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var picking = false
    @State private var loading = false
    @State private var image: FirmwareImageInspection?
    @State private var error: String?
    @State private var expectedChecksum = ""
    @State private var simulationResult: String?

    private enum Scenario: String, CaseIterable {
        case complete = "Complete with reconnect"
        case interrupted = "Interrupt staging"
        case lostReply = "Lose the commit reply"
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 20) {
                MoreSettingsCard("DEVICE INFORMATION") {
                    VStack(alignment: .leading, spacing: 12) {
                        informationRow("Firmware", value: store.band.firmwareRevision ?? "Unavailable")
                        Divider().overlay(Color.appLine)
                        informationRow("Model", value: store.band.modelNumber ?? "Unavailable")
                        Divider().overlay(Color.appLine)
                        informationRow("Battery", value: store.band.batteryPercent.map { "\($0)%" } ?? "Unavailable")
                    }
                    Hint("These values may be cached. No online update or compatibility check is performed.")
                }
                MoreSettingsCard("SYNC RECOVERY EVIDENCE") {
                    if let incident = store.band.lastHistoryOffloadIncident {
                        VStack(alignment: .leading, spacing: 10) {
                            informationRow("Observed", value: incident.observedAt.formatted(date: .abbreviated, time: .shortened))
                            informationRow("Firmware at failure", value: incident.firmware ?? "Unavailable")
                            Text(incident.diagnosis)
                                .font(StrapTypography.body(13, weight: .semibold))
                                .foregroundStyle(Color.appWarn)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(incident.evidence)
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Hint("Last recorded incident for this paired device; not proof of a firmware defect. A subsequent successful sync does not erase this diagnostic receipt.")
                        }
                    } else {
                        Hint("No retained history startup failure for this paired device.")
                    }
                    Hint("STRAP uses its existing bounded sync recovery before considering firmware. Installation remains disabled until trusted firmware, hardware compatibility and physical recovery tests are verified.")
                }
                MoreSettingsCard("FIRMWARE UTILIZATION MATRIX") {
                    if let summary = store.band.featureProviderSnapshot?.firmwareTelemetrySummary() {
                        VStack(alignment: .leading, spacing: 10) {
                            informationRow("Motion source", value: summary.motionSource.provenance.rawValue)
                            informationRow("R21 vs R22 Tag-6", value: "\(summary.motionSource.r21Seconds)s / \(summary.motionSource.r22Tag6Seconds)s")
                            informationRow("R22 Tag-5/R26 dedup", value: "\(summary.motionSource.r22Tag5DuplicateSuppressedCount) suppressed")
                            informationRow("Step provenance", value: "EDMP \(summary.telemetry.steps.hardwareEDMPSeconds)s · SW-MLP \(summary.telemetry.steps.softwareMLPOverrideSeconds)s")
                            informationRow("Optical quality inner[32]", value: summary.telemetry.optical.medianOpticalQualityRaw.map { String(format: "%.0f", $0) } ?? "Unavailable")
                            informationRow("PPG harmonic inner[97]", value: summary.telemetry.optical.medianSpectralPeakCPM.map { String(format: "%.1f cpm", $0) } ?? "Absent")
                            informationRow("5s orient shifts (0xb2574)", value: "\(summary.telemetry.orientation.orientationChange5sCount)")
                            informationRow("Shadow vitals", value: "Resp \(summary.shadowVitals.respiratoryEligibleSeconds)s · SpO₂ \(summary.shadowVitals.spo2CandidateReadings)c")
                            if let cont = store.band.continuousActivityReport {
                                informationRow("Auto workouts", value: "\(cont.continuousSessions.count) live · \(store.band.persistedContinuousWorkouts.count) saved (\(cont.continuousSessions.first?.sport.rawValue ?? "none"))")
                                if let gym = cont.gymSummary, !gym.sets.isEmpty {
                                    informationRow("Shadow gym sets", value: "\(gym.sets.count) live · \(store.band.persistedShadowGymSets.count) saved · \(gym.totalReps) reps (\(gym.sets.first?.exercise.rawValue ?? "unknown"))")
                                }
                            }
                            if store.band.hasMoreContinuousWorkouts {
                                Button("Load older continuous workouts") {
                                    store.band.loadOlderContinuousWorkoutsPage(limit: 64)
                                }
                                .font(StrapTypography.body(12, weight: .semibold))
                                .foregroundStyle(Color.appAccent)
                            }
                        }
                    } else {
                        Hint("Sync history to inspect live R18/R21/R22 decoder utilization.")
                    }
                    Hint("R22 v8 is gated via enable_r22_v8_packets; only tags 1..6 and 9 emit wire bodies in 50.41.1.0 while tag 8 stays opaque. Thermal and SpO₂ candidates remain shadow-only.")
                }
                MoreSettingsCard("LOCAL IMAGE INSPECTION") {
                    Hint("Experimental read-only laboratory. Incorrect firmware can permanently damage a device. This screen cannot write to the band.")
                    Button {
                        picking = true
                    } label: {
                        MoreSettingsDetailRow(title: "CHOOSE LOCAL IMAGE",
                            subtitle: "Select a firmware file for local inspection.",
                            titleColor: .appAccent, accessory: loading ? .progress : .action("CHOOSE", .appAccent))
                    }
                    .buttonStyle(MoreSettingsPressStyle())
                    .disabled(loading)
                    .accessibilityIdentifier("firmwareLab.chooseImage")
                    if let image {
                        Divider().overlay(Color.appLine)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(image.name)
                                .font(StrapTypography.body(14, weight: .bold))
                                .foregroundStyle(Color.appFG)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(image.byteCount) bytes · \(image.chunkCount) planned chunks")
                                .font(StrapTypography.body(11.5))
                                .foregroundStyle(Color.appMuted)
                            Text("SHA-256")
                                .font(StrapTypography.body(11, weight: .bold))
                                .foregroundStyle(Color.appMuted)
                            Text(image.sha256)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(Color.appFG)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            TextField("Expected SHA-256", text: $expectedChecksum)
                                .keyboardType(.asciiCapable)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("firmwareLab.expectedChecksum")
                            if !expectedChecksum.isEmpty {
                                Hint(checksumDescription(image.compareSHA256(expectedChecksum)))
                            }
                            Hint(containerDescription(image.container))
                            Hint("Publisher signature and hardware compatibility are unverified.")
                        }
                        .padding(.vertical, 12)
                        Divider().overlay(Color.appLine)
                        Menu {
                            ForEach(Scenario.allCases, id: \.self) { scenario in
                                Button(scenario.rawValue) { simulate(image, scenario: scenario) }
                            }
                        } label: {
                            MoreSettingsDetailRow(title: "RUN LOCAL SIMULATION",
                                subtitle: "Simulate staging locally. No data is written to the band.",
                                titleColor: .appAccent, accessory: .action("RUN", .appAccent))
                        }
                        .buttonStyle(MoreSettingsPressStyle())
                    }
                    if let error {
                        Text(error)
                            .font(StrapTypography.body(11.5))
                            .foregroundStyle(Color.appWarn)
                            .padding(.top, 8)
                    }
                    if let simulationResult {
                        Text(simulationResult)
                            .font(StrapTypography.body(11.5))
                            .foregroundStyle(Color.appMuted)
                            .padding(.top, 8)
                    }
                }
                MoreSettingsCard("HARDWARE INSTALLATION") {
                    MoreSettingsDetailRow(title: "INSTALL FIRMWARE",
                        subtitle: "No firmware bytes or commands are sent. Trusted signed firmware, model compatibility, independent transport validation and spare-device testing are required.",
                        titleColor: .appMuted, accessory: .restricted("DISABLED"))
                }
            }
        }
        .navigationTitle("FIRMWARE LAB")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            image = nil
            expectedChecksum = ""
            simulationResult = nil
            error = nil
            switch result {
            case .failure(let failure):
                error = failure.localizedDescription
            case .success(let urls):
                guard let url = urls.first else { return }
                loading = true
                Task { @MainActor in
                    do {
                        image = try await Task.detached(priority: .utility) {
                            try FirmwareImageInspection.inspect(url)
                        }.value
                    } catch let failure {
                        error = failure.localizedDescription
                    }
                    loading = false
                }
            }
        }
    }

    private func informationRow(_ title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title.uppercased())
                .font(StrapTypography.body(12, weight: .medium))
                .foregroundStyle(Color.appMuted)
            Spacer(minLength: 8)
            Text(value)
                .font(StrapTypography.body(12, weight: .semibold))
                .foregroundStyle(Color.appFG)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func checksumDescription(_ result: FirmwareImageInspection.ChecksumMatch) -> String {
        switch result {
        case .invalid: return "Enter a SHA-256 digest with 64 hexadecimal characters."
        case .different: return "The file fingerprint differs from the expected digest."
        case .matching: return "The file fingerprint matches the expected digest."
        }
    }

    private func containerDescription(_ result: FirmwareImageInspection.ContainerCheck) -> String {
        switch result {
        case .unrecognized: return "The documented Gen5 container layout was not recognized."
        case .checksumMismatch: return "At least one Gen5 container CRC-32 check failed."
        case .checksumsMatch(let imageType): return "Gen5 container type \(imageType). Header and payload CRC-32 match."
        }
    }

    private func simulate(_ image: FirmwareImageInspection, scenario: Scenario) {
        var run = FirmwareDryRun(image: image)
        guard run.start(simulatedBattery: 100, simulatedReady: true) else { return }
        if scenario == .interrupted {
            run.cancel()
            let lateChunk = run.acknowledgeChunk(offset: 0, count: min(image.byteCount,
                FirmwareImageInspection.plannedChunkBytes), accepted: true)
            simulationResult = run.phase == .failed && !lateChunk
                ? "Simulated staging stopped. A late acknowledgement was ignored."
                : "Local simulation failed."
            return
        }
        while run.acknowledgedBytes < image.byteCount {
            let offset = run.acknowledgedBytes
            let count = min(FirmwareImageInspection.plannedChunkBytes, image.byteCount - offset)
            guard run.acknowledgeChunk(offset: offset, count: count, accepted: true) else {
                simulationResult = "Local simulation failed."
                return
            }
        }
        run.verify(simulatedAcceptance: true)
        run.commit(confirmed: true, reply: scenario == .lostReply ? .unknown : .accepted)
        if scenario == .lostReply {
            simulationResult = run.phase == .commitUnknown
                ? "Simulated commit outcome is unknown. A fresh firmware read and durable history transfer are required."
                : "Local simulation failed."
            return
        }
        let verified = run.verifyAfterRestart(expectedFirmware: "simulated-target",
            observedFirmware: "simulated-target", sameBand: true, authenticatedLink: true, newDurableHistoryRecords: 1)
        simulationResult = verified
            ? "Simulated firmware read, Bluetooth reconnection and durable history transfer passed."
            : "Local simulation failed."
    }
}
