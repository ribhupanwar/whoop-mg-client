import Foundation

/// Bounded adaptive replay transaction sizes. No durability or ACK changes.
struct AdaptiveBatchSizer: Equatable {
    private(set) var size: Int
    let minimum: Int
    let maximum: Int
    let enabled: Bool
    let fastSeconds: TimeInterval
    let slowSeconds: TimeInterval

    init(initial: Int, maximum: Int, minimum: Int = 64, enabled: Bool,
         fastSeconds: TimeInterval = 0.02, slowSeconds: TimeInterval = 0.25) {
        let upper = min(4096, max(1, maximum))
        let lower = min(max(1, minimum), upper)
        self.maximum = upper
        self.minimum = lower
        self.size = min(max(initial, enabled ? lower : 1), upper)
        self.enabled = enabled
        self.fastSeconds = fastSeconds
        self.slowSeconds = slowSeconds
    }

    mutating func record(count: Int, seconds: TimeInterval) {
        guard enabled, count > 0, seconds.isFinite, seconds >= 0 else { return }
        if seconds >= slowSeconds {
            size = max(minimum, size / 2)
        } else if seconds <= fastSeconds, count >= (size * 3 + 3) / 4 {
            size = min(maximum, size * 2)
        }
    }
}
