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
    private let restoreNeedsReview: Bool
    init() {
        LaunchMemoryTrace.shared.record(.appInitBegan)
        do {
            let fm = FileManager.default
            guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                  let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw CocoaError(.fileNoSuchFile)
            }
            let proofStartup = try CaptureWriter.beginPriorCaptureReadStartupRestore()
            do {
                try StrapBackup.activatePending(support: support, documents: documents, startupRestoreToken: proofStartup)
            } catch {
                CaptureWriter.finishPriorCaptureReadStartupRestore(proofStartup, captureRoot: nil)
                throw error
            }
            // Lightweight, read-only bootstrap after successful restore and
            // before constructing RootView/BandLink. Missing root is a HOLD.
            CaptureWriter.finishPriorCaptureReadStartupRestore(proofStartup,
                captureRoot: documents.appendingPathComponent("captures", isDirectory: true))
            restoreIssue = nil
            restoreNeedsReview = false
            LaunchMemoryTrace.shared.record(.restoreCheckSucceeded)
        } catch {
            restoreIssue = error.localizedDescription
            restoreNeedsReview = error is StrapBackup.RestoreHold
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
                    if restoreNeedsReview {
                        Text("Keep the existing app and staged archive. Live data writers remain paused until recovery is verified.")
                    } else {
                        Text("Original records are preserved. Restart STRAP to retry before live data writers start.")
                    }
                }.padding()
            } else {
                RootView()
                    .task {
                        WatchRunLink.shared.onStravaReceiptReceived = { receipt, legacy in
                            Task { @MainActor in
                                StravaDirectSyncManager.shared.receiveExternalReceipt(receipt, legacyRunID: legacy)
                            }
                        }
                        WatchRunLink.shared.activate()
                        await StravaDirectSyncManager.shared.handleAppBecameActive()
                        let biometricLock = AppBiometricLock.shared
                        if biometricLock.isEnabled && !biometricLock.isUnlocked {
                            await biometricLock.unlockWithDeviceAuth()
                        }
                    }
                    .onChange(of: scenePhase) { _, phase in
                        let biometricLock = AppBiometricLock.shared
                        if phase == .active {
                            WatchRunLink.shared.flush()
                            Task { @MainActor in
                                await StravaDirectSyncManager.shared.handleAppBecameActive()
                            }
                        }
                        guard biometricLock.isEnabled else { return }
                        switch phase {
                        case .active:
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
            }
        }
    }
}
