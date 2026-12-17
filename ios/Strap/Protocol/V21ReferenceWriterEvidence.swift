import Foundation

/// Comparison with the pinned 50.41.1.0 R21 writer, not a capture firmware
/// identification, calibration, or decoder acceptance rule. Fixed counters
/// only; no raw waveform copy, storage, or per-sample metric calculation.
struct V21ReferenceWriterEvidence: Equatable, Codable {
    struct Route: Equatable, Codable {
        var received = 0
        var jsonlWriterAccepted = 0
        var differentLength = 0
        var exactLength = 0
        var matchingFixedMetadata = 0
        var differingFixedMetadata = 0
        var otherHeaderBits = 0
        var optical25Flag = 0
        var optical25WithBoth100RateFields = 0
        var nonzeroGyroBiasWords = 0
        var fullAccel = 0
        var shortAccel = 0
        var zeroAccel = 0
        var malformedAccelCount = 0
        var fullGyro = 0
        var shortGyro = 0
        var zeroGyro = 0
        var malformedGyroCount = 0
        var declaredAccelPositions = 0
        var declaredGyroPositions = 0
        var accelUnusedCapacityNonzero = 0
        var gyroUnusedCapacityNonzero = 0

        mutating func observe(_ inner: [UInt8], writerAccepted: Bool) {
            received += 1
            if writerAccepted { jsonlWriterAccepted += 1 }
            guard inner.count == 1232 else { differentLength += 1; return }
            exactLength += 1
            func word(_ i: Int) -> Int { Int(inner[i]) | Int(inner[i + 1]) << 8 }
            let aRate = word(14), gRate = word(620)
            if inner[13] == 4 && aRate == 100 && inner[18] == 3 && gRate == 100 && inner[624] == 5 {
                matchingFixedMetadata += 1
            } else {
                differingFixedMetadata += 1
            }
            if inner[2] & 0x7f != 0 { otherHeaderBits += 1 }
            if inner[2] & 0x80 != 0 {
                optical25Flag += 1
                if aRate == 100 && gRate == 100 { optical25WithBoth100RateFields += 1 }
            }
            if inner[626..<632].contains(where: { $0 != 0 }) { nonzeroGyroBiasWords += 1 }
            func unusedNonzero(_ base: Int, _ count: Int) -> Bool {
                guard count < 100 else { return false }
                for axis in 0..<3 {
                    let start = base + axis * 200
                    if inner[(start + 2 * count)..<(start + 200)].contains(where: { $0 != 0 }) {
                        return true
                    }
                }
                return false
            }
            // Counts are independent. Fixed-size copies include unused capacity;
            // nonzero unused bytes are not valid samples or a rejection signal.
            let a = word(16), g = word(622)
            if a > 100 {
                malformedAccelCount += 1
            } else {
                declaredAccelPositions += a
                if a == 100 { fullAccel += 1 }
                else if a == 0 { zeroAccel += 1 }
                else { shortAccel += 1 }
                if unusedNonzero(20, a) { accelUnusedCapacityNonzero += 1 }
            }
            if g > 100 {
                malformedGyroCount += 1
            } else {
                declaredGyroPositions += g
                if g == 100 { fullGyro += 1 }
                else if g == 0 { zeroGyro += 1 }
                else { shortGyro += 1 }
                if unusedNonzero(632, g) { gyroUnusedCapacityNonzero += 1 }
            }
        }
    }

    static let referenceFirmware = "50.41.1.0"
    private(set) var history = Route()
    private(set) var live = Route()

    /// Caller supplies the parsed inner, not a notification fragment.
    mutating func record(_ inner: [UInt8], writerAccepted: Bool) {
        guard inner.count >= 2, inner[1] == 21 else { return }
        switch inner[0] {
        case 0x2f: history.observe(inner, writerAccepted: writerAccepted)
        case 0x2b: live.observe(inner, writerAccepted: writerAccepted)
        default: break
        }
    }
}
