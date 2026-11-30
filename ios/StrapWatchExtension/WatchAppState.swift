import SwiftUI
import Combine

/// App state for watchOS app
final class WatchAppState: ObservableObject {
    static let shared = WatchAppState()
    
    @Published var isWorkoutActive = false
    @Published var showSettings = false
    @Published var showWorkoutHistory = false
    
    private init() {}
    
    func handleScenePhaseChange(_ phase: ScenePhase) {
        // Handle app lifecycle
        switch phase {
        case .active:
            break
        case .inactive:
            break
        case .background:
            break
        @unknown default:
            break
        }
    }
    
    func startWorkout() {
        isWorkoutActive = true
    }
    
    func endWorkout() {
        isWorkoutActive = false
    }
}