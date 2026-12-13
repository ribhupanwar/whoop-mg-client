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
    @StateObject private var biometricLock = AppBiometricLock.shared
    private let restoreIssue: String?
    init() {
        do {
            let fm = FileManager.default
            guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                  let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw CocoaError(.fileNoSuchFile)
            }
            try StrapBackup.activatePending(support: support, documents: documents)
            restoreIssue = nil
        } catch { restoreIssue = error.localizedDescription }
        _ = PrivateTypography.activeNames
        StrapTypography.configureUIKitAppearance()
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
                ZStack {
                    RootView()
                        .task {
                            WatchRunLink.shared.activate()
                            if biometricLock.isEnabled && !biometricLock.isUnlocked {
                                await biometricLock.unlockWithDeviceAuth()
                            }
                        }
                        .onChange(of: scenePhase) { _, phase in
                            if phase == .active {
                                WatchRunLink.shared.flush()
                                if biometricLock.isEnabled && !biometricLock.isUnlocked {
                                    Task { await biometricLock.unlockWithDeviceAuth() }
                                }
                            } else if phase == .background {
                                biometricLock.lockIfEnabled()
                            }
                        }
                    if biometricLock.isEnabled && !biometricLock.isUnlocked {
                        VStack(spacing: 16) {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 42))
                                .foregroundStyle(Color.appAccent)
                            Text("STRAP Locked")
                                .font(StrapTypography.section(18, weight: .bold))
                                .foregroundStyle(Color.appFG)
                            if let err = biometricLock.lastError {
                                Text(err)
                                    .font(StrapTypography.body(12))
                                    .foregroundStyle(Color.appMuted)
                                    .multilineTextAlignment(.center)
                            }
                            Button("Unlock with Face ID / Passcode") {
                                Task { await biometricLock.unlockWithDeviceAuth() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.appAccent)
                        }
                        .padding(32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.appBG.ignoresSafeArea())
                    }
                }
            }
        }
    }
}
