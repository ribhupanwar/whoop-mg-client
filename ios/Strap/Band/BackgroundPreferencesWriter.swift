import Foundation

/// Preserve write ordering while keeping JSON encoding and preferences I/O
/// off the Bluetooth/UI queue. Encoding failures keep the last valid value.
final class BackgroundPreferencesWriter {
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "strap.preferences.snapshots", qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private let backlogLock = NSLock()
    private var pendingOperations = 0

    /// Report exponentially spaced queue pressure without dropping snapshots,
    /// changing completion order or weakening the sleep evidence vault.
    private func enqueue(_ work: @escaping () -> Void) {
        backlogLock.lock()
        pendingOperations += 1
        let depth = pendingOperations
        queue.async { [self] in
            defer {
                backlogLock.lock()
                pendingOperations -= 1
                backlogLock.unlock()
            }
            work()
        }
        backlogLock.unlock()
        if depth >= 32 && (depth & (depth - 1)) == 0 {
            BLEDiagnosticLog.shared.log("preferencesSnapshotBacklog pending=\(depth)")
        }
    }
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func write<Value: Encodable>(_ value: Value, forKey key: String, completion: ((Bool) -> Void)? = nil) {
        enqueue {
            let saved: Bool
            do {
                let data = try JSONEncoder().encode(value)
                if SleepRecoveryVault.keys.contains(key), let previous = self.defaults.data(forKey: key), previous != data {
                    try SleepRecoveryVault.preserve(previous, key: key, compress: true)
                }
                self.defaults.set(data, forKey: key)
                saved = true
            } catch { saved = false }
            if let completion { DispatchQueue.main.async { completion(saved) } }
        }
    }
    func remove(forKey key: String) {
        enqueue {
            do {
                if SleepRecoveryVault.keys.contains(key), let previous = self.defaults.data(forKey: key) {
                    try SleepRecoveryVault.preserve(previous, key: key, compress: true)
                }
                self.defaults.removeObject(forKey: key)
            } catch { /* Keep the original if evidence could not be preserved. */ }
        }
    }

    func writeBandMetrics(_ snapshot: SavedBandMetrics, support: URL, removeLegacy: Bool,
                          completion: @escaping (Bool) -> Void) {
        queue.async {
            let saved: Bool
            do {
                try BandMetricsStorage.save(snapshot, support: support, defaults: self.defaults, removeLegacy: removeLegacy)
                saved = true
            } catch { saved = false }
            DispatchQueue.main.async { completion(saved) }
        }
    }

    func flush(completion: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async(execute: completion) }
    }
}
