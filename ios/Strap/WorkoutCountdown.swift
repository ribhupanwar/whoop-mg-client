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
