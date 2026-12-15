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
                // Keep the privacy cover out of RootView's layout negotiation.
                RootView()
                    .opacity(biometricLock.shouldShieldContent ? 0 : 1)
                    .allowsHitTesting(!biometricLock.shouldShieldContent)
                    .disabled(biometricLock.shouldShieldContent)
                    .accessibilityHidden(biometricLock.shouldShieldContent)
                    .task {
                        WatchRunLink.shared.activate()
                        if biometricLock.isEnabled && !biometricLock.isUnlocked {
                            await biometricLock.unlockWithDeviceAuth()
                        }
                    }
                    .onChange(of: scenePhase) { _, phase in
                        switch phase {
                        case .active:
                            WatchRunLink.shared.flush()
                            biometricLock.handleSceneTransition(to: .active)
                            if biometricLock.isEnabled && !biometricLock.isUnlocked {
                                Task { await biometricLock.unlockWithDeviceAuth() }
                            }
                        case .inactive:
                            biometricLock.handleSceneTransition(to: .inactive)
                        case .background:
                            biometricLock.handleSceneTransition(to: .background)
                        @unknown default:
                            break
                        }
                    }
                    .overlay {
                        if biometricLock.shouldShieldContent {
                            VStack(spacing: 16) {
                                Image(systemName: "lock.shield.fill")
                                    .font(.system(size: 42))
                                    .foregroundStyle(Color.appAccent)
                                Text("STRAP Locked")
                                    .font(StrapTypography.body(18, weight: .bold))
                                    .foregroundStyle(Color.appFG)
                                if let err = biometricLock.lastError {
                                    Text(err)
                                        .font(StrapTypography.body(12))
                                        .foregroundStyle(Color.appMuted)
                                        .multilineTextAlignment(.center)
                                }
                                if !biometricLock.isUnlocked {
                                    Button("Unlock with Face ID / Passcode") {
                                        Task { await biometricLock.unlockWithDeviceAuth() }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(Color.appAccent)
                                    .disabled(biometricLock.isAuthenticating)
                                }
                            }
                            .padding(32)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.appBG.ignoresSafeArea())
                            .background(Color.black.ignoresSafeArea())
                            .accessibilityAddTraits(.isModal)
                            .accessibilityIdentifier("securityLock.overlay")
                        }
                    }
            }
        }
    }
}
