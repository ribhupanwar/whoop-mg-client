import Foundation
import LocalAuthentication
import Combine

/// Opt-in Face ID / Touch ID / device passcode privacy lock (Phase 16).
/// Defaults OFF (`strap.security.biometricLockEnabled.v1 == false`) so automated
/// UI fixtures and first-time launches are never blocked unexpectedly.
@MainActor
final class AppBiometricLock: ObservableObject {
    static let shared = AppBiometricLock()
    private static let enabledKey = "strap.security.biometricLockEnabled.v1"

    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { isUnlocked = true }
        }
    }
    @Published private(set) var isUnlocked: Bool
    @Published private(set) var lastError: String?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let enabled = defaults.bool(forKey: Self.enabledKey)
        self.isEnabled = enabled
        self.isUnlocked = !enabled
    }

    func lockIfEnabled() {
        guard isEnabled else {
            isUnlocked = true
            return
        }
        isUnlocked = false
    }

    func unlockWithDeviceAuth() async {
        guard isEnabled else {
            isUnlocked = true
            return
        }
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            lastError = authError?.localizedDescription ?? "Device authentication is unavailable."
            return
        }
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock your private STRAP biometric archive"
            )
            if ok {
                lastError = nil
                isUnlocked = true
            }
        } catch {
            lastError = error.localizedDescription
        }
    }
}
