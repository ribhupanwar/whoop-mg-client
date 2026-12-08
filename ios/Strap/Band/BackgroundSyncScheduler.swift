import BackgroundTasks
import Foundation

/// Opportunistic BGProcessingTask scheduler for background BLE history sync.
/// iOS decides when to grant background execution; force-quit apps are not woken.
final class BackgroundSyncScheduler {
    static let shared = BackgroundSyncScheduler()
    static let taskIdentifier = "com.ribhupanwar.strap.history-sync"

    private var registered = false
    private var registrationAccepted: Bool?
    private let lock = NSLock()
    private var syncHandler: ((@escaping (Bool) -> Void) -> Void)?
    private var _lastScheduledAt: Date?
    private var _lastExecutedAt: Date?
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

    func setSyncHandler(_ handler: @escaping (@escaping (Bool) -> Void) -> Void) {
        lock.lock()
        syncHandler = handler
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
        submitter: (BGTaskRequest) throws -> Void = { try BGTaskScheduler.shared.submit($0) }
    ) {
        guard isPaired else { return }
        do {
            try submitter(makeRequest())
            lock.lock()
            _lastScheduledAt = now
            _lastSubmitErrorDescription = nil
            _lastSubmitErrorKey = nil
            lock.unlock()
        } catch {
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
    }

    private func handle(_ task: BGProcessingTask) {
        lock.lock()
        _lastExecutedAt = Date()
        let handler = syncHandler
        lock.unlock()

        scheduleIfPermitted(isPaired: true)

        guard let handler else {
            task.setTaskCompleted(success: true)
            return
        }

        let finishLock = NSLock()
        var completed = false
        let finish: (Bool) -> Void = { success in
            finishLock.lock()
            let already = completed
            completed = true
            finishLock.unlock()
            guard !already else { return }
            task.setTaskCompleted(success: success)
        }

        task.expirationHandler = {
            finish(false)
        }

        handler(finish)
    }
}
