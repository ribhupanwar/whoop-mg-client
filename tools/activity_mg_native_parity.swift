import Foundation

// Offline stdin/stdout bridge for CRC-qualified private R21 inner packets.
// No app caller, labels, model, persistence, or networking.
@main
struct ActivityMGNativeParity {
    struct Frame: Encodable {
        let index: UInt32
        let unix: UInt32
        let subsecond: UInt16
        let accel: [[Double]]
        let gyro: [[Double]]
    }
    struct Result: Encodable {
        let frames: [Frame?]
        let windows: [[Double]?]
    }
    static func main() throws {
        let inners = try JSONDecoder().decode([[UInt8]].self, from: FileHandle.standardInput.readDataToEndOfFile())
        let decoded = inners.map { Gen5IMUBuffer.decode($0) }
        let frames = decoded.map { b -> Frame? in
            guard let b else { return nil }
            return Frame(index: b.recordIndex, unix: b.unix, subsecond: b.rawSubsecond,
                         accel: b.accelerationG, gyro: b.angularVelocityDPS)
        }
        let windows = (0..<max(0, decoded.count-9)).map { i -> [Double]? in
            let blocks = decoded[i..<(i+10)].compactMap { $0 }
            guard blocks.count == 10 else { return nil }
            return MotionHybridReference.qualifiedR21Features(blocks)
        }
        let data = try JSONEncoder().encode(Result(frames: frames, windows: windows))
        FileHandle.standardOutput.write(data)
    }
}
