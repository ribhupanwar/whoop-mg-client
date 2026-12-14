import Foundation

/// Timestamped native band sensor quality, wrist-contact, and cadence snapshot.
/// Never presents historical records as live when `observedAt` exceeds `maxAge`.
struct NativeSensorSnapshot: Equatable, Codable {
    static let unavailablePSNR = -128
    static let validCadenceRange = 0...250

    /// Latest observation across sources, for diagnostics only.
    let observedAt: Date
    let sampleObservedAt: Date?
    let contactObservedAt: Date?
    let sampleWearing: Bool?
    let source: String
    let wristContact: WristContactState
    let wristStateRaw: UInt16?
    /// Legacy signed diagnostic values, with the unavailable sentinel omitted.
    let psnrA: Int?
    let psnrB: Int?
    let signalQualityLogVariance: Double?
    let hrQualityFlags: Int?
    let stepCadenceSPM: Int?
    let activityClass: Int?
    let skinTempC: Double?
    let spo2CandidateRaw: Int?
    let spo2CandidateKind: Spo2CandidateKind
    var batteryVoltageMV: Int? = nil

    /// Raw R18 wire fields traced to the 50.41.1.0 writer. This does not
    /// establish sample firmware provenance or qualify a physiological unit.
    /// Keep the explicit signed sentinel and the original sample timestamp.
    struct WriterFields: Equatable, Codable {
        let byte97Raw: Int
        let unsigned98Raw: Int
        let unsigned99Raw: Int
        let signed100Raw: Int?
        let signed101Raw: Int?
        let statusWordsRaw: [Int?]
        let stateGroupsRaw: [Int]?

        var opticalStatusWords: [V18OpticalStatusWord?] {
            statusWordsRaw.map { V18OpticalStatusWord($0) }
        }
        var opticalSaturationAssessment: Bool? {
            V18OpticalStatusWord.saturationAssessment(opticalStatusWords)
        }
        var nonReportingCompatibleWordCount: Int {
            opticalStatusWords.enumerated().filter { index, word in
                guard let word, word.channelIndex == index else { return false }
                return word.writerNonReportingPatternCompatible
            }.count
        }
        var opticalMeanQuantizations: [V18OpticalMeanQuantization?] {
            [unsigned98Raw, unsigned99Raw].map { V18OpticalMeanQuantization($0) }
        }

        // Raw log-domain reference only; never used to qualify a metric.
        var opticalLogEvidence: [V18OpticalLogEvidence?] {
            [signed100Raw, signed101Raw].map { V18OpticalLogEvidence($0) }
        }

        init?(sample: V18Sample) {
            guard let aux = sample.auxiliaryDiagnostics,
                  let b97 = aux.rawByte(at: 97),
                  let b98 = aux.rawByte(at: 98),
                  let b99 = aux.rawByte(at: 99) else { return nil }
            byte97Raw = b97
            unsigned98Raw = b98
            unsigned99Raw = b99
            signed100Raw = sample.psnrB
            signed101Raw = sample.psnrA
            statusWordsRaw = [sample.statusWord, sample.statusWord1, sample.statusWord2]
            stateGroupsRaw = sample.sleepStateByte.map { byte in
                [0, 2, 4, 6].map { (byte >> $0) & 3 }
            }
        }
    }

    var writerFields: WriterFields? = nil

    var opticalRawA: Int? { psnrA.map { $0 & 0xFF } }
    var opticalRawB: Int? { psnrB.map { $0 & 0xFF } }

    var capacitiveTouch: Bool? {
        wristStateRaw.map { ($0 & 0x0001) != 0 }
    }

    var opticalReflectance: Bool? {
        wristStateRaw.map { ($0 & 0x0002) != 0 }
    }

    var onBodyPlacement: Bool? {
        wristStateRaw.map { ($0 & 0x0004) != 0 }
    }

    func isFresh(at now: Date = Date(), maxAge: TimeInterval = 600) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age >= 0 && age <= maxAge
    }

    private static func fresh(_ date: Date?, at now: Date, maxAge: TimeInterval) -> Bool {
        guard let date else { return false }
        let age = now.timeIntervalSince(date)
        return age >= 0 && age <= maxAge
    }

    func isSampleFresh(at now: Date = Date(), maxAge: TimeInterval = 600) -> Bool {
        Self.fresh(sampleObservedAt, at: now, maxAge: maxAge)
    }

    func isContactFresh(at now: Date = Date(), maxAge: TimeInterval = 600) -> Bool {
        Self.fresh(contactObservedAt, at: now, maxAge: maxAge)
    }

    /// V18 history can be delivered late. Never use receipt/contact time to
    /// make a stale measured cadence appear live, and never invent cadence.
    func recentStepCadence(at now: Date, connected: Bool, maxAge: TimeInterval = 15) -> Int? {
        guard connected, sampleWearing == true, wristContact != .offWrist,
              wristContact != .uncertain, isSampleFresh(at: now, maxAge: maxAge) else { return nil }
        return stepCadenceSPM
    }

    static func sanitizedPSNR(_ raw: Int?) -> Int? {
        guard let raw, raw != unavailablePSNR else { return nil }
        return raw
    }

    static func sanitizedCadence(_ raw: Int?) -> Int? {
        guard let raw, validCadenceRange.contains(raw) else { return nil }
        return raw
    }

    static func build(
        latestSample: V18Sample?,
        statusPacket: WhoopStatusPacket?,
        statusObservedAt: Date?,
        fallbackWristState: WristContactState,
        fallbackWristObservedAt: Date? = nil
    ) -> NativeSensorSnapshot? {
        let sampleDate = latestSample.map { Date(timeIntervalSince1970: TimeInterval($0.unix)) }
        let contactDate = [statusObservedAt, fallbackWristObservedAt].compactMap { $0 }.max()
        let observedAt: Date
        let source: String
        if let sampleDate, let contactDate {
            observedAt = max(sampleDate, contactDate)
            source = "V18 + StatusPacket"
        } else if let sampleDate {
            observedAt = sampleDate
            source = "V18"
        } else if let contactDate {
            observedAt = contactDate
            source = "StatusPacket"
        } else {
            return nil
        }

        let preferFallbackContact: Bool = {
            guard fallbackWristState != .unknown, let fallbackWristObservedAt else { return false }
            guard let statusObservedAt else { return true }
            return fallbackWristObservedAt > statusObservedAt
        }()
        let wristContact = preferFallbackContact ? fallbackWristState : (statusPacket?.contactState ?? fallbackWristState)
        let wristStateRaw = preferFallbackContact ? nil : statusPacket?.wristStateRaw
        let selectedContactDate = preferFallbackContact ? fallbackWristObservedAt
            : (statusPacket == nil ? fallbackWristObservedAt : statusObservedAt)
        return NativeSensorSnapshot(
            observedAt: observedAt,
            sampleObservedAt: sampleDate,
            contactObservedAt: selectedContactDate,
            sampleWearing: latestSample?.wearing,
            source: source,
            wristContact: wristContact,
            wristStateRaw: wristStateRaw,
            psnrA: sanitizedPSNR(latestSample?.psnrA),
            psnrB: sanitizedPSNR(latestSample?.psnrB),
            signalQualityLogVariance: latestSample?.signalQualityLogVariance,
            hrQualityFlags: latestSample?.hrQualityFlags,
            stepCadenceSPM: sanitizedCadence(latestSample?.stepCadence),
            activityClass: latestSample?.activityClass,
            skinTempC: latestSample?.skinTempC,
            spo2CandidateRaw: latestSample?.spo2CandidateRaw,
            spo2CandidateKind: latestSample?.spo2CandidateKind ?? .absent,
            batteryVoltageMV: statusPacket?.batteryMV,
            writerFields: latestSample.flatMap { WriterFields(sample: $0) }
        )
    }
}


/// Historical deep-record measurements, kept separate from 1 Hz biometrics.
/// Counts are received frames in this drain, including replay; latest means
/// newest band timestamp, not receipt time. Raw data remains in the capture.
struct NativeDeepTelemetry: Equatable {
    struct Motion: Equatable {
        let version: UInt8
        let unix: UInt32
        let accelerationSamples: Int
        let gyroSamples: Int
        let centeredAccelerationRMSG: Double
        let angularVelocityRMSDPS: Double
        let gyroRailSampleCount: Int?
        let accelRailSampleCount: Int?
        // Keep the raw zero placeholder for compatibility; a missing or
        // single-sample acceleration block is not measured centered motion.
        var qualifiedCenteredAccelerationRMSG: Double? {
            guard accelerationSamples > 1, accelRailSampleCount == 0,
                  centeredAccelerationRMSG.isFinite,
                  centeredAccelerationRMSG >= 0 else { return nil }
            return centeredAccelerationRMSG
        }
        var qualifiedAngularVelocityRMSDPS: Double? {
            guard gyroSamples > 0, gyroRailSampleCount == 0,
                  angularVelocityRMSDPS.isFinite else { return nil }
            return angularVelocityRMSDPS
        }
        let features: Gen5IMUBuffer.BlockFeatures?
        let rawMetadata: Gen5IMUBuffer.RawMetadata?

        init(_ record: Gen5IMUBuffer) {
            gyroRailSampleCount = record.gyroRailSampleCount
            accelRailSampleCount = record.accelRailSampleCount
            features = record.gyroRailSampleCount == 0 && record.accelRailSampleCount == 0 ? record.blockFeatures : nil
            rawMetadata = record.rawMetadata
            version = record.version
            unix = record.unix
            accelerationSamples = record.accelerationG.first?.count ?? 0
            gyroSamples = record.angularVelocityDPS.first?.count ?? 0
            // Remove per-axis mean (including static gravity); do not infer
            // cadence, sleep stages or orientation from one historical block.
            centeredAccelerationRMSG = Self.vectorRMS(record.accelerationG, centered: true)
            angularVelocityRMSDPS = Self.vectorRMS(record.angularVelocityDPS, centered: false)
        }

        static func vectorRMS(_ axes: [[Double]], centered: Bool) -> Double {
            guard let count = axes.first?.count, count > 0 else { return 0 }
            let sum = axes.reduce(0.0) { total, axis in
                let mean = centered ? axis.reduce(0, +) / Double(count) : 0
                return total + axis.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
            }
            return sqrt(sum / Double(count))
        }
    }

    struct Optical: Equatable {
        let unix: UInt32
        let bytes: Int
        let sampleRateHz: UInt16?
        let activeBlockCount: Int
        let distinctEmitterConfigs: Int

        init(
            unix: UInt32,
            bytes: Int,
            sampleRateHz: UInt16? = nil,
            activeBlockCount: Int = 0,
            distinctEmitterConfigs: Int = 0
        ) {
            self.unix = unix
            self.bytes = bytes
            self.sampleRateHz = sampleRateHz
            self.activeBlockCount = activeBlockCount
            self.distinctEmitterConfigs = distinctEmitterConfigs
        }
    }

    struct Tagged: Equatable {
        let unix: UInt32
        let tag: UInt8
        let known: Bool
        let queuedChannel: UInt8?
        let queuedSampleCount: Int?
        let firstAmbiguousIndex: Int?
        let queuedPackedMetadata: UInt16?
        let windowCount: Int?
        let embeddedUnix: UInt32?
        let accelSamplesPerAxis: Int?
        let accelCenteredRMSG: Double?
        let motionDeltaRaw: Double?
        let channelStateRaw: UInt16?
        let primaryFlagsRaw: UInt8?
        let ambiguousWindowCount: Int?
        // Bounded latest-record comparison, never a provenance or metric assertion.
        var writerComparison: Gen5V22FirmwareStaticEvidence? = nil
        // Preserve the reference-evidence API without maintaining a second copy.
        var firmwareReferenceEvidence: Gen5V22FirmwareStaticEvidence? { writerComparison }
    }

    struct PIP: Equatable {
        let unix: UInt32
        let sampleRateHz: Int
        let pipStateCounter: UInt16
        let channelStateWord: UInt16
        let primaryFlagsByte: UInt8
        let morphologyByte: UInt8
        let deltaCount: Int
        let deltaRMSADC: Double?
        let firstADC: Int32
        let accelerationDeltaG: Double?
        let reconstructedCount: Int
        let firstAmbiguousIndex: Int?
        let outOfRangeCount: Int
        let unambiguousPrefixCount: Int
        let railCodeCount: Int
        let isFlatline: Bool
        let clean25HzWaveform: Bool
        let writerStateFieldCompatible: Bool
        let alignedTailByte: UInt8

        init(_ record: Gen5V26Record) {
            unix = record.header.unix
            sampleRateHz = record.header.ppgSampleRateHz
            pipStateCounter = record.pipStateCounter
            channelStateWord = record.channelStateWord
            primaryFlagsByte = record.primaryFlagsByte
            morphologyByte = record.morphologyByte
            deltaCount = record.opticalDeltas.count
            let squares = record.opticalDeltas.reduce(0.0) { total, value in
                total + Double(value) * Double(value)
            }
            deltaRMSADC = deltaCount > 0 ? sqrt(squares / Double(deltaCount)) : nil
            firstADC = record.firstSampleADC
            accelerationDeltaG = record.accelDeltaG
            let decoded = record.reconstruction
            reconstructedCount = decoded.codes.count
            firstAmbiguousIndex = decoded.firstAmbiguousIndex
            outOfRangeCount = decoded.outOfRangeCount
            unambiguousPrefixCount = decoded.unambiguousPrefixCount
            railCodeCount = decoded.railCodeCount
            isFlatline = decoded.isFlatline
            clean25HzWaveform = record.isClean25HzWaveform
            writerStateFieldCompatible = record.writerStateFieldCompatible
            alignedTailByte = record.alignedTailByte
        }
    }

    /// Research-only summary of decoded R16 raw / R17 filtered ECG packets and
    /// `NativeECGStatus` headers. Uncalibrated; never promotes raw words into
    /// overnight HRV, RHR, or clinical ECG interpretations.
    struct ECGSummary: Equatable {
        let revision: UInt8
        let unix: UInt32
        let sampleCount: Int
        let leadSlotCount: Int
        let qualityCode: UInt8
        let electrodePresent: Bool
        let classifierCode: UInt8
        let classifierState: UInt8
        let progressRaw: UInt8
        let hasCompletedProgress: Bool
        let hasCandidateRhythmVerdict: Bool
        let unreadableReasons: [String]
        let averageHR: UInt8
        // The examined R16 writer skips inner byte 20. Only R17 assigns it.
        let liveHR: UInt8?
        let statusByte20Raw: UInt8
        let heartKeyStressRaw: UInt8
        let variabilityRaw: UInt16?
        let variabilityCandidateMatches: Bool?

        init(
            revision: UInt8,
            unix: UInt32,
            sampleCount: Int,
            leadSlotCount: Int,
            status: NativeECGStatus,
            variabilityCandidateMatches: Bool?
        ) {
            self.revision = revision
            self.unix = unix
            self.sampleCount = sampleCount
            self.leadSlotCount = leadSlotCount
            self.qualityCode = status.qualityCode
            self.electrodePresent = status.presence
            self.classifierCode = status.classifierCode
            self.classifierState = status.classifierState
            self.progressRaw = status.progressRaw
            self.hasCompletedProgress = status.hasCompletedProgress
            self.hasCandidateRhythmVerdict = status.hasCandidateRhythmVerdict
            self.unreadableReasons = status.unreadableReasons
            self.averageHR = status.hrRelatedRaw
            self.statusByte20Raw = status.additionalHRRaw
            self.liveHR = revision == 17 ? status.additionalHRRaw : nil
            self.heartKeyStressRaw = status.heartKeyStressRaw
            self.variabilityRaw = status.variabilityRaw
            self.variabilityCandidateMatches = variabilityCandidateMatches
        }
    }

    private(set) var respiratoryEvidence = V26RespiratoryEvidence()
    private(set) var v20RespiratoryEvidence = V20OpticalRespiratoryEvidence()
    private(set) var pulseEvidence = V26PulseEvidence()
    private(set) var rhythm = IMURhythmWindow()
    private(set) var rawECGFrames = 0
    private(set) var filteredECGFrames = 0
    private(set) var rawECGSampleCount: Int?
    private(set) var rawECGLeadCount: Int?
    private(set) var ecgSummary: ECGSummary?
    private(set) var opticalQuality = Gen5V20DrainQuality()
    private(set) var opticalPulseEvidence = V20MultiChannelPulseEvidence()
    var v20Frames: Int { opticalQuality.frames }
    private(set) var imuFrames = 0
    private(set) var v22Frames = 0
    private(set) var pipReferenceOverlap = PIPReferenceOverlap()
    private(set) var unknownV22Frames = 0
    private(set) var v26Frames = 0
    private(set) var v26Non25HzFrames = 0
    var hasAnyRecords: Bool {
        rawECGFrames > 0 || filteredECGFrames > 0 || v20Frames > 0 || imuFrames > 0 || v22Frames > 0 || v26Frames > 0
    }
    private(set) var optical: Optical?
    private(set) var motion: Motion?
    private(set) var tagged: Tagged?
    private(set) var pip: PIP?

    /// Called only for validated historical frame routes. Returns true for
    /// recognized deep records (including unresolved v22 tags).
    mutating func ingest(_ inner: [UInt8]) -> Bool {
        // Reference-only comparison across two exact historical wire shapes.
        // No routing, deduplication, persistence or scoring decision uses it.
        pipReferenceOverlap.record(inner)
        if let record = MGRawECGPacket.decodeVerifiedInner(inner) {
            rawECGFrames += 1
            rawECGSampleCount = record.samples.count
            rawECGLeadCount = record.leadI.count
            if ecgSummary.map({ record.strapSeconds >= $0.unix }) ?? true {
                ecgSummary = ECGSummary(
                    revision: 16,
                    unix: record.strapSeconds,
                    sampleCount: record.samples.count,
                    leadSlotCount: record.leadI.count,
                    status: record.status,
                    variabilityCandidateMatches: nil
                )
            }
        } else if let record = MGEcgPacket.decodeVerifiedInner(inner) {
            filteredECGFrames += 1
            if let status = record.status,
               ecgSummary.map({ record.strapSeconds >= $0.unix }) ?? true {
                let candidateMatch = record.samples.count >= 30 ? record.variabilityCandidate().matches : nil
                ecgSummary = ECGSummary(
                    revision: 17,
                    unix: record.strapSeconds,
                    sampleCount: record.samples.count,
                    leadSlotCount: 0,
                    status: status,
                    variabilityCandidateMatches: candidateMatch
                )
            }
        } else if let record = Gen5V26Record.decode(inner) {
            v26Frames += 1
            if record.header.ppgSampleRateHz != 25 {
                v26Non25HzFrames += 1
            }
            pulseEvidence.ingest(record)
            respiratoryEvidence.ingest(record)
            if pip.map({ record.header.unix >= $0.unix }) ?? true {
                pip = PIP(record)
            }
        } else if let record = Gen5IMUBuffer.decode(inner) {
            imuFrames += 1
            rhythm.ingest(record)
            if motion.map({ record.unix >= $0.unix }) ?? true {
                motion = Motion(record)
            }
        } else if let record = Gen5V20Record.decode(inner) {
            opticalQuality.record(record)
            opticalPulseEvidence.ingest(record)
            v20RespiratoryEvidence.ingest(record)
            if optical.map({ record.header.unix >= $0.unix }) ?? true {
                let nonEmptyBlocks = record.blocks.filter {
                    !$0.detectorA.samples.isEmpty || !$0.detectorB.samples.isEmpty
                }
                let distinctEmitters = Set(nonEmptyBlocks.map {
                    "\($0.sourceA):\($0.driveA):\($0.sourceB):\($0.driveB)"
                }).count
                optical = Optical(
                    unix: record.header.unix,
                    bytes: record.rawBody.count,
                    sampleRateHz: record.sampleRateHz,
                    activeBlockCount: nonEmptyBlocks.count,
                    distinctEmitterConfigs: distinctEmitters
                )
            }
        } else if let record = Gen5V22Record.decode(inner) {
            v22Frames += 1
            if !record.hasKnownLayout { unknownV22Frames += 1 }
            if tagged.map({ record.header.unix >= $0.unix }) ?? true {
                let queued = record.queuedOptical
                let fields = record.taggedFields
                let accelRMSG = fields.flatMap { f -> Double? in
                    guard f.accelerationAxesG.count == 3,
                          let count = f.accelerationAxesG.first?.count, count > 0 else { return nil }
                    return Motion.vectorRMS(f.accelerationAxesG, centered: true)
                }
                tagged = Tagged(
                    unix: record.header.unix,
                    tag: record.tag,
                    known: record.hasKnownLayout,
                    queuedChannel: queued?.channel,
                    queuedSampleCount: queued?.sampleBits.count,
                    firstAmbiguousIndex: queued?.firstAmbiguousIndex,
                    queuedPackedMetadata: queued?.packedMetadata,
                    windowCount: fields?.windows.count,
                    embeddedUnix: fields?.embeddedUnix,
                    accelSamplesPerAxis: fields?.accelerationAxesG.first?.count,
                    accelCenteredRMSG: accelRMSG,
                    motionDeltaRaw: fields?.motionDeltaRaw,
                    channelStateRaw: fields?.channelStateRaw,
                    primaryFlagsRaw: fields?.primaryFlagsRaw,
                    ambiguousWindowCount: fields?.windows.filter { $0.firstAmbiguousIndex != nil }.count,
                    writerComparison: Gen5V22FirmwareStaticEvidence.compareRawLayout(inner)
                )
            }
        } else {
            return false
        }
        return true
    }
}
