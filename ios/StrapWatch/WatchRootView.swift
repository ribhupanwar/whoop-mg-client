import SwiftUI
import WatchKit

struct WatchRootView: View {
    @StateObject private var appState = WatchAppState.shared
    @Environment(\.scenePhase) private var scenePhase
    
    var body: some View {
        Group {
            if appState.isWorkoutActive {
                WatchRunningView()
            } else {
                WatchDashboardView()
            }
        }
        .environmentObject(appState)
        .onChange(of: scenePhase) { _, newPhase in
            appState.handleScenePhaseChange(newPhase)
        }
    }
}