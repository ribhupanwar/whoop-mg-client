import Foundation

/// Log retained retry pressure at exponentially spaced milestones. Owned by
/// the serial archive queue; reset only after the corresponding durable commit.
struct ArchiveBacklogMilestone {
    let minimum: Int
    private var lastReported = 0

    init(minimum: Int) {
        self.minimum = max(1, minimum)
    }

    mutating func note(_ count: Int) -> Bool {
        guard count >= minimum,
              lastReported == 0 || count / 2 >= lastReported else { return false }
        lastReported = count
        return true
    }

    mutating func reset() {
        lastReported = 0
    }
}
