import Foundation

/// Reference of 50.41 file offsets 0x67d7c and 0x67e48 only.
/// Input is the processed float stream, not necessarily raw R21 data.
/// The caller must establish continuity and reset when it is lost.
struct FirmwareMotionDescriptorReference {
    static let quantizedModelShape = [45, 15, 10, 10, 1]
    private(set) var pendingCount = 0
    private(set) var pendingSum: Float = 0

    mutating func reset() {
        pendingCount = 0
        pendingSum = 0
    }

    /// One reference input block. No padding, no missing-value synthesis.
    /// Invalid input does not change state; caller must reset on a gap.
    mutating func append(_ values: [Float]) -> [Float]? {
        guard values.count == 100, values.allSatisfy({ $0.isFinite }) else { return nil }
        var count = pendingCount
        var sum = pendingSum
        var output: [Float] = []
        output.reserveCapacity(13)
        for value in values {
            sum += value
            guard sum.isFinite else { return nil }
            count += 1
            if count == 8 {
                output.append(sum / 8)
                count = 0
                sum = 0
            }
        }
        pendingCount = count
        pendingSum = sum
        return output
    }
}
