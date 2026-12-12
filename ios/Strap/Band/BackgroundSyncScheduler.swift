import BackgroundTasks
import Foundation

/// Single-execution completion gate guaranteeing `BGTask.setTaskCompleted`
/// runs at most once even if expiration and async persistence callbacks race.
final class BackgroundSyncCompletionGate {
    private let lock = NSLock()
    private var finished = false
    private let completion: (Bool) -> Void

    init(completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    @discardableResult
    func finish(_ success: Bool) -> Bool {
        lock.lock()
        let shouldFinish = !finished
        finished = true
        lock.unlock()
        if shouldFinish {
            completion(success)
        }
        return shouldFinish
    }
}

/// Pure background execution budget guard matching WHOOP's `backgroundTimeRemaining`
/// protection so non-`BGProcessingTask` background wakeups do not start or continue
/// historical transfers that iOS will suspend mid-burst.
enum BackgroundHistoryBudgetPolicy {
    static let minimumStartTimeRemaining: TimeInterval = 15.0
    static let abortTimeRemainingThreshold: TimeInterval = 5.0

    static func canStartHistoryDrain(
        isForeground: Bool,
        hasActiveBGProcessingTask: Bool,
        backgroundTimeRemaining: TimeInterval
    ) -> Bool {
        if isForeground || hasActiveBGProcessingTask { return true }
        guard !backgroundTimeRemaining.isNaN, backgroundTimeRemaining.isFinite else { return true }
        return backgroundTimeRemaining >= minimumStartTimeRemaining
    }

    static func shouldAbortActiveDrain(
        isForeground: Bool,
        hasActiveBGProcessingTask: Bool,
        backgroundTimeRemaining: TimeInterval
    ) -> Bool {
        if isForeground || hasActiveBGProcessingTask { return false }
        guard !backgroundTimeRemaining.isNaN, backgroundTimeRemaining.isFinite else { return false }
        return backgroundTimeRemaining <= abortTimeRemainingThreshold
    }
}

/// Opportunistic BGProcessingTask scheduler for background BLE history sync.
/// iOS decides when to grant background execution; force-quit apps are not woken.
final class BackgroundSyncScheduler {
    static let shared = BackgroundSyncScheduler()
    static let taskIdentifier = "com.ribhupanwar.strap.history-sync"

    private var registered = false
    private var registrationAccepted: Bool?
    private let lock = NSLock()
    private var syncHandler: ((@escaping (Bool) -> Void) -> Void)?
    private var expirationHook: (() -> Void)?
    private var eligibleProvider: (() -> Bool)?
    private var activeSessionID: UUID?
    private var _lastScheduledAt: Date?
    private var _lastExecutedAt: Date?
    private var _lastExpirationAt: Date?
    private var _lastSubmitErrorDescription: String?
    private var _lastSubmitErrorKey: String?
    private var _lastSubmitFailedAt: Date?

    var lastScheduledAt: Date? {
        lock.lock(); defer { lock.unlock() }
        return _lastScheduledAt
    }

    var lastExecutedAt: Date? {
        lock.lock(); defer { lock.unlock() }
        return _lastExecutedAt
    }

    var lastExpirationAt: Date? {
        lock.lock(); defer { lock.unlock() }
        return _lastExpirationAt
    }

    var lastSubmitErrorDescription: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastSubmitErrorDescription
    }

    var lastSubmitFailedAt: Date? {
        lock.lock(); defer { lock.unlock() }
        return _lastSubmitFailedAt
    }

    var isRegistrationAccepted: Bool? {
        lock.lock(); defer { lock.unlock() }
        return registrationAccepted
    }

    private init() {}

    func setSyncHandler(
        isEligible: (() -> Bool)? = nil,
        onExpiration: (() -> Void)? = nil,
        _ handler: @escaping (@escaping (Bool) -> Void) -> Void
    ) {
        lock.lock()
        syncHandler = handler
        expirationHook = onExpiration
        eligibleProvider = isEligible
        lock.unlock()
    }

    func registerIfNeeded() {
        lock.lock()
        let shouldRegister = !registered
        registered = true
        lock.unlock()
        guard shouldRegister else { return }

        let accepted = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { [weak self] task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self?.handle(processingTask)
        }
        lock.lock()
        registrationAccepted = accepted
        lock.unlock()
        if !accepted {
            let configuredIdentifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
            let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
            BLEDiagnosticLog.shared.log("bgSyncRegister rejected identifier=\(Self.taskIdentifier) permitted=\(configuredIdentifiers.contains(Self.taskIdentifier)) processing=\(modes.contains("processing"))")
        }
    }

    func makeRequest(earliestBeginDate: Date = Date(timeIntervalSinceNow: 15 * 60)) -> BGProcessingTaskRequest {
        let request = BGProcessingTaskRequest(identifier: Self.taskIdentifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        request.earliestBeginDate = earliestBeginDate
        return request
    }

    func scheduleIfPermitted(
        isPaired: Bool,
        now: Date = Date(),
        submitter: ((BGTaskRequest) throws -> Void)? = nil
    ) {
        guard isPaired else { return }
        if let submitter {
            do {
                try submitter(makeRequest())
                lock.lock()
                _lastScheduledAt = now
                _lastSubmitErrorDescription = nil
                _lastSubmitErrorKey = nil
                lock.unlock()
            } catch {
                recordSubmitFailure(error, now: now)
            }
            return
        }

        guard isRegistrationAccepted == true else { return }
        BGTaskScheduler.shared.getPendingTaskRequests { [weak self] requests in
            guard let self else { return }
            if requests.contains(where: { $0.identifier == Self.taskIdentifier }) { return }
            do {
                try BGTaskScheduler.shared.submit(self.makeRequest())
                self.lock.lock()
                self._lastScheduledAt = Date()
                self._lastSubmitErrorDescription = nil
                self._lastSubmitErrorKey = nil
                self.lock.unlock()
            } catch {
                self.recordSubmitFailure(error, now: Date())
            }
        }
    }

    private func recordSubmitFailure(_ error: Error, now: Date) {
        let nsError = error as NSError
        let errorKey = "\(nsError.domain):\(nsError.code)"
        let description = "\(errorKey) \(error.localizedDescription)"
        var shouldLog = false
        lock.lock()
        if _lastSubmitErrorKey != errorKey {
            _lastSubmitErrorKey = errorKey
            shouldLog = true
        }
        _lastSubmitErrorDescription = description
        _lastSubmitFailedAt = now
        lock.unlock()
        if shouldLog {
            BLEDiagnosticLog.shared.log("bgSyncSubmit failed domain=\(nsError.domain) code=\(nsError.code) error=\(error.localizedDescription)")
        }
    }

    private func handle(_ task: BGProcessingTask) {
        runExecutionSession(
            setTaskCompleted: { success in task.setTaskCompleted(success: success) },
            installExpiration: { handler in task.expirationHandler = handler }
        )
    }

    /// Testable execution runner preserving single-flight ownership via `sessionID`,
    /// true pairing/disconnect eligibility gating, and single-completion safety.
    func runExecutionSession(
        isPairedOverride: Bool? = nil,
        submitter: ((BGTaskRequest) throws -> Void)? = nil,
        setTaskCompleted: @escaping (Bool) -> Void,
        installExpiration: (@escaping () -> Void) -> Void
    ) {
        let sessionID = UUID()
        lock.lock()
        if activeSessionID != nil {
            lock.unlock()
            setTaskCompleted(false)
            return
        }
        activeSessionID = sessionID
        _lastExecutedAt = Date()
        let handler = syncHandler
        let onExpire = expirationHook
        let eligible = isPairedOverride ?? eligibleProvider?() ?? false
        lock.unlock()

        if eligible {
            scheduleIfPermitted(isPaired: true, submitter: submitter)
        }

        let gate = BackgroundSyncCompletionGate { [weak self] success in
            self?.lock.lock()
            if self?.activeSessionID == sessionID {
                self?.activeSessionID = nil
            }
            self?.lock.unlock()
            setTaskCompleted(success)
        }

        installExpiration { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let ownsSession = (self.activeSessionID == sessionID)
            if ownsSession {
                self._lastExpirationAt = Date()
            }
            self.lock.unlock()
            guard ownsSession else { return }
            onExpire?()
            gate.finish(false)
        }

        guard eligible, let handler else {
            gate.finish(false)
            return
        }
        handler { [weak self] success in
            self?.lock.lock()
            let ownsSession = (self?.activeSessionID == sessionID)
            self?.lock.unlock()
            guard ownsSession else { return }
            gate.finish(success)
        }
    }
}
