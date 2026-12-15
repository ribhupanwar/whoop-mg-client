import Foundation
import LocalAuthentication
import Combine

/// Opt-in Face ID / Touch ID / device passcode privacy lock (Phase 16).
/// Defaults OFF (`strap.security.biometricLockEnabled.v1 == false`) so automated
/// UI fixtures and first-time launches are never blocked unexpectedly.
///
/// Hardened against concurrent auth prompts, stale completion after background
/// re-lock (`lockGeneration`), app-switcher snapshot exposure (`isPrivacyObscured`),
/// and underlying VoiceOver / hit-testing access when locked.
@MainActor
final class AppBiometricLock: ObservableObject {
    static let shared = AppBiometricLock()
    private static let enabledKey = "strap.security.biometricLockEnabled.v1"

    enum AppVisibility {
        case active, inactive, background
    }

    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            lockGeneration &+= 1
            isAuthenticating = false
            if !isEnabled {
                isUnlocked = true
                isPrivacyObscured = false
                lastError = nil
            }
        }
    }
    @Published private(set) var isUnlocked: Bool
    @Published private(set) var isPrivacyObscured: Bool = false
    @Published private(set) var isAuthenticating: Bool = false
    @Published private(set) var lastError: String?

    var shouldShieldContent: Bool {
        isEnabled && (!isUnlocked || isPrivacyObscured)
    }

    private let defaults: UserDefaults
    private var lockGeneration: UInt64 = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let enabled = defaults.bool(forKey: Self.enabledKey)
        self.isEnabled = enabled
        self.isUnlocked = !enabled
    }

    func lockIfEnabled() {
        lockGeneration &+= 1
        isAuthenticating = false
        guard isEnabled else {
            isUnlocked = true
            isPrivacyObscured = false
            return
        }
        isUnlocked = false
        isPrivacyObscured = true
    }

    func handleSceneTransition(to visibility: AppVisibility) {
        switch visibility {
        case .inactive:
            if isEnabled { isPrivacyObscured = true }
        case .background:
            lockIfEnabled()
        case .active:
            isPrivacyObscured = isEnabled && !isUnlocked
        }
    }

    func unlockWithDeviceAuth(evaluator: ((UInt64) async -> Bool)? = nil) async {
        guard isEnabled else {
            isUnlocked = true
            isPrivacyObscured = false
            return
        }
        guard !isAuthenticating else { return }
        isAuthenticating = true
        let attemptGeneration = lockGeneration
        defer {
            // A background relock can invalidate this attempt and start a new one.
            // Only the current generation owns the in-flight state.
            if attemptGeneration == lockGeneration { isAuthenticating = false }
        }

        if let evaluator {
            let ok = await evaluator(attemptGeneration)
            applyAuthenticationOutcome(ok: ok, errorMessage: nil, attemptGeneration: attemptGeneration)
            return
        }

        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            guard attemptGeneration == lockGeneration else { return }
            lastError = authError?.localizedDescription ?? "Device authentication is unavailable."
            return
        }
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock your private STRAP biometric archive"
            )
            applyAuthenticationOutcome(ok: ok, errorMessage: nil, attemptGeneration: attemptGeneration)
        } catch {
            applyAuthenticationOutcome(ok: false, errorMessage: error.localizedDescription, attemptGeneration: attemptGeneration)
        }
    }

    func applyAuthenticationOutcome(ok: Bool, errorMessage: String?, attemptGeneration: UInt64) {
        guard isEnabled, attemptGeneration == lockGeneration else { return }
        if ok {
            lastError = nil
            isUnlocked = true
            isPrivacyObscured = false
        } else if let errorMessage {
            lastError = errorMessage
        }
    }
}
