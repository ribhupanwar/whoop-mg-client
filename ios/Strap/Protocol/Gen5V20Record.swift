import Foundation

/// Historical Type 47 revision 20. Offsets are relative to the CRC-verified
/// inner frame. The two detector slots share an emitter configuration.
struct Gen5V20Record: Equatable {
    struct Detector: Equatable {
        let selector: UInt8
        let range: UInt32
        let offset: Int16
        /// Signed detector offset setting, 10 nA per raw LSB.
        var offsetNanoamps: Int { Int(offset) * 10 }
        // Nil preserves the position of a malformed signed 20-bit container.
        let samples: [Int32?]

        var saturatedSampleCount: Int {
            samples.filter { $0 == -524_288 || $0 == 524_287 }.count
        }

        var isFlatline: Bool {
            guard samples.count > 1, let first = samples[0] else { return false }
            return samples.allSatisfy { $0 == first }
        }
    }

    struct Block: Equatable {
        let sourceA: UInt8
        let driveA: UInt16
        let sourceB: UInt8
        let driveB: UInt16
        let detectorA: Detector
        let detectorB: Detector
        let reserved: UInt8

        /// The LED drive words describe the shared illumination, not the
        /// detector paths. A zero-drive block is a dark/background reference,
        /// not an independent pulse vote. Do not infer wavelength by index.
        var hasActiveIllumination: Bool { driveA > 0 || driveB > 0 }
        /// Descriptor current units reported by OpenStrap; not physiological calibration.
        var driveAMicroamps: Int { Int(driveA) * 10 }
        var driveBMicroamps: Int { Int(driveB) * 10 }
    }

    static let version = 20
    static let innerLength = 2128
    static let numBlocks = 5
    static let blockLength = 422
    static let bodyStart = 18

    let header: BandRecordHeader
    let rawBody: [UInt8]
    let sampleRateHz: UInt16?
    let blocks: [Block]

    static func decode(_ bytes: [UInt8]) -> Gen5V20Record? {
        guard bytes.count == innerLength, bytes[0] == 0x2F, bytes[1] == version,
              let header = V18Decoder.header(of: bytes) else { return nil }
        func u16(_ index: Int) -> UInt16 {
            UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
        }
        func u32(_ index: Int) -> UInt32 {
            UInt32(u16(index)) | UInt32(u16(index + 2)) << 16
        }

        var blocks: [Block] = []
        for index in 0..<numBlocks {
            let start = bodyStart + index * blockLength
            let count = Int(bytes[start])
            guard count <= 50 else { return nil }
            func detector(metadata: Int, data: Int) -> Detector {
                let samples: [Int32?] = (0..<count).map { index in
                    let sample = Int32(bitPattern: u32(data + index * 4))
                    return (-524_288...524_287).contains(sample) ? sample : nil
                }
                return Detector(selector: bytes[metadata], range: u32(metadata + 1),
                                offset: Int16(bitPattern: u16(metadata + 5)), samples: samples)
            }
            blocks.append(Block(sourceA: bytes[start + 1], driveA: u16(start + 2),
                                sourceB: bytes[start + 4], driveB: u16(start + 5),
                                detectorA: detector(metadata: start + 7, data: start + 21),
                                detectorB: detector(metadata: start + 14, data: start + 221),
                                reserved: bytes[start + 421]))
        }
        let rate = u16(15)
        return Gen5V20Record(header: header, rawBody: Array(bytes[13...]),
                             sampleRateHz: rate == 0 ? nil : rate, blocks: blocks)
    }
}

/// Counts frame observations within a drain, including any repeated records.
struct Gen5V20DrainQuality: Equatable {
    private(set) var frames = 0
    private(set) var declaredSamples = 0
    private(set) var validSamples = 0
    private(set) var emptyDetectorSlots = 0
    private(set) var invalidSamples = 0
    private(set) var saturatedSamples = 0
    private(set) var flatlineSlots = 0

    /// Quality coverage uses declared detector samples, not fixed 50-sample
    /// capacity: padding is not a valid optical observation.
    var validSampleFraction: Double? {
        guard declaredSamples > 0 else { return nil }
        return Double(validSamples) / Double(declaredSamples)
    }

    mutating func record(_ frame: Gen5V20Record) {
        frames += 1
        for block in frame.blocks {
            for slot in [block.detectorA, block.detectorB] {
                declaredSamples += slot.samples.count
                validSamples += slot.samples.filter { $0 != nil }.count
                if slot.samples.isEmpty { emptyDetectorSlots += 1 }
                invalidSamples += slot.samples.filter { $0 == nil }.count
                saturatedSamples += slot.saturatedSampleCount
                if slot.isFlatline { flatlineSlots += 1 }
            }
        }
    }
}


/// Bounded, capture-local multi-block pulse research. No LED wavelength
/// assumptions, no native RR/HRV inference and no physiological score consumer.
/// A candidate exists only for a complete 12-second, 25 Hz window and requires
/// agreement across at least two distinct optical blocks. A missing/invalid
/// slot cannot borrow samples from another slot or configuration.
struct V20MultiChannelPulseEvidence: Equatable {
    static let seconds = 12
    static let rate = 25
    struct Candidate: Equatable {
        let endUnix: UInt32
        let bpm: Double
        let agreeingBlocks: Int
        let agreeingSlots: Int
    }
    private struct Configuration: Equatable {
        let sourceA: UInt8
        let driveA: UInt16
        let sourceB: UInt8
        let driveB: UInt16
        let selector: UInt8
        let range: UInt32
        let offset: Int16
    }
    private struct Slot: Equatable {
        let configuration: Configuration
        var samples: [Double]
    }
    private var slots: [Slot?] = Array(repeating: nil, count: 10)
    private var lastHeader: BandRecordHeader?
    private var secondsInWindow = 0
    private(set) var attemptedWindows = 0
    private(set) var acceptedWindows = 0
    private(set) var lastAccepted: Candidate?

    private mutating func resetWindow() {
        slots = Array(repeating: nil, count: 10)
        secondsInWindow = 0
    }

    mutating func ingest(_ record: Gen5V20Record) {
        let header = record.header
        if let previous = lastHeader {
            // Replayed/late records must never extend a synthetic time axis.
            guard header.unix > previous.unix else { return }
            if UInt64(header.unix) != UInt64(previous.unix) + 1 ||
                header.recordIndex != (previous.recordIndex &+ 1) ||
                header.subsecQ15 != previous.subsecQ15 {
                resetWindow()
            }
        }
        lastHeader = header
        guard record.sampleRateHz == 25, record.blocks.count == 5 else {
            resetWindow(); return
        }
        secondsInWindow += 1
        for (index, block) in record.blocks.enumerated() {
            for (detectorIndex, detector) in [block.detectorA, block.detectorB].enumerated() {
                let slotIndex = index * 2 + detectorIndex
                let configuration = Configuration(sourceA: block.sourceA, driveA: block.driveA,
                    sourceB: block.sourceB, driveB: block.driveB, selector: detector.selector,
                    range: detector.range, offset: detector.offset)
                let samples = detector.samples.compactMap { $0 }
                guard block.hasActiveIllumination,
                      samples.count == Self.rate, detector.samples.count == Self.rate,
                      detector.saturatedSampleCount == 0, !detector.isFlatline else {
                    slots[slotIndex] = nil; continue
                }
                if secondsInWindow == 1 {
                    slots[slotIndex] = Slot(configuration: configuration, samples: samples.map(Double.init))
                } else if var slot = slots[slotIndex], slot.configuration == configuration {
                    slot.samples.append(contentsOf: samples.map(Double.init))
                    slots[slotIndex] = slot
                } else {
                    // Do not restart a failed slot midway through this window.
                    slots[slotIndex] = nil
                }
            }
        }
        guard secondsInWindow == Self.seconds else { return }
        defer { resetWindow() }
        attemptedWindows += 1
        var rates: [(block: Int, bpm: Double)] = []
        for (index, slot) in slots.enumerated() {
            if let slot, let rate = Self.pulse(slot.samples) {
                rates.append((index / 2, rate))
            }
        }
        let blocks = Set(rates.map { $0.block })
        let values = rates.map { $0.bpm }
        guard blocks.count >= 2, let low = values.min(), let high = values.max(),
              high - low <= 5 else { return }
        acceptedWindows += 1
        lastAccepted = Candidate(endUnix: header.unix, bpm: Stats.median(values),
                                 agreeingBlocks: blocks.count, agreeingSlots: values.count)
    }

    private static func pulse(_ samples: [Double]) -> Double? {
        let n = seconds * rate
        guard samples.count == n else { return nil }
        var boundary = 0.0, within = 0.0
        for i in 1..<n {
            let difference = abs(samples[i] - samples[i - 1])
            if i % rate == 0 { boundary += difference } else { within += difference }
        }
        guard within > 0, boundary / Double(seconds - 1) <= 3 * within / Double(seconds * (rate - 1)) else {
            return nil
        }
        let mean = samples.reduce(0, +) / Double(n)
        let midpoint = Double(n - 1) / 2
        var xy = 0.0, xx = 0.0
        for i in 0..<n {
            let x = Double(i) - midpoint
            xy += x * (samples[i] - mean)
            xx += x * x
        }
        let slope = xy / xx
        let centered = samples.enumerated().map { Double($0.element) - mean - slope * (Double($0.offset) - midpoint) }
        // Lag range includes neighbours for peak testing. Publish only
        // interior 40...180 bpm candidates, never the search boundary.
        var correlations: [Double] = []
        for lag in 7...39 {
            var dot = 0.0, a = 0.0, b = 0.0
            for j in lag..<n {
                let x = centered[j], y = centered[j - lag]
                dot += x * y; a += x * x; b += y * y
            }
            correlations.append(a > 0 && b > 0 ? dot / sqrt(a * b) : 0)
        }
        guard let strongest = correlations.max(), strongest >= 0.75 else { return nil }
        for i in 1..<(correlations.count - 1) {
            let value = correlations[i]
            let bpm = 1500.0 / Double(7 + i)
            if (40.0...180.0).contains(bpm), value >= 0.75,
               value >= 0.9 * strongest, value > correlations[i - 1],
               value >= correlations[i + 1] { return bpm }
        }
        return nil
    }
}
