#if DEBUG
import SwiftUI

/// Only reachable with both design preview and visual-capture mode. These are
/// direct presentation values; this view never seeds or mutates BandLink/store.
struct DeviceGlyphCaptureView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        if store.isPreview && StrapMotion.capturingFixture {
            Screen {
                Text("SAMPLE DEVICE PRESENTATION")
                    .font(StrapTypography.body(14, weight: .bold))
                    .accessibilityIdentifier("deviceGlyphs.title")
                    .padding(.bottom, 12)

                Panel {
                    CardHead(title: "Battery icons · sample")
                    ForEach(Self.batteryCases) { sample in
                        HStack(spacing: 12) {
                            Text(sample.label)
                                .font(StrapTypography.body(13))
                            Spacer(minLength: 8)
                            Text(sample.reading.compactText)
                                .font(StrapTypography.metric(13, weight: .semibold))
                                .accessibilityIdentifier("deviceGlyphs.battery." + sample.id + ".value")
                            BandBatteryGlyph(battery: sample.reading, charging: sample.charging)
                        }
                        .frame(minHeight: 36)
                    }
                }

                Panel {
                    CardHead(title: "Connection states · sample")
                    ForEach(Self.connectionCases, id: \.id) { sample in
                        BandConnectionIndicator(connection: sample.value)
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                            .accessibilityIdentifier("deviceGlyphs.connection." + sample.id)
                    }
                }

                Panel {
                    CardHead(title: "Refresh sequence · sample")
                    HStack(spacing: 24) {
                        refreshSample("Letter", id: "letter", progress: 0.31, active: false)
                        refreshSample("Pull", id: "pull", progress: 0.65, active: false)
                        refreshSample("Syncing", id: "sync", progress: 0, active: true)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Device presentation")
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Visual fixture unavailable", systemImage: "eye.slash")
        }
    }

    private func refreshSample(_ title: String, id: String, progress: Double, active: Bool) -> some View {
        VStack(spacing: 8) {
            HomeRefreshGlyph(reveal: HomeRefreshReveal(active: active, pullProgress: progress))
            Text(title)
                .font(StrapTypography.body(12))
                .accessibilityIdentifier("deviceGlyphs.refresh." + id)
        }
    }

    struct BatteryCase: Identifiable {
        let id: String
        let label: String
        let reading: BandBatteryPresentation
        let charging: Bool
    }

    static let batteryCases: [BatteryCase] = {
        let clock = Date(timeIntervalSince1970: 1_700_000_000)
        let values: [(String, String, Int?, Bool, Bool)] = [
            ("full", "Full", 100, true, false),
            ("normal", "Normal", 65, true, false),
            ("low", "Low", 15, true, false),
            ("critical", "Critical", 6, true, false),
            ("zero", "Reported zero", 0, true, false),
            ("charging", "Charging", 37, true, true),
            ("stale", "Last reading", 15, false, false),
            ("missing", "Unavailable", nil, false, false)
        ]
        return values.map { id, label, percent, current, charging in
            BatteryCase(id: id, label: label,
                        reading: BandBatteryPresentation(
                            percent: percent, currentLinkObservedAt: current ? clock : nil,
                            cachedObservedAt: current ? nil : clock, connected: current, now: clock
                        ), charging: charging)
        }
    }()

    static let connectionCases: [(id: String, value: BandConnectionPresentation)] = [
        ("searching", .scanning), ("connecting", .connecting),
        ("authenticating", .authenticating), ("ready", .ready),
        ("syncing", .synchronizing), ("reconnecting", .reconnecting),
        ("disconnected", .disconnected), ("permission", .permissionDenied)
    ]
}
#endif
