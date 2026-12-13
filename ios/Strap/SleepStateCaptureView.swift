#if DEBUG
import SwiftUI

/// Direct presentation fixtures using the same cards and control as Home.
/// Sample strings and callbacks remain local; no session, store, lifecycle,
/// band connection, or persistence value is constructed or changed here.
struct SleepStateCaptureView: View {
    @EnvironmentObject private var store: AppStore
    @State private var scenario: Scenario = .detected
    @State private var requestedEnd = false

    var body: some View {
        if store.isPreview && StrapMotion.capturingFixture {
            Screen {
                Text("SAMPLE SLEEP PRESENTATION")
                    .font(StrapTypography.body(14, weight: .bold))
                    .accessibilityIdentifier("sleepState.title")
                    .padding(.bottom, 8)
                Text(scenario.title)
                    .font(StrapTypography.body(13, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                    .accessibilityIdentifier("sleepState.scenario")
                    .padding(.bottom, 16)

                HomeSleepStatusCard(style: scenario.style,
                                    durationText: scenario == .unavailable ? nil : "6h 42m",
                                    startText: scenario == .unavailable ? nil : "11:18 PM",
                                    isProcessing: scenario == .processing) {
                    if scenario != .edited && scenario != .unavailable {
                        HomeEndSleepButton(isEnabled: true,
                                           isProcessing: scenario == .processing,
                                           identifier: scenario.buttonIdentifier) {
                            requestedEnd = true
                        }
                    }
                }

                if requestedEnd {
                    Text("Sample End Sleep action requested. No sleep data changed.")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                        .accessibilityIdentifier("sleepState.actionRequested")
                        .padding(.bottom, 12)
                }

                Button {
                    requestedEnd = false
                    scenario = scenario.next
                } label: {
                    Text("Next sample")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sleepState.next")
                .disabled(scenario == .edited)
            }
            .navigationTitle("Sleep presentation")
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Visual fixture unavailable", systemImage: "eye.slash")
        }
    }

    private enum Scenario: Int, CaseIterable {
        case detected, pending, processing, unavailable, edited

        var next: Self { Self(rawValue: rawValue + 1) ?? self }

        var title: String {
            switch self {
            case .detected: return "Ongoing sleep · sample"
            case .pending: return "Wake confirmation pending · sample"
            case .processing: return "Processing · sample"
            case .unavailable: return "Duration unavailable · sample"
            case .edited: return "Manually edited session · sample"
            }
        }

        var style: HomeSleepStatusCardStyle {
            switch self {
            case .pending, .processing: return .pending(onsetPending: false)
            default: return .detected
            }
        }

        var buttonIdentifier: String {
            switch self {
            case .pending, .processing: return "home.sleep.pendingEndSleep"
            default: return "home.sleep.endSleep"
            }
        }
    }
}
#endif
