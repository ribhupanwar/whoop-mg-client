import SwiftUI
import UIKit

final class StrapAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundSyncScheduler.shared.registerIfNeeded()
        return true
    }
}

/// Strap — original clean-room UI for a personal band client.
/// CoreBluetooth capture and live heart rate are wired through `BandLink`.
@main
struct StrapApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(StrapAppDelegate.self) private var appDelegate
    private let restoreIssue: String?
    init() {
        LaunchMemoryTrace.shared.record(.appInitBegan)
        do {
            let fm = FileManager.default
            guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                  let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw CocoaError(.fileNoSuchFile)
            }
            try StrapBackup.activatePending(support: support, documents: documents)
            restoreIssue = nil
            LaunchMemoryTrace.shared.record(.restoreCheckSucceeded)
        } catch {
            restoreIssue = error.localizedDescription
            LaunchMemoryTrace.shared.record(.restoreCheckFailed)
        }
        _ = PrivateTypography.activeNames
        StrapTypography.configureUIKitAppearance()
        LaunchMemoryTrace.shared.record(.appInitFinished)
    }

    var body: some Scene {
        WindowGroup {
            if let restoreIssue {
                VStack(spacing: 16) {
                    Text("Restore paused").font(.title)
                    Text(restoreIssue)
                    Text("Original records are preserved. Restart STRAP to retry before live data writers start.")
                }.padding()
            } else {
                RootView()
                    .task { WatchRunLink.shared.activate() }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { WatchRunLink.shared.flush() }
                    }
            }
        }
    }
}
