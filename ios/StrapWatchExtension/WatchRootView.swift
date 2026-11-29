import SwiftUI

/// Root of the standalone watch app. Keep the recorder alive when returning
/// from the workout screen, including after watchOS scene restoration.
struct WatchRootView: View {
    @StateObject private var recorder = WatchRunningRecorder.shared

    private var hasActiveWorkout: Bool {
        switch recorder.phase {
        case .recording, .paused, .preparing, .saving:
            return true
        default:
            return false
        }
    }

    var body: some View {
        Group {
            if hasActiveWorkout {
                WatchRunningView()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "figure.run")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundStyle(.cyan)
                    Text("STRAP")
                        .font(.headline)
                    Text(recorder.status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Button("Start Run") {
                        recorder.start()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .accessibilityIdentifier("watch.running.start")
                }
                .padding()
            }
        }
    }
}
