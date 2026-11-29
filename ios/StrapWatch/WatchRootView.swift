import SwiftUI
import WatchKit

/// Research-only app root; the production companion uses StrapWatchApp.
struct WatchRootView: View {
    @StateObject private var recorder = WatchRunningRecorder.shared

    var body: some View {
        Group {
            if recorder.phase == .recording || recorder.phase == .paused || recorder.phase == .preparing || recorder.phase == .saving {
                WatchRunningView()
            } else {
                VStack(spacing: 8) {
                    Text("Recorder Research")
                        .font(.headline)
                    Button("Start Running") { recorder.start() }
                    Text(recorder.status)
                        .font(.caption2)
                }
            }
        }
    }
}
