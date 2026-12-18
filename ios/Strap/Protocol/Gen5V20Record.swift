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
        /// Leading channel flags, not the next channel's first byte.
        let flags: UInt8
        /// #525: reserved byte; LED drive words describe shared illumination.
        let reserved: UInt8 = 0

        /// Zero emitter drive; preserve raw ambient/dark samples.
        var isDarkBlock: Bool { driveA == 0 && driveB == 0 }
        /// The LED drive words describe the shared illumination, not the detector paths.
        /// A zero-drive block is a dark/background reference, not an independent pulse vote.
        var hasActiveIllumination: Bool { driveA > 0 || driveB > 0 }
        /// Descriptor current units reported by OpenStrap; not physiological calibration.
        var driveAMicroamps: Int { Int(driveA) * 10 }
        var driveBMicroamps: Int { Int(driveB) * 10 }
    }

    static let version = 20
    static let innerLength = 2128
    static let numBlocks = 5
    static let blockLength = 422
    // Leading channel flags; sample count follows at +1.
    static let bodyStart = 17

    let header: BandRecordHeader
    let rawBody: [UInt8]
    let sampleRateHz: UInt16?
    let blocks: [Block]
    let afePeripheral: UInt8
    let collectionConfiguration: UInt8
    let padding: UInt8

    /// Legacy accessor for bit 0 of the fourth block's leading flags.
    /// This is NOT the reference writer's header routing flag. Preserve
    /// the raw block-local observation separately for compatibility.
    var fourthBlockFallbackMarkerRaw: Bool? {
        guard blocks.count == Self.numBlocks else { return nil }
        return blocks[3].flags & 0x01 != 0
    }

    /// Pinned R20 writer uses inner header bit 0 to select fourth-block
    /// sample routing. Block-local leading flags are independent metadata.
    /// This is a numeric route observation, not physical wavelength identity.
    func referenceWriterFallbackRouteRaw(blockIndex: Int) -> Bool? {
        guard blockIndex == 3, blocks.count == Self.numBlocks else { return nil }
        return header.flags & 1 != 0
    }

    /// Writer 0x4f67a/0x4f686 marks an alternate fourth-block source.
    /// Preserve this independently of per-block flags; no wavelength claim.
    var writerFallbackRouteRaw: Bool { (header.flags & 1) != 0 }

    /// Zero configured emitter drive is a dark/ambient candidate, not
    /// independent evidence of an illuminated PPG channel. Keep those raw
    /// samples and their quality counters; require a driven clean slot for
    /// the feature provider's clean 25 Hz channel claim.
    struct Clean25HzCoverage: Equatable {
        var drivenSlots = 0
        var drivenBlocks = 0
        var darkSlots = 0
        // Counts clean driven configurations, not physical wavelengths.
        var drivenEmitterConfigurations = 0
    }

    /// Structural signal-quality evidence only, not an assertion of
    /// wavelength identity, independent physiological agreement, or SpO2.
    var clean25HzCoverage: Clean25HzCoverage {
        var coverage = Clean25HzCoverage()
        guard sampleRateHz == 25 else { return coverage }
        var drivenConfigurations = Set<String>()
        for block in blocks {
            let count = [block.detectorA, block.detectorB].filter { detector in
                detector.samples.count == 25 && detector.samples.allSatisfy { $0 != nil }
                    && detector.saturatedSampleCount == 0 && !detector.isFlatline
            }.count
            if block.isDarkBlock {
                coverage.darkSlots += count
            } else {
                coverage.drivenSlots += count
                if count > 0 {
                    coverage.drivenBlocks += 1
                    // Disabled emitters cannot distinguish two illuminated
                    // configurations solely by their unused source selectors.
                    let sourceA = block.driveA == 0 ? UInt8(0) : block.sourceA
                    let sourceB = block.driveB == 0 ? UInt8(0) : block.sourceB
                    drivenConfigurations.insert("\(sourceA):\(block.driveA):\(sourceB):\(block.driveB)")
                }
            }
        }
        coverage.drivenEmitterConfigurations = drivenConfigurations.count
        return coverage
    }

    var hasCleanDriven25HzChannel: Bool {
        clean25HzCoverage.drivenSlots > 0
    }

    static func decode(_ bytes: [UInt8]) -> Gen5V20Record? {
        decodeBody(bytes, packetType: 0x2F)
    }

    /// Reference-derived Type-43/R20 route, for independently CRC-verified
    /// data notifications only. Explicit entry point: never admit live data
    /// to the existing historical decoder, archive, or nightly consumers.
    static func decodeLive(_ bytes: [UInt8]) -> Gen5V20Record? {
        decodeBody(bytes, packetType: 0x2B)
    }

    private static func decodeBody(_ bytes: [UInt8], packetType: UInt8) -> Gen5V20Record? {
        guard bytes.count == innerLength, bytes[0] == packetType,
              bytes[1] == version else { return nil }
        func u16(_ index: Int) -> UInt16 {
            UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
        }
        func u32(_ index: Int) -> UInt32 {
            UInt32(u16(index)) | UInt32(u16(index + 2)) << 16
        }

        let header = BandRecordHeader(version: Int(bytes[1]), flags: Int(bytes[2]),
            recordIndex: u32(3), unix: u32(7), subsecQ15: Int(u16(11)))
        var blocks: [Block] = []
        for index in 0..<numBlocks {
            let start = bodyStart + index * blockLength
            let count = Int(bytes[start + 1])
            guard count <= 50 else { return nil }
            func detector(metadata: Int, data: Int) -> Detector {
                let samples: [Int32?] = (0..<count).map { index in
                    let sample = Int32(bitPattern: u32(data + index * 4))
                    return (-524_288...524_287).contains(sample) ? sample : nil
                }
                return Detector(selector: bytes[metadata], range: u32(metadata + 1),
                                offset: Int16(bitPattern: u16(metadata + 5)), samples: samples)
            }
            blocks.append(Block(sourceA: bytes[start + 2], driveA: u16(start + 3),
                                sourceB: bytes[start + 5], driveB: u16(start + 6),
                                detectorA: detector(metadata: start + 8, data: start + 22),
                                detectorB: detector(metadata: start + 15, data: start + 222),
                                flags: bytes[start]))
        }
        let rate = u16(15)
        return Gen5V20Record(header: header, rawBody: Array(bytes[13...]),
                             sampleRateHz: rate == 0 ? nil : rate, blocks: blocks,
                             afePeripheral: bytes[13], collectionConfiguration: bytes[14],
                             padding: bytes[2127])
    }
}

/// Counts frame observations within a drain, including any repeated records.
struct Gen5V20DrainQuality: Equatable, Codable {
    private(set) var frames = 0
    private(set) var declaredSamples = 0
    private(set) var validSamples = 0
    private(set) var emptyDetectorSlots = 0
    private(set) var invalidSamples = 0
    private(set) var saturatedSamples = 0
    private(set) var flatlineSlots = 0
    private(set) var darkActiveBlocks = 0

    /// Quality coverage uses declared detector samples, not fixed 50-sample
    /// capacity: padding is not a valid optical observation.
    var validSampleFraction: Double? {
        guard declaredSamples > 0 else { return nil }
        return Double(validSamples) / Double(declaredSamples)
    }

    mutating func record(_ frame: Gen5V20Record) {
        frames += 1
        for block in frame.blocks {
            if block.isDarkBlock && (!block.detectorA.samples.isEmpty || !block.detectorB.samples.isEmpty) {
                darkActiveBlocks += 1
            }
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
    struct Candidate: Equatable, Codable {
        let endUnix: UInt32
        let bpm: Double
        let agreeingBlocks: Int
        let agreeingSlots: Int
    }
    private struct Configuration: Equatable {
        // AFE identity, collection settings and channel flags can change
        // without changing the numeric emitter or detector selectors.
        let afePeripheral: UInt8
        let collectionConfiguration: UInt8
        let blockFlagsRaw: UInt8
        let writerFallbackRouteRaw: Bool?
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

    /// Used only by the live route on malformed input or transport interruption.
    /// Keep aggregate totals, but never retain the old candidate or waveform.
    mutating func interruptLiveStream() {
        resetWindow()
        lastHeader = nil
        lastAccepted = nil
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
                // An ambient/dark detector can be nonflat and periodic, but
                // must not supply a second illuminated-block pulse vote.
                // Once a slot loses eligibility, do not restart it mid-window.
                guard !block.isDarkBlock else {
                    slots[slotIndex] = nil
                    continue
                }
                let configuration = Configuration(afePeripheral: record.afePeripheral,
                    collectionConfiguration: record.collectionConfiguration, blockFlagsRaw: block.flags,
                    writerFallbackRouteRaw: record.referenceWriterFallbackRouteRaw(blockIndex: index),
                    sourceA: block.sourceA, driveA: block.driveA,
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

/// Explicit reset-reason diagnostics for optical respiratory modulation burst formation.
struct OpticalBurstResetCounters: Codable, Equatable {
    var nonMonotonicTimestampDrops = 0
    var timestampGapResets = 0
    var recordIndexDiscontinuityResets = 0
    var subsecondMismatchResets = 0
    var sampleRateResets = 0
    var channelOrConfigChangeResets = 0
    var qualityGateResets = 0

    var totalResets: Int {
        timestampGapResets
            + recordIndexDiscontinuityResets
            + subsecondMismatchResets
            + sampleRateResets
            + channelOrConfigChangeResets
            + qualityGateResets
    }
}

/// Bounded multi-block 25 Hz optical respiratory modulation (RIIV baseline & RIAV amplitude)
/// across clean consecutive V20 frames. Uses strictly validated `sampleRateHz == 25` slots with
/// nonzero emitter drive, zero ADC-rail saturation, zero flatlines, and stable
/// emitter configuration over 40s bursts.
/// Remains an evidence candidate; never replaces protected `Respiration.estimate` formulas.
struct V20OpticalRespiratoryEvidence: Equatable {
    static let seconds = 40
    static let rate = 25

    struct Candidate: Codable, Equatable {
        let endUnix: UInt32
        let breathsPerMinute: Double
        let agreeingSlots: Int
        let agreeingBlocks: Int
        let intensityConcentration: Double
        let amplitudeConcentration: Double
    }

    private struct Configuration: Equatable {
        // AFE identity, collection settings and channel flags can change
        // without changing the numeric emitter or detector selectors.
        let afePeripheral: UInt8
        let collectionConfiguration: UInt8
        let blockFlagsRaw: UInt8
        let writerFallbackRouteRaw: Bool?
        let sourceA: UInt8
        let driveA: UInt16
        let sourceB: UInt8
        let driveB: UInt16
        let selector: UInt8
        let range: UInt32
        let offset: Int16
    }

    private struct SlotSeries: Equatable {
        let configuration: Configuration
        var intensityPerSecond: [Double] = []
        var amplitudePerSecond: [Double] = []
    }

    private var slots: [SlotSeries?] = Array(repeating: nil, count: 10)
    private var lastHeader: BandRecordHeader?
    private var secondsInWindow = 0
    private(set) var attemptedWindows = 0
    private(set) var acceptedWindows = 0
    private(set) var rejectedNon25HzFrames = 0
    private(set) var resetCounters = OpticalBurstResetCounters()
    private(set) var lastAccepted: Candidate?
    private(set) var acceptedBursts: [Candidate] = []

    private mutating func resetWindow() {
        slots = Array(repeating: nil, count: 10)
        secondsInWindow = 0
    }

    mutating func ingest(_ record: Gen5V20Record) {
        let header = record.header
        if let previous = lastHeader {
            guard header.unix > previous.unix else {
                resetCounters.nonMonotonicTimestampDrops += 1
                return
            }
            var hadDiscontinuity = false
            if UInt64(header.unix) != UInt64(previous.unix) + 1 {
                if secondsInWindow > 0 { resetCounters.timestampGapResets += 1 }
                hadDiscontinuity = true
            }
            if header.recordIndex != (previous.recordIndex &+ 1) {
                if secondsInWindow > 0 { resetCounters.recordIndexDiscontinuityResets += 1 }
                hadDiscontinuity = true
            }
            if header.subsecQ15 != previous.subsecQ15 {
                if secondsInWindow > 0 { resetCounters.subsecondMismatchResets += 1 }
                hadDiscontinuity = true
            }
            if hadDiscontinuity {
                resetWindow()
            }
        }
        lastHeader = header
        guard record.sampleRateHz == 25 else {
            rejectedNon25HzFrames += 1
            if secondsInWindow > 0 { resetCounters.sampleRateResets += 1 }
            resetWindow()
            return
        }
        guard record.blocks.count == 5 else {
            if secondsInWindow > 0 { resetCounters.qualityGateResets += 1 }
            resetWindow()
            return
        }

        var hadConfigChange = false
        var hadSlotQualityFailure = false
        secondsInWindow += 1
        for (blockIdx, block) in record.blocks.enumerated() {
            for (detIdx, detector) in [block.detectorA, block.detectorB].enumerated() {
                let slotIndex = blockIdx * 2 + detIdx
                // Zero emitter drive is ambient control evidence, not a
                // physiological RIIV/RIAV source. Preserve the raw record,
                // but invalidate this slot for the rest of the burst.
                guard !block.isDarkBlock else {
                    if slots[slotIndex] != nil { hadConfigChange = true }
                    slots[slotIndex] = nil
                    continue
                }
                let configuration = Configuration(
                    afePeripheral: record.afePeripheral,
                    collectionConfiguration: record.collectionConfiguration,
                    blockFlagsRaw: block.flags,
                    writerFallbackRouteRaw: record.referenceWriterFallbackRouteRaw(blockIndex: blockIdx),
                    sourceA: block.sourceA,
                    driveA: block.driveA,
                    sourceB: block.sourceB,
                    driveB: block.driveB,
                    selector: detector.selector,
                    range: detector.range,
                    offset: detector.offset
                )
                let clean = detector.samples.compactMap { $0 }.map(Double.init)
                guard clean.count == Self.rate,
                      detector.samples.count == Self.rate,
                      detector.saturatedSampleCount == 0,
                      !detector.isFlatline else {
                    if slots[slotIndex] != nil { hadSlotQualityFailure = true }
                    slots[slotIndex] = nil
                    continue
                }
                let dcMean = clean.reduce(0, +) / Double(clean.count)
                let minVal = clean.min() ?? dcMean
                let maxVal = clean.max() ?? dcMean
                let acRange = maxVal - minVal
                guard acRange.isFinite, acRange > 0 else {
                    if slots[slotIndex] != nil { hadSlotQualityFailure = true }
                    slots[slotIndex] = nil
                    continue
                }
                if secondsInWindow == 1 {
                    slots[slotIndex] = SlotSeries(
                        configuration: configuration,
                        intensityPerSecond: [dcMean],
                        amplitudePerSecond: [acRange]
                    )
                } else if var existing = slots[slotIndex] {
                    if existing.configuration == configuration {
                        existing.intensityPerSecond.append(dcMean)
                        existing.amplitudePerSecond.append(acRange)
                        slots[slotIndex] = existing
                    } else {
                        hadConfigChange = true
                        slots[slotIndex] = nil
                    }
                } else {
                    slots[slotIndex] = nil
                }
            }
        }
        if hadConfigChange { resetCounters.channelOrConfigChangeResets += 1 }
        if hadSlotQualityFailure { resetCounters.qualityGateResets += 1 }

        guard secondsInWindow == Self.seconds else { return }
        defer { resetWindow() }
        attemptedWindows += 1

        var slotCandidates: [(block: Int, bpm: Double, ic: Double, ac: Double)] = []
        for (slotIndex, slot) in slots.enumerated() {
            guard let slot,
                  slot.intensityPerSecond.count == Self.seconds,
                  slot.amplitudePerSecond.count == Self.seconds,
                  let a = Self.spectralPeak(slot.intensityPerSecond),
                  let b = Self.spectralPeak(slot.amplitudePerSecond),
                  a.bin == b.bin else { continue }
            let bpm = Double(a.bin) * 60.0 / Double(Self.seconds)
            slotCandidates.append((slotIndex / 2, bpm, a.concentration, b.concentration))
        }

        guard !slotCandidates.isEmpty else { return }
        let distinctBlocks = Set(slotCandidates.map(\.block))
        let rates = slotCandidates.map(\.bpm)
        guard let low = rates.min(), let high = rates.max(), high - low <= 1.5 else { return }

        let medianRPM = Stats.median(rates)
        let icMedian = Stats.median(slotCandidates.map(\.ic))
        let acMedian = Stats.median(slotCandidates.map(\.ac))
        let candidate = Candidate(
            endUnix: header.unix,
            breathsPerMinute: medianRPM,
            agreeingSlots: slotCandidates.count,
            agreeingBlocks: distinctBlocks.count,
            intensityConcentration: icMedian,
            amplitudeConcentration: acMedian
        )
        acceptedWindows += 1
        lastAccepted = candidate
        if acceptedBursts.last.map({ candidate.endUnix > $0.endUnix }) ?? true {
            acceptedBursts.append(candidate)
            if acceptedBursts.count > 128 { acceptedBursts.removeFirst() }
        }
    }

    private static func spectralPeak(_ values: [Double]) -> (bin: Int, concentration: Double)? {
        guard values.count == seconds else { return nil }
        let mean = values.reduce(0, +) / Double(seconds)
        let midpoint = Double(seconds - 1) / 2.0
        var cov = 0.0
        var energy = 0.0
        for j in values.indices {
            let t = Double(j) - midpoint
            cov += t * (values[j] - mean)
            energy += t * t
        }
        guard energy > 0 else { return nil }
        let slope = cov / energy
        var signal: [Double] = []
        signal.reserveCapacity(seconds)
        for j in values.indices {
            let detrended = values[j] - mean - slope * (Double(j) - midpoint)
            let taper = 0.5 - 0.5 * cos(2 * Double.pi * Double(j) / Double(seconds - 1))
            signal.append(detrended * taper)
        }
        var power = [Double](repeating: 0, count: 21)
        for k in 1...20 {
            var re = 0.0, im = 0.0
            for j in signal.indices {
                let phase = 2 * Double.pi * Double(k * j) / Double(seconds)
                re += signal[j] * cos(phase)
                im += signal[j] * sin(phase)
            }
            power[k] = re * re + im * im
        }
        let total = power.dropFirst().reduce(0, +)
        guard total.isFinite, total > 1e-9,
              let bin = (6...16).max(by: { power[$0] < power[$1] }),
              power[bin] > power[bin - 1], power[bin] >= power[bin + 1] else { return nil }
        let concentration = (power[bin - 1] + power[bin] + power[bin + 1]) / total
        guard concentration >= 0.65 else { return nil }
        return (bin, concentration)
    }
}
