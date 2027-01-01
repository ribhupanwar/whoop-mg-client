import Foundation

/// A countdown belongs to one start request. A cancelled task cannot advance a
/// newer request, and finishing consumes the request before the recorder starts.
struct WorkoutCountdown {
    private(set) var id: UUID?
    private(set) var number: Int?

    mutating func begin() {
        guard id == nil else { return }
        id = UUID()
        number = 3
    }

    /// Returns true exactly once, after 3, 2 and 1 have each been displayed.
    mutating func advance(_ request: UUID) -> Bool {
        guard id == request, let number else { return false }
        if number > 1 {
            self.number = number - 1
            return false
        }
        cancel()
        return true
    }

    mutating func cancel() {
        id = nil
        number = nil
    }
}

/// Configurable inter-set rest countdown timer, strictly separate from the
/// pre-workout 3-2-1 start timer (`WorkoutCountdown`).
struct WorkoutRestCountdown: Equatable {
    enum Event: Equatable {
        case warning15s
        case countdown(Int)
        case complete
    }

    let targetSeconds: Int
    private(set) var remainingSeconds: Int
    private var warned15 = false
    private var warned3 = Set<Int>()
    private(set) var isCompleted = false

    init(targetSeconds: Int = 90) {
        let safe = max(1, targetSeconds)
        self.targetSeconds = safe
        self.remainingSeconds = safe
    }

    mutating func tick(elapsedSeconds: Int = 1) -> [Event] {
        guard !isCompleted, elapsedSeconds > 0 else { return [] }
        let previous = remainingSeconds
        remainingSeconds = max(0, previous - elapsedSeconds)
        var events: [Event] = []
        if targetSeconds > 15, !warned15, previous > 15, remainingSeconds <= 15, remainingSeconds > 0 {
            warned15 = true
            events.append(.warning15s)
        }
        for second in [3, 2, 1] where targetSeconds >= second && !warned3.contains(second) {
            if previous > second && remainingSeconds <= second {
                warned3.insert(second)
                events.append(.countdown(second))
            }
        }
        if remainingSeconds == 0 && !isCompleted {
            isCompleted = true
            events.append(.complete)
        }
        return events
    }
}
