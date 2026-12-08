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
    private var taskInFlight = false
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
        onExpiration: (() -> Void)? = nil,
        _ handler: @escaping (@escaping (Bool) -> Void) -> Void
    ) {
        lock.lock()
        syncHandler = handler
        expirationHook = onExpiration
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
            BLEDiagnosticLog.shared.log("bgSyncRegister rejected identifier=\(Self.taskIdentifier)")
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

    /// Testable execution runner driving real `BackgroundSyncCompletionGate` semantics.
    func runExecutionSession(
        setTaskCompleted: @escaping (Bool) -> Void,
        installExpiration: (@escaping () -> Void) -> Void
    ) {
        lock.lock()
        if taskInFlight {
            lock.unlock()
            setTaskCompleted(false)
            return
        }
        taskInFlight = true
        _lastExecutedAt = Date()
        let handler = syncHandler
        let onExpire = expirationHook
        lock.unlock()

        scheduleIfPermitted(isPaired: true)

        let gate = BackgroundSyncCompletionGate { [weak self] success in
            self?.lock.lock()
            self?.taskInFlight = false
            self?.lock.unlock()
            setTaskCompleted(success)
        }

        installExpiration { [weak self] in
            self?.lock.lock()
            self?._lastExpirationAt = Date()
            self?.lock.unlock()
            onExpire?()
            gate.finish(false)
        }

        guard let handler else {
            gate.finish(false)
            return
        }
        handler { success in
            gate.finish(success)
        }
    }
}
