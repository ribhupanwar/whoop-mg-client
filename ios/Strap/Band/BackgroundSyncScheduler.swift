import BackgroundTasks
import Foundation

/// Opportunistic BGProcessingTask scheduler for background BLE history sync.
/// iOS decides when to grant background execution; force-quit apps are not woken.
final class BackgroundSyncScheduler {
    static let shared = BackgroundSyncScheduler()
    static let taskIdentifier = "com.ribhupanwar.strap.history-sync"

    private var registered = false
    private let lock = NSLock()
    private var syncHandler: ((@escaping (Bool) -> Void) -> Void)?
    private var taskInFlight = false
    private(set) var lastScheduledAt: Date?
    private(set) var lastExecutedAt: Date?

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

        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { [weak self] task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self?.handle(processingTask)
        }
    }

    func makeRequest(earliestBeginDate: Date = Date(timeIntervalSinceNow: 15 * 60)) -> BGProcessingTaskRequest {
        let request = BGProcessingTaskRequest(identifier: Self.taskIdentifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        request.earliestBeginDate = earliestBeginDate
        return request
    }

    func scheduleIfPermitted(isPaired: Bool) {
        guard isPaired else { return }
        // BGTaskScheduler accepts only one pending request per identifier.
        // Replace stale requests instead of accumulating submissions.
        BGTaskScheduler.shared.getPendingTaskRequests { [weak self] requests in
            guard let self else { return }
            if requests.contains(where: { $0.identifier == Self.taskIdentifier }) { return }
            do {
                try BGTaskScheduler.shared.submit(self.makeRequest())
                self.lock.lock()
                self.lastScheduledAt = Date()
                self.lock.unlock()
            } catch {
                // Background execution is opportunistic and can be denied.
            }
        }
    }

    private func handle(_ task: BGProcessingTask) {
        lock.lock()
        if taskInFlight {
            lock.unlock()
            task.setTaskCompleted(success: false)
            return
        }
        taskInFlight = true
        lastExecutedAt = Date()
        let handler = syncHandler
        lock.unlock()

        // Re-arm for a future opportunity, never assume a periodic schedule.
        scheduleIfPermitted(isPaired: true)

        // A single completion gate protects expiration and BLE callback races.
        let completion = BackgroundSyncCompletionGate { [weak self] success in
            self?.lock.lock()
            self?.taskInFlight = false
            self?.lock.unlock()
            task.setTaskCompleted(success: success)
        }
        task.expirationHandler = {
            completion.finish(false)
        }

        guard let handler else {
            // No configured sync handler means no sync occurred.
            completion.finish(false)
            return
        }
        handler { success in
            completion.finish(success)
        }
    }
}

/// Synchronizes the iOS expiration callback with an asynchronous BLE sync
/// completion; BGTask.setTaskCompleted must be invoked exactly once.
private final class BackgroundSyncCompletionGate {
    private let lock = NSLock()
    private var finished = false
    private let completion: (Bool) -> Void

    init(completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    func finish(_ success: Bool) {
        lock.lock()
        let shouldFinish = !finished
        finished = true
        lock.unlock()
        if shouldFinish { completion(success) }
    }
}
