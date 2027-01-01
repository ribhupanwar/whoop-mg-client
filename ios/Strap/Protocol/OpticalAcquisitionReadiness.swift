import Foundation

/// Bounded route-local structural calibration prerequisites. Numeric sources,
/// detector selectors, ADC offsets and ranges are not wavelength identities
/// or intensity calibration. No ratios, SpO2, HR or RR are calculated here.
struct V20AcquisitionReadiness: Equatable, Codable {
    struct Configuration: Equatable, Codable {
        let afe: UInt8
        let collection: UInt8
        let flags: UInt8
        // Only the fourth block is affected by the writer's header bit 0.
        // Optional so old persisted diagnostics decode without inventing identity.
        let writerFallbackRouteRaw: Bool?
        let sourceA: UInt8
        let driveA: UInt16
        let sourceB: UInt8
        let driveB: UInt16
        let detector: UInt8
        let range: UInt32
        let offset: Int16

        var activeSourcePattern: [UInt8] {
            var sources = Set<UInt8>()
            if driveA != 0 { sources.insert(sourceA) }
            if driveB != 0 { sources.insert(sourceB) }
            return sources.sorted()
        }
    }

    struct SlotObservation: Equatable, Codable {
        let slot: Int
        let configuration: Configuration
        let sampleCount: Int
        let invalidSamples: Int
        let railSamples: Int
        let flatline: Bool
        let cleanDriven25Hz: Bool
    }

    struct PairRun: Equatable, Codable {
        let firstSlot: Int
        let secondSlot: Int
        let firstConfiguration: Configuration
        let secondConfiguration: Configuration
        let seconds: Int
    }

    private(set) var observedFrames = 0
    private(set) var nonMonotonicFrames = 0
    private(set) var framesWithDifferentActiveSourcePatterns = 0
    private(set) var framesWithSameDetectorPair = 0
    private(set) var equalWaveformPairObservations = 0
    private(set) var framesWithTenSecondPair = 0
    private(set) var longestPairSeconds = 0
    private(set) var latestSlots: [SlotObservation] = []
    private(set) var latestUnix: UInt32?
    private var lastHeader: BandRecordHeader?
    private var runs: [PairRun] = []

    var currentPairSeconds: Int { runs.map(\.seconds).max() ?? 0 }

    /// Preserve cumulative observations, but do not bridge a known transport
    /// interruption. Retain the last accepted header for monotonicity.
    mutating func interruptStream() {
        runs.removeAll()
    }

    mutating func record(_ record: Gen5V20Record) {
        observedFrames += 1
        let header = record.header
        if let last = lastHeader {
            // Any repeated or late epoch interrupts current readiness.
            // This is not the archive's exact-deduplication or conflict ledger.
            if header.unix <= last.unix {
                nonMonotonicFrames += 1
                runs.removeAll()
                return
            }
            if UInt64(header.unix) != UInt64(last.unix) + 1
                || header.recordIndex != (last.recordIndex &+ 1)
                || header.subsecQ15 != last.subsecQ15 {
                runs.removeAll()
            }
        }
        lastHeader = header
        latestUnix = header.unix
        latestSlots.removeAll(keepingCapacity: true)
        var clean: [(slot: Int, key: Configuration, samples: [Int32])] = []
        for (blockIndex, block) in record.blocks.prefix(5).enumerated() {
            for (detectorIndex, detector) in [block.detectorA, block.detectorB].enumerated() {
                let slot = blockIndex * 2 + detectorIndex
                let config = Configuration(afe: record.afePeripheral, collection: record.collectionConfiguration,
                    flags: block.flags, writerFallbackRouteRaw: record.referenceWriterFallbackRouteRaw(blockIndex: blockIndex),
                    sourceA: block.driveA == 0 ? 0 : block.sourceA, driveA: block.driveA,
                    sourceB: block.driveB == 0 ? 0 : block.sourceB, driveB: block.driveB,
                    detector: detector.selector, range: detector.range, offset: detector.offset)
                let values = detector.samples.compactMap { $0 }
                let valid = values.filter { (-524_288...524_287).contains($0) }
                let invalid = detector.samples.count - valid.count
                let rails = detector.saturatedSampleCount
                let eligible = record.sampleRateHz == 25 && record.blocks.count == 5
                    && !block.isDarkBlock && detector.samples.count == 25
                    && invalid == 0 && rails == 0 && !detector.isFlatline
                latestSlots.append(SlotObservation(slot: slot, configuration: config,
                    sampleCount: detector.samples.count, invalidSamples: invalid,
                    railSamples: rails, flatline: detector.isFlatline, cleanDriven25Hz: eligible))
                if eligible { clean.append((slot, config, values)) }
            }
        }
        var next: [PairRun] = []
        var differentSources = false
        for i in clean.indices {
            for j in (i + 1)..<clean.count {
                let a = clean[i], b = clean[j]
                guard a.slot / 2 != b.slot / 2,
                      a.key.activeSourcePattern != b.key.activeSourcePattern else { continue }
                differentSources = true
                // Same numeric detector selector; differing AFE offsets or
                // ranges are retained, not normalized into physical intensity.
                guard a.key.detector == b.key.detector else { continue }
                // Identical raw waveforms cannot provide an independent pair.
                guard a.samples != b.samples else {
                    equalWaveformPairObservations += 1
                    continue
                }
                let previous = runs.first {
                    $0.firstSlot == a.slot && $0.secondSlot == b.slot
                        && $0.firstConfiguration == a.key && $0.secondConfiguration == b.key
                }
                next.append(PairRun(firstSlot: a.slot, secondSlot: b.slot,
                    firstConfiguration: a.key, secondConfiguration: b.key,
                    seconds: (previous?.seconds ?? 0) + 1))
            }
        }
        runs = next
        if differentSources { framesWithDifferentActiveSourcePatterns += 1 }
        if !runs.isEmpty { framesWithSameDetectorPair += 1 }
        longestPairSeconds = max(longestPairSeconds, currentPairSeconds)
        // Ten seconds is the existing research ratio window minimum, not
        // proof of synchronized sample phase, quiet wear, or calibration.
        if currentPairSeconds >= 10 { framesWithTenSecondPair += 1 }
    }
}

/// Shared structural evidence for retained summaries and acquisition runs.
/// A clean shape is not a calibrated pulse, respiration or oxygen estimate.
struct V26StructuralQuality: Equatable {
    let hasRail: Bool
    let isFlatline: Bool
    let isStructural25Hz: Bool
    let morphologyRaw: UInt8

    // Preserve the existing conservative pulse/respiration prerequisite.
    // The firmware writes this assessment separately from the waveform.
    var isMorphologyEligible25Hz: Bool { isStructural25Hz && morphologyRaw == 1 }

    init(record: Gen5V26Record, waveform: Gen5V26Record.Reconstruction) {
        let rail = waveform.codes.contains { $0 == -524_288 || $0 == 524_287 }
        let flat = waveform.codes.first.map { first in waveform.codes.allSatisfy { $0 == first } } ?? true
        hasRail = rail
        isFlatline = flat
        morphologyRaw = record.morphologyByte
        isStructural25Hz = record.header.ppgSampleRateHz == 25 && waveform.codes.count == 25
            && waveform.firstAmbiguousIndex == nil && waveform.outOfRangeCount == 0
            && !rail && !flat
    }
}

/// V26 is one reconstructed waveform. Even an arbitrarily long structural
/// run cannot provide a simultaneous multi-wavelength calibration pair.
struct V26AcquisitionReadiness: Equatable {
    private(set) var observedFrames = 0
    private(set) var structuralFrames = 0
    private(set) var morphologyEligibleFrames = 0
    private(set) var morphologyCodeCounts: [UInt8: Int] = [:]
    private(set) var currentMorphologySeconds = 0
    private(set) var longestMorphologySeconds = 0
    private(set) var railFrames = 0
    private(set) var flatlineFrames = 0
    private(set) var nonMonotonicFrames = 0
    private(set) var currentSeconds = 0
    private(set) var longestSeconds = 0
    private var lastHeader: BandRecordHeader?
    private var previousState: UInt16?
    private var previousChannel: UInt16?

    mutating func record(_ record: Gen5V26Record) {
        observedFrames += 1
        morphologyCodeCounts[record.morphologyByte, default: 0] += 1
        let header = record.header
        if let last = lastHeader {
            if header.unix <= last.unix {
                nonMonotonicFrames += 1
                currentSeconds = 0
                currentMorphologySeconds = 0
                return
            }
            if UInt64(header.unix) != UInt64(last.unix) + 1
                || header.recordIndex != (last.recordIndex &+ 1)
                || header.subsecQ15 != last.subsecQ15
                || previousState != record.pipStateCounter
                || previousChannel != record.channelStateWord {
                currentSeconds = 0
                currentMorphologySeconds = 0
            }
        }
        lastHeader = header
        previousState = record.pipStateCounter
        previousChannel = record.channelStateWord
        let quality = V26StructuralQuality(record: record, waveform: record.reconstruction)
        if quality.hasRail { railFrames += 1 }
        if quality.isFlatline { flatlineFrames += 1 }
        guard quality.isStructural25Hz else {
            currentSeconds = 0
            currentMorphologySeconds = 0
            return
        }
        structuralFrames += 1
        currentSeconds += 1
        longestSeconds = max(longestSeconds, currentSeconds)
        if quality.isMorphologyEligible25Hz {
            morphologyEligibleFrames += 1
            currentMorphologySeconds += 1
            longestMorphologySeconds = max(longestMorphologySeconds, currentMorphologySeconds)
        } else {
            currentMorphologySeconds = 0
        }
    }
}
