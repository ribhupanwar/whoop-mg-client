import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Durable, app-scoped coordinator that owns manual/portable backup task
/// execution outside ephemeral SwiftUI view state.
///
/// Survives view dismissal, navigation changes, and sheet closes. Persists
/// checkpoint state (`strap.backup.coordinator.state.v1`) so an interrupted
/// run caused by iOS termination/suspension surfaces an actionable recovery
/// message on relaunch rather than silently disappearing.
///
/// Note: `UIApplication.beginBackgroundTask` only requests a short grace
/// window from iOS; it does NOT guarantee unlimited background execution.
@MainActor
final class PortableBackupCoordinator: ObservableObject {
    static let shared = PortableBackupCoordinator()
    static let stateDefaultsKey = "strap.backup.coordinator.state.v1"

    /// Thread-safe active-job indicator so background maintenance (e.g.
    /// `SleepRecoveryVault.compactLegacyFiles`) never races with a manual or
    /// portable backup/restore operation without hopping to `@MainActor`.
    nonisolated private static let activeLock = NSLock()
    nonisolated(unsafe) private static var _isAnyJobRunning = false
    nonisolated static var isAnyJobRunning: Bool {
        activeLock.lock()
        defer { activeLock.unlock() }
        return _isAnyJobRunning
    }
    nonisolated private static func setAnyJobRunning(_ value: Bool) {
        activeLock.lock()
        _isAnyJobRunning = value
        activeLock.unlock()
    }

    enum Phase: String, Codable, Equatable {
        case idle
        case preparing
        case archiving
        case verifying
        case exporting
        case completed
        case paused
        case failed

        var isInFlight: Bool {
            switch self {
            case .preparing, .archiving, .verifying, .exporting: return true
            case .idle, .completed, .paused, .failed: return false
            }
        }
    }

    struct PersistedState: Codable, Equatable {
        var jobID: UUID?
        var phase: Phase
        var message: String
        var bytesProcessed: Int64
        var totalBytes: Int64?
        var updatedAt: Date
    }

    @Published private(set) var state: PersistedState
    @Published private(set) var isRunning = false
    private var activeTask: Task<Void, Never>?
    private var activeProgress: Progress?
    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.stateDefaultsKey),
           let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) {
            self.state = decoded
        } else {
            self.state = PersistedState(
                jobID: nil,
                phase: .idle,
                message: "",
                bytesProcessed: 0,
                totalBytes: nil,
                updatedAt: Date()
            )
        }
        reconcileOnLaunch()
    }

    /// Transitions any orphaned in-flight checkpoint left by app termination
    /// into `.paused` so the user sees an honest, actionable recovery state.
    func reconcileOnLaunch() {
        guard !isRunning, state.phase.isInFlight else { return }
        persist(
            phase: .paused,
            jobID: state.jobID,
            message: "Previous backup was interrupted before finishing. Saved preparation (if created) is retained; reopen Backup & Restore to resume.",
            bytesProcessed: state.bytesProcessed,
            totalBytes: state.totalBytes
        )
    }

    /// Starts a single-flight backup job owned by the coordinator (not the view).
    /// Returns `false` if a job is already running (duplicate-job protection).
    @discardableResult
    func start(
        jobID: UUID = UUID(),
        totalBytes: Int64? = nil,
        operation: @escaping @Sendable (Progress, @escaping @MainActor (Phase, String, Int64) -> Void) async throws -> String
    ) -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        Self.setAnyJobRunning(true)
        let progress = Progress(totalUnitCount: totalBytes ?? 0)
        activeProgress = progress
        persist(phase: .preparing, jobID: jobID, message: "Preparing backup snapshot…", bytesProcessed: 0, totalBytes: totalBytes)

        #if canImport(UIKit)
        endBackgroundTaskIfNeeded()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "STRAPBackupCoordinator") { [weak self] in
            progress.cancel()
            Task { @MainActor in
                self?.persist(
                    phase: .paused,
                    jobID: jobID,
                    message: "Backup paused because iOS ended background execution time. Saved preparation is retained; reopen STRAP to resume.",
                    bytesProcessed: self?.state.bytesProcessed ?? 0,
                    totalBytes: totalBytes
                )
                self?.endBackgroundTaskIfNeeded()
            }
        }
        #endif

        activeTask = Task { [weak self] in
            defer {
                #if canImport(UIKit)
                self?.endBackgroundTaskIfNeeded()
                #endif
                self?.isRunning = false
                Self.setAnyJobRunning(false)
                self?.activeProgress = nil
                self?.activeTask = nil
            }
            do {
                let completionMessage = try await operation(progress) { [weak self] phase, message, processed in
                    self?.persist(phase: phase, jobID: jobID, message: message, bytesProcessed: processed, totalBytes: totalBytes)
                }
                if progress.isCancelled {
                    self?.persist(
                        phase: .paused,
                        jobID: jobID,
                        message: "Backup paused. Saved preparation is retained; resume when ready.",
                        bytesProcessed: self?.state.bytesProcessed ?? 0,
                        totalBytes: totalBytes
                    )
                } else {
                    self?.persist(
                        phase: .completed,
                        jobID: jobID,
                        message: completionMessage,
                        bytesProcessed: totalBytes ?? (self?.state.bytesProcessed ?? 0),
                        totalBytes: totalBytes
                    )
                }
            } catch {
                if progress.isCancelled || error is CancellationError {
                    self?.persist(
                        phase: .paused,
                        jobID: jobID,
                        message: "Backup paused. Saved preparation is retained; resume when ready.",
                        bytesProcessed: self?.state.bytesProcessed ?? 0,
                        totalBytes: totalBytes
                    )
                } else {
                    self?.persist(
                        phase: .failed,
                        jobID: jobID,
                        message: "Backup failed: " + error.localizedDescription,
                        bytesProcessed: self?.state.bytesProcessed ?? 0,
                        totalBytes: totalBytes
                    )
                }
            }
        }
        return true
    }

    func cancelActiveJob() {
        activeProgress?.cancel()
    }

    #if canImport(UIKit)
    private func endBackgroundTaskIfNeeded() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }
    #endif

    private func persist(phase: Phase, jobID: UUID?, message: String, bytesProcessed: Int64, totalBytes: Int64?) {
        let next = PersistedState(
            jobID: jobID,
            phase: phase,
            message: message,
            bytesProcessed: bytesProcessed,
            totalBytes: totalBytes,
            updatedAt: Date()
        )
        state = next
        if let encoded = try? JSONEncoder().encode(next) {
            defaults.set(encoded, forKey: Self.stateDefaultsKey)
        }
    }
}
