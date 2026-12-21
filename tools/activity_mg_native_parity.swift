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
    struct R18: Encodable {
        let index: UInt32
        let unix: UInt32
        let subsecond: Int
        let acceleration: Double?
        let spectralBin: Int?
        let spectralCPM: Double?
        let cadencePeriodRaw: Int?
    }
    struct R22: Encodable {
        let index: UInt32
        let unix: UInt32
        let subsecond: Int
        let axes: [[Double]]
        let countersRaw: [UInt8]
        let magnitudeDeltaG: Double?
        let cadenceWordRaw: UInt16
    }
    struct Result: Encodable {
        let frames: [Frame?]
        let windows: [[Double]?]
        let r18: [R18?]
        let r22: [R22?]
    }
    static func main() throws {
        let inners = try JSONDecoder().decode([[UInt8]].self, from: FileHandle.standardInput.readDataToEndOfFile())
        let decoded = inners.map { Gen5IMUBuffer.decode($0) }
        let frames = decoded.map { b -> Frame? in
            guard let b else { return nil }
            return Frame(index: b.recordIndex, unix: b.unix, subsecond: b.rawSubsecond,
                         accel: b.accelerationG, gyro: b.angularVelocityDPS)
        }
        let candidates = zip(inners, decoded).filter { inner, _ in
            inner.count >= 2 && (inner[0] == 43 || inner[0] == 47) && inner[1] == 21
        }
        let windows = (0..<max(0, candidates.count-9)).map { i -> [Double]? in
            let span = candidates[i..<(i+10)]
            guard Set(span.map { $0.0[0] }).count == 1,
                  span.allSatisfy({ $0.0.count == 1232 && $0.0[624] == 5 }) else { return nil }
            let blocks = span.compactMap { $0.1 }
            guard blocks.count == 10 else { return nil }
            return MotionHybridReference.qualifiedR21Features(blocks)
        }
        let r18 = inners.map { inner -> R18? in
            guard let sample = V18Decoder.decode(inner) else { return nil }
            return R18(index: sample.header.recordIndex, unix: sample.header.unix,
                       subsecond: sample.header.subsecQ15, acceleration: sample.dynamicAccelG,
                       spectralBin: sample.spectralPeakBinRaw, spectralCPM: sample.spectralPeakCPM,
                       cadencePeriodRaw: inner.count > 51 ? Int(inner[51]) : nil)
        }
        let r22 = inners.map { inner -> R22? in
            guard let record = Gen5V22Record.decode(inner), let tag = record.tag6WireFields else { return nil }
            return R22(index: record.header.recordIndex, unix: record.header.unix,
                       subsecond: record.header.subsecQ15, axes: tag.accelerationG,
                       countersRaw: tag.axisActivityCountersRaw,
                       magnitudeDeltaG: tag.dynamicAccelPeakJerkG, cadenceWordRaw: tag.suffixHalfwordRaw)
        }
        let data = try JSONEncoder().encode(Result(frames: frames, windows: windows, r18: r18, r22: r22))
        FileHandle.standardOutput.write(data)
    }
}
