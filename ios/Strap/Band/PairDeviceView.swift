import SwiftUI
import UIKit

struct PairDeviceView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var selectedBand: DiscoveredBand?
    @State private var startedScan = false

    private var band: BandLink { store.band }
    private var connection: BandConnectionPresentation { band.connectionPresentation }

    private var selectedBandIsReady: Bool {
        guard let selectedBand else { return false }
        return band.preferredBandID == selectedBand.id && connection.isReady
    }

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: AppLayout.cardSpacing) {
                    if selectedBandIsReady, let selectedBand {
                        confirmedBand(selectedBand)
                    } else if let selectedBand, band.pendingPairID == selectedBand.id {
                        connecting(to: selectedBand)
                    } else {
                        instructions
                        scanner
                    }
                }
                .padding(.top, AppLayout.cardSpacing)
            }
            .navigationTitle("Connect a band")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(selectedBandIsReady ? "Done" : "Cancel") { dismiss() }
                }
            }
            .onDisappear {
                if startedScan && band.isBandPickerActive { band.stopPairingScan() }
            }
        }
    }

    private var instructions: some View {
        BandDevicePanel {
            Image(systemName: "hand.tap")
                .font(.title)
                .foregroundStyle(Color.appAccent)
                .accessibilityHidden(true)
            Text("Get your band ready")
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text("Take your band off your wrist and wait for the green sensor lights to turn off. Tap the top firmly until the side light flashes blue.")
                .font(.body)
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var scanner: some View {
        BandDevicePanel {
            SectionTitle("Nearby bands")
            if band.bluetoothAvailability == .available {
                if band.discoveredBands.isEmpty {
                    if band.isFindingBands {
                        BandConnectionIndicator(connection: .scanning)
                    } else {
                        Text(startedScan ? "No nearby bands found. Check the blue light and search again."
                             : "Search for your WHOOP 5.0 or MG once its blue light is flashing.")
                            .font(.body)
                            .foregroundStyle(Color.appMuted)
                    }
                } else {
                    ForEach(band.discoveredBands) { candidate in
                        Button {
                            selectedBand = candidate
                            StrapFeedback.selection()
                            band.connect(to: candidate)
                        } label: {
                            candidateRow(candidate)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if startedScan, let failure = band.pairingFailure {
                    Label(failure, systemImage: "exclamationmark.circle")
                        .foregroundStyle(Color.appHigh)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    selectedBand = nil
                    startedScan = true
                    band.startPairingScan()
                } label: {
                    Label(band.isFindingBands ? "Searching" : "Search nearby", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, minHeight: AppLayout.actionMinHeight)
                }
                .buttonStyle(.borderedProminent)
                .disabled(band.isFindingBands)
                .accessibilityIdentifier("pairDevice.scan")
            } else {
                BandConnectionIndicator(connection: connection)
                if let detail = connection.detail {
                    Text(detail)
                        .font(.body)
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if band.bluetoothAvailability == .permissionDenied,
                   let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") { openURL(settings) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
        }
    }

    private func candidateRow(_ candidate: DiscoveredBand) -> some View {
        HStack(spacing: 12) {
            Image(systemName: StrapIcon.Device.bandSensor)
                .foregroundStyle(Color.appAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.name).font(.body.weight(.semibold)).foregroundStyle(Color.appFG)
                Text(candidate.id == band.preferredBandID ? "Saved band" : "Nearby band")
                    .font(.footnote)
                    .foregroundStyle(Color.appMuted)
                if (-127...0).contains(candidate.rssi) {
                    Text("Signal \(candidate.rssi) dBm")
                        .font(.footnote)
                        .foregroundStyle(Color.appMuted)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.appMuted)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, AppLayout.cardInset)
        .frame(minHeight: AppLayout.actionMinHeight)
        .background(Color.appRaised, in: RoundedRectangle(cornerRadius: AppLayout.controlRadius))
        .contentShape(Rectangle())
        .accessibilityHint("Connects STRAP to this band")
    }

    private func connecting(to selectedBand: DiscoveredBand) -> some View {
        BandDevicePanel {
            Text(selectedBand.name)
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            BandConnectionIndicator(connection: connection)
                .accessibilityIdentifier("pairDevice.connectionStatus")
            if let detail = connection.detail {
                Text(detail)
                    .font(.body)
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if band.isBonded && band.isConnected {
                Label("Band reported a Bluetooth bond", systemImage: "lock.shield")
                    .font(.footnote)
                    .foregroundStyle(Color.appMuted)
            }
            if connection.inProgress && !reduceMotion {
                ProgressView()
                    .tint(Color.appAccent)
                    .accessibilityHidden(true)
            }
        }
    }

    private func confirmedBand(_ selectedBand: DiscoveredBand) -> some View {
        BandDevicePanel {
            Label("Band connected", systemImage: "checkmark.circle.fill")
                .font(.title2.weight(.bold))
                .foregroundStyle(Color.appGood)
                .accessibilityAddTraits(.isHeader)
            Text(selectedBand.name)
                .font(.headline)
            Text(connection == .synchronizing
                 ? "STRAP is syncing history from your band."
                 : "You can see this band’s battery and sync status in Device Settings.")
                .font(.body)
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
            Button { dismiss() } label: {
                Text("Done").frame(maxWidth: .infinity, minHeight: AppLayout.actionMinHeight)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("pairDevice.done")
        }
    }
}

struct BandWelcomeView: View {
    let beginPairing: () -> Void
    let continueWithoutBand: () -> Void

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: AppLayout.cardSpacing) {
                Image(systemName: "waveform.path")
                    .font(.largeTitle.weight(.semibold))
                    .foregroundStyle(Color.appAccent)
                    .accessibilityHidden(true)
                Text("Welcome to STRAP")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Connect your WHOOP 5.0 or MG to see your sleep, recovery, activity and band history. STRAP stores band history on this iPhone.")
                    .font(.body)
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)

                Button(action: beginPairing) {
                    Label("Connect your band", systemImage: "link")
                        .frame(maxWidth: .infinity, minHeight: AppLayout.actionMinHeight)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("welcome.pair")

                Button(action: continueWithoutBand) {
                    Text("Continue without a band")
                        .frame(maxWidth: .infinity, minHeight: AppLayout.actionMinHeight)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("welcome.continue")
            }
            .padding(.vertical, 32)
        }
    }
}
