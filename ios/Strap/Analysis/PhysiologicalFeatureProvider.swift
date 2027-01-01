import Foundation

/// Provenance revision identifier for multi-modal sensor features.
enum SensorRevision: String, Codable, Equatable, CaseIterable {
    case v16RawECG = "R16"
    case v17FilteredECG = "R17"
    case v18Biometric = "V18"
    case v20OpticalPPG = "V20"
    case v21HighFreqIMU = "V21"
    case v22TaggedTelemetry = "V22"
    case v26PIPWaveform = "V26"
    case type43LiveIMU = "Type43"
    case mixed = "Mixed"
}

enum FeatureArtifactStatus: String, Codable, Equatable {
    case clean
    case motionArtifact
    case opticalSaturation
    case flatline
    case electrodeOffBody
    case clockUnreliable
    case unsupportedSampleRate
    case missingData
}

enum FeatureCalibrationStatus: String, Codable, Equatable {
    case calibrated
    case validatedCandidate
    case uncalibratedRaw
    case calibrationBlocked
}

enum FeatureConfidence: String, Codable, Equatable {
    case high
    case moderate
    case low
    case unavailable
}

/// Centralized provenance-aware observation wrapper. Missing data remains
/// `value == nil` and `confidence == .unavailable` rather than substituting zero.
struct PhysiologicalFeature<Value: Equatable>: Equatable {
    let deviceID: String
    let archiveRevision: Int
    let observedAtUnix: Int?
    let revision: SensorRevision
    let physicalUnit: String
    let value: Value?
    let signalQuality: Double?
    let coverageFraction: Double
    let freshnessSeconds: Int?
    let artifactStatus: FeatureArtifactStatus
    let calibrationStatus: FeatureCalibrationStatus
    let confidence: FeatureConfidence

    static func unavailable(
        deviceID: String,
        archiveRevision: Int,
        revision: SensorRevision,
        physicalUnit: String,
        artifactStatus: FeatureArtifactStatus = .missingData,
        calibrationStatus: FeatureCalibrationStatus = .uncalibratedRaw
    ) -> PhysiologicalFeature<Value> {
        PhysiologicalFeature(
            deviceID: deviceID,
            archiveRevision: archiveRevision,
            observedAtUnix: nil,
            revision: revision,
            physicalUnit: physicalUnit,
            value: nil,
            signalQuality: nil,
            coverageFraction: 0,
            freshnessSeconds: nil,
            artifactStatus: artifactStatus,
            calibrationStatus: calibrationStatus,
            confidence: .unavailable
        )
    }
}

/// Centralized sensor-feature provider indexing verified historical and live
/// WHOOP streams under a single `(deviceID, archiveRevision, hydrationGeneration)`
/// boundary. Prevents cross-device, stale-generation, and cross-session mixing.
enum PhysiologicalFeatureProvider {
    static let maxRetainedSeconds = 72 * 3600

    struct V20SecondSummary: Equatable {
        let unix: Int
        let sampleRateHz: UInt16?
        let activeBlockCount: Int
        /// Clean, driven 25 Hz configurations; not a wavelength count.
        let distinctEmitterConfigs: Int
        let validFraction: Double?
        let saturatedSamples: Int
        let flatlineSlots: Int
        let hasClean25HzChannel: Bool
        var hasConflictingFrames: Bool = false

        var isConflictFreeClean25Hz: Bool {
            hasClean25HzChannel && !hasConflictingFrames
        }
    }

    struct V21SecondSummary: Codable, Equatable {
        let unix: Int
        let centeredAccelerationRMSG: Double
        let angularVelocityRMSDPS: Double
        let magnitudeVariationG: Double?
        let adjacentChangeRMSG: Double?
        let meanGravityXG: Double?
        let meanGravityYG: Double?
        let meanGravityZG: Double?
        let accelSampleCount: Int
        let gyroSampleCount: Int
        var hasConflictingFrames: Bool = false
        // Optional for decoding older persisted summaries. Only a raw replay
        // may qualify a legacy row; absence must not become a clean zero.
        var gyroRailSampleCount: Int? = nil
        // Additive cache fields. The existing combined features and RMS
        // remain unchanged; old records need raw replay to populate these.
        var accelRailSampleCount: Int? = nil
        var independentAccelerationFeatures: Gen5IMUBuffer.AccelerationFeatures? = nil

        var qualifiedAccelerationFeatures: Gen5IMUBuffer.AccelerationFeatures? {
            guard !hasConflictingFrames, accelSampleCount > 1, accelRailSampleCount == 0,
                  let evidence = independentAccelerationFeatures,
                  evidence.magnitudeVariationG.isFinite, evidence.magnitudeVariationG >= 0,
                  let adjacent = evidence.adjacentMagnitudeChangeRMSG,
                  adjacent.isFinite, adjacent >= 0 else { return nil }
            return evidence
        }

        var qualifiedCenteredAccelerationRMSG: Double? {
            // Match main's raw qualification: missing rail evidence is not zero.
            // Raw replay can upgrade a matching legacy cache row.
            guard !hasConflictingFrames, accelSampleCount > 1,
                  accelRailSampleCount == 0,
                  centeredAccelerationRMSG.isFinite,
                  centeredAccelerationRMSG >= 0 else { return nil }
            return centeredAccelerationRMSG
        }

        var qualifiedAngularVelocityRMSDPS: Double? {
            guard !hasConflictingFrames, gyroSampleCount > 0,
                  gyroRailSampleCount == 0, angularVelocityRMSDPS.isFinite else { return nil }
            return angularVelocityRMSDPS
        }

        static func from(frame: [UInt8]) -> V21SecondSummary? {
            guard let imu = Gen5IMUBuffer.decode(frame) else { return nil }
            let unix = Int(imu.unix)
            let accelRMS = NativeDeepTelemetry.Motion.vectorRMS(imu.accelerationG, centered: true)
            let gyroRMS = NativeDeepTelemetry.Motion.vectorRMS(imu.angularVelocityDPS, centered: false)
            let feat = imu.blockFeatures
            func axisMean(_ axisIndex: Int) -> Double? {
                guard imu.accelerationG.indices.contains(axisIndex), !imu.accelerationG[axisIndex].isEmpty else { return nil }
                let axis = imu.accelerationG[axisIndex]
                return axis.reduce(0, +) / Double(axis.count)
            }
            return V21SecondSummary(
                unix: unix,
                centeredAccelerationRMSG: accelRMS,
                angularVelocityRMSDPS: gyroRMS,
                magnitudeVariationG: feat?.magnitudeVariationG,
                adjacentChangeRMSG: feat?.adjacentMagnitudeChangeRMSG,
                meanGravityXG: axisMean(0),
                meanGravityYG: axisMean(1),
                meanGravityZG: axisMean(2),
                accelSampleCount: imu.accelerationG.first?.count ?? 0,
                gyroSampleCount: imu.angularVelocityDPS.first?.count ?? 0,
                hasConflictingFrames: false,
                gyroRailSampleCount: imu.gyroRailSampleCount,
                accelRailSampleCount: imu.accelRailSampleCount,
                independentAccelerationFeatures: imu.accelerationFeatures
            )
        }

        static func merge(_ existing: V21SecondSummary, with candidate: V21SecondSummary) -> V21SecondSummary {
            var left = existing
            var right = candidate
            left.hasConflictingFrames = false
            right.hasConflictingFrames = false
            // A legacy cache has no rail assessment. Matching raw-derived
            // values can be requalified without inventing a payload conflict.
            // When both assessments exist, a disagreement remains a conflict.
            let qualityDisagrees = left.gyroRailSampleCount != nil && right.gyroRailSampleCount != nil
                && left.gyroRailSampleCount != right.gyroRailSampleCount
            let accelQualityDisagrees = left.accelRailSampleCount != nil && right.accelRailSampleCount != nil
                && left.accelRailSampleCount != right.accelRailSampleCount
            // Main's rail-qualified cache can predate the independent feature.
            // Compare only two actually assessed, present feature values.
            let independentDisagrees = left.accelRailSampleCount == 0 && right.accelRailSampleCount == 0
                && left.independentAccelerationFeatures != nil && right.independentAccelerationFeatures != nil
                && left.independentAccelerationFeatures != right.independentAccelerationFeatures
            left.gyroRailSampleCount = nil
            right.gyroRailSampleCount = nil
            left.accelRailSampleCount = nil
            right.accelRailSampleCount = nil
            left.independentAccelerationFeatures = nil
            right.independentAccelerationFeatures = nil
            // Do not ignore changed posture merely because centered RMS is identical.
            let same = left == right && !qualityDisagrees && !accelQualityDisagrees && !independentDisagrees
            let conflicted = existing.hasConflictingFrames || candidate.hasConflictingFrames || !same
            let candidateScore = candidate.accelSampleCount + candidate.gyroSampleCount
            let existingScore = existing.accelSampleCount + existing.gyroSampleCount
            var winner = candidateScore > existingScore ? candidate : existing
            if same {
                // Matching legacy summaries may acquire either assessment
                // independently, without dropping the other or hiding a conflict.
                winner.gyroRailSampleCount = existing.gyroRailSampleCount ?? candidate.gyroRailSampleCount
                winner.accelRailSampleCount = existing.accelRailSampleCount ?? candidate.accelRailSampleCount
                // Never attach an unassessed feature to a different row's zero rail count.
                let prior = existing.accelRailSampleCount == 0 ? existing.independentAccelerationFeatures : nil
                let incoming = candidate.accelRailSampleCount == 0 ? candidate.independentAccelerationFeatures : nil
                winner.independentAccelerationFeatures = winner.accelRailSampleCount == 0 ? (prior ?? incoming) : nil
            }
            winner.hasConflictingFrames = conflicted
            return winner
        }
    }

    struct V22SecondSummary: Equatable {
        let unix: Int
        let tag: UInt8
        let hasKnownLayout: Bool
        let hasOpticalWindow: Bool
        let ambiguousOpticalWindows: Int
        let accelCenteredRMSG: Double?
        let motionDeltaRaw: Double?
        let channelStateRaw: UInt16?
        let primaryFlagsRaw: UInt8?
        var recordIndex: UInt32 = 0
        var subsecQ15: Int = 0
        var embeddedUnixRaw: UInt32? = nil
        var queuedChannelRaw: UInt8? = nil
        var queuedRetainedChannelRaw: Bool? = nil
        var hasConflictingFrames: Bool = false
        var isOpticalRingCopyOfR26: Bool = false
        var tag6AxisZeroCrossings: [Int]? = nil
        var tag6PeakJerkG: Double? = nil
    }

    // Tag/subversion/channel are numeric wire identities, not wavelengths
    // or claims of effective configuration, sample freshness, or calibration.
    struct V22LayoutKey: Hashable {
        let tag: UInt8
        let subversion: UInt8
        let queuedChannel: UInt8?

        init(_ record: Gen5V22Record) {
            tag = record.tag
            subversion = record.rawBody[1]
            queuedChannel = record.queuedOptical?.channel
        }

        fileprivate var sortKey: (Int, Int, Int) {
            (Int(tag), Int(subversion), queuedChannel.map(Int.init) ?? 256)
        }
    }

    struct V22LayoutEvidence: Equatable {
        var observedIdentities = 0
        var conflictingIdentities = 0
        var latestUnconflicted: V22SecondSummary?
        var strongestMotion: V22SecondSummary?
    }

    // Transient build-only deduplication using the archive's per-revision
    // record identity. Different layouts in distinct records at the same
    // second are expected; different bytes under one identity are not.
    private struct V22EvidenceAccumulator {
        struct Identity: Hashable {
            let unix: Int
            let subsecQ15: Int
            let index: UInt32
        }
        struct Observation {
            let record: Gen5V22Record
            var layouts: Set<V22LayoutKey>
            var conflicting = false
        }
        var observations: [Identity: Observation] = [:]

        mutating func ingest(_ record: Gen5V22Record) {
            let id = Identity(unix: Int(record.header.unix),
                              subsecQ15: record.header.subsecQ15,
                              index: record.header.recordIndex)
            let layout = V22LayoutKey(record)
            if var existing = observations[id] {
                if existing.record != record { existing.conflicting = true }
                existing.layouts.insert(layout)
                observations[id] = existing
            } else {
                observations[id] = Observation(record: record, layouts: [layout])
            }
        }

        private static func summary(_ record: Gen5V22Record) -> V22SecondSummary {
            let fields = record.taggedFields
            let queued = record.queuedOptical
            let motion = fields.flatMap { field -> Double? in
                guard field.accelerationAxesG.count == 3,
                      let count = field.accelerationAxesG.first?.count, count > 1,
                      field.accelerationAxesG.allSatisfy({ $0.count == count }) else { return nil }
                return NativeDeepTelemetry.Motion.vectorRMS(field.accelerationAxesG, centered: true)
            }
            let ambiguous = (fields?.windows.filter { $0.firstAmbiguousIndex != nil }.count ?? 0)
                + (queued?.firstAmbiguousIndex != nil ? 1 : 0)
            let isR26Copy = record.isOpticalRingCopyOfR26
            let tag6 = record.tag6WireFields
            let zeroCrossings = tag6?.axisZeroCrossings.map { [$0.x, $0.y, $0.z] }
            return V22SecondSummary(
                unix: Int(record.header.unix), tag: record.tag,
                hasKnownLayout: record.hasKnownLayout,
                hasOpticalWindow: !isR26Copy && (!(fields?.windows.isEmpty ?? true) || queued != nil),
                ambiguousOpticalWindows: isR26Copy ? 0 : ambiguous,
                accelCenteredRMSG: motion,
                motionDeltaRaw: fields?.motionDeltaRaw, channelStateRaw: fields?.channelStateRaw,
                primaryFlagsRaw: fields?.primaryFlagsRaw,
                recordIndex: record.header.recordIndex, subsecQ15: record.header.subsecQ15,
                embeddedUnixRaw: fields?.embeddedUnix,
                queuedChannelRaw: queued?.channel, queuedRetainedChannelRaw: queued?.isRetainedChannel,
                isOpticalRingCopyOfR26: isR26Copy,
                tag6AxisZeroCrossings: zeroCrossings,
                tag6PeakJerkG: tag6?.dynamicAccelPeakJerkG
            )
        }

        func finalize() -> (representatives: [Int: V22SecondSummary],
                            layouts: [Int: [V22LayoutKey: V22LayoutEvidence]]) {
            var layouts: [Int: [V22LayoutKey: V22LayoutEvidence]] = [:]
            // Stable order for out-of-order replays, including equal-motion ties.
            let ordered = observations.keys.sorted {
                ($0.unix, $0.subsecQ15, $0.index) < ($1.unix, $1.subsecQ15, $1.index)
            }
            for id in ordered {
                guard let observation = observations[id] else { continue }
                for key in observation.layouts {
                    var evidence = layouts[id.unix]?[key] ?? V22LayoutEvidence()
                    evidence.observedIdentities += 1
                    if observation.conflicting {
                        evidence.conflictingIdentities += 1
                    } else {
                        let row = Self.summary(observation.record)
                        evidence.latestUnconflicted = row
                        if let motion = row.accelCenteredRMSG,
                           motion >= (evidence.strongestMotion?.accelCenteredRMSG ?? -1) {
                            evidence.strongestMotion = row
                        }
                    }
                    layouts[id.unix, default: [:]][key] = evidence
                }
            }

            var representatives: [Int: V22SecondSummary] = [:]
            for (unix, seconds) in layouts {
                let keys = seconds.keys.sorted { $0.sortKey < $1.sortKey }
                let accepted = keys.compactMap { key -> V22LayoutEvidence? in
                    guard let evidence = seconds[key], evidence.conflictingIdentities == 0 else { return nil }
                    return evidence
                }
                // Preserve a measured tag-6 block even if optical or opaque
                // tags arrive later. If several distinct valid tag-6 blocks
                // occur in one second, use the largest observed motion so a
                // quiet block cannot erase measured movement.
                if let peak = accepted.compactMap(\.strongestMotion).max(by: {
                    let left = $0.accelCenteredRMSG ?? -1
                    let right = $1.accelCenteredRMSG ?? -1
                    if left != right { return left < right }
                    return ($0.subsecQ15, $0.recordIndex) < ($1.subsecQ15, $1.recordIndex)
                }) {
                    representatives[unix] = peak
                } else if let latest = accepted.compactMap(\.latestUnconflicted).max(by: {
                    if $0.hasKnownLayout != $1.hasKnownLayout { return !$0.hasKnownLayout }
                    return ($0.subsecQ15, $0.recordIndex) < ($1.subsecQ15, $1.recordIndex)
                }) {
                    representatives[unix] = latest
                } else if let key = keys.first {
                    // Received coverage is retained without exposing a
                    // conflicting payload as valid motion or optical evidence.
                    representatives[unix] = V22SecondSummary(
                        unix: unix, tag: key.tag, hasKnownLayout: false,
                        hasOpticalWindow: false, ambiguousOpticalWindows: 0,
                        accelCenteredRMSG: nil, motionDeltaRaw: nil,
                        channelStateRaw: nil, primaryFlagsRaw: nil,
                        hasConflictingFrames: true
                    )
                }
            }
            return (representatives, layouts)
        }
    }

    struct V26SecondSummary: Equatable {
        let unix: Int
        let sampleRateHz: Int
        let pipStateCounter: UInt16
        let deltaRMSADC: Double?
        let outOfRangeCount: Int
        let hasAmbiguousDeltas: Bool
        let accelDeltaG: Double?
        var hasConflictingFrames: Bool = false
        // Missing raw-shape evidence must never qualify a summary.
        var structuralWaveformQualified: Bool = false
        var morphologyRaw: UInt8? = nil
        var railCodeCount: Int? = nil
        var isFlatline: Bool? = nil
        var completeNonRailCodes: Bool? = nil
        var isStructural25Hz: Bool {
            structuralWaveformQualified && sampleRateHz == 25 && outOfRangeCount == 0
                && !hasAmbiguousDeltas && !hasConflictingFrames
                && railCodeCount == 0 && isFlatline == false && completeNonRailCodes == true
        }
        var isMorphologyEligible25Hz: Bool { isStructural25Hz && morphologyRaw == 1 }
        // Legacy consumers include respiratory qualification and quality
        // comparisons. Keep their existing gate, not the broader raw coverage.
        var isClean25Hz: Bool { isMorphologyEligible25Hz }
        var hasSaturationEvidence: Bool {
            outOfRangeCount > 0 || (railCodeCount ?? 0) > 0 || hasAmbiguousDeltas || hasConflictingFrames
        }

        static func from(record: Gen5V26Record) -> Self {
            let squares = record.opticalDeltas.reduce(0.0) { $0 + Double($1) * Double($1) }
            let rms = record.opticalDeltas.isEmpty ? nil : sqrt(squares / Double(record.opticalDeltas.count))
            let decoded = record.reconstruction
            let quality = V26StructuralQuality(record: record, waveform: decoded)
            return Self(unix: Int(record.header.unix), sampleRateHz: record.header.ppgSampleRateHz,
                pipStateCounter: record.pipStateCounter, deltaRMSADC: rms,
                outOfRangeCount: decoded.outOfRangeCount,
                hasAmbiguousDeltas: decoded.firstAmbiguousIndex != nil,
                accelDeltaG: record.accelDeltaG, structuralWaveformQualified: quality.isStructural25Hz,
                morphologyRaw: quality.morphologyRaw, railCodeCount: decoded.railCodeCount,
                isFlatline: decoded.isFlatline, completeNonRailCodes: decoded.hasCompleteNonRailCodes)
        }
    }

    struct ECGSecondSummary: Equatable {
        let unix: Int
        let revision: UInt8
        let qualityCode: UInt8
        let electrodePresent: Bool
        let progressRaw: UInt8
        let classifierCode: UInt8
        let sampleCount: Int
        let variabilityRaw: UInt16?
        let heartKeyStressRaw: UInt8
        var hasConflictingFrames: Bool = false
        var wireSignalShape: ECGWireSignalShape? = nil
        var unreadableFlagsRaw: UInt8? = nil

        // The whole record must be an eligible waveform observation; never
        // borrow contact or status bits from the other revision.
        private var isWaveformObservationEligible: Bool {
            !hasConflictingFrames && electrodePresent && wireSignalShape == .varying
                && unreadableFlagsRaw == 0 && progressRaw != 255
        }

        static func representative(raw: Self?, filtered: Self?, rawPayload: [UInt8]?,
                                   filteredPayload: [UInt8]?) -> Self? {
            if let filtered, !filtered.hasConflictingFrames {
                if let raw, raw.isWaveformObservationEligible,
                   raw.revision == 16, filtered.revision == 17,
                   raw.unix == filtered.unix,
                   filtered.wireSignalShape == .flatline || filtered.wireSignalShape == .empty,
                   let rawPayload, let filteredPayload,
                   rawPayload.count == 1572, filteredPayload.count == 228,
                   rawPayload[1] == 16, filteredPayload[1] == 17,
                   rawPayload[3..<24].elementsEqual(filteredPayload[3..<24]) {
                    // Matching record identity and all eleven raw status
                    // bytes. A filtered placeholder cannot hide the paired
                    // varying raw waveform. This is not clinical readability.
                    return raw
                }
                return filtered
            }
            if let raw, !raw.hasConflictingFrames { return raw }
            return filtered ?? raw
        }
    }

    /// Scoped query return for a single sleep epoch (e.g. 30-second window).
    struct SleepEpochFeatureQuery: Equatable {
        let staleOrMismatched: Bool
        let sleepSessionID: String
        let startUnix: Int
        let endUnixExclusive: Int
        let hrBPM: PhysiologicalFeature<Double>
        let rrMS: PhysiologicalFeature<[Int]>
        let imuMovementIntensityG: PhysiologicalFeature<Double>
        let imuAngularVelocityDPS: PhysiologicalFeature<Double>
        let v22MovementG: PhysiologicalFeature<Double>
        let opticalSignalQuality: PhysiologicalFeature<Double>
        let opticalRespiratoryRPM: PhysiologicalFeature<Double>
        let wearConfirmedFraction: PhysiologicalFeature<Double>
        let ecgQualityCode: PhysiologicalFeature<UInt8>
        var overlappingV20BurstEndUnix: [UInt32] = []
        var overlappingV26BurstEndUnix: [UInt32] = []

        static func mismatched(
            deviceID: String,
            archiveRevision: Int,
            sleepSessionID: String,
            startUnix: Int,
            endUnixExclusive: Int
        ) -> SleepEpochFeatureQuery {
            SleepEpochFeatureQuery(
                staleOrMismatched: true,
                sleepSessionID: sleepSessionID,
                startUnix: startUnix,
                endUnixExclusive: endUnixExclusive,
                hrBPM: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "bpm"),
                rrMS: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "ms"),
                imuMovementIntensityG: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "g"),
                imuAngularVelocityDPS: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "deg/s"),
                v22MovementG: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v22TaggedTelemetry, physicalUnit: "g"),
                opticalSignalQuality: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .mixed, physicalUnit: "ratio"),
                opticalRespiratoryRPM: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .mixed, physicalUnit: "rpm"),
                wearConfirmedFraction: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "ratio"),
                ecgQualityCode: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v17FilteredECG, physicalUnit: "code")
            )
        }
    }

    struct SleepSessionFeatureQuery: Equatable {
        let staleOrMismatched: Bool
        let sleepSessionID: String
        let startUnix: Int
        let endUnixExclusive: Int
        let v18CoverageFraction: Double
        let imuCoverageFraction: Double
        let v20CoverageFraction: Double
        let v22CoverageFraction: Double
        // Legacy respiratory coverage retains the morphology prerequisite.
        let v26Valid25HzCoverageFraction: Double
        // Independent transmitted waveform coverage, not physiological validity.
        let v26Structural25HzCoverageFraction: Double
        let v20RespiratoryBursts: [V20OpticalRespiratoryEvidence.Candidate]
        let v26RespiratoryBursts: [V26RespiratoryEvidence.Candidate]
        let meanIMUCenteredAccelG: PhysiologicalFeature<Double>
        let opticalSignalQuality: PhysiologicalFeature<Double>
        let ecgRecordCount: Int
    }

    struct ActivityFeatureQuery: Equatable {
        let staleOrMismatched: Bool
        let activityID: Int
        let kind: String
        let startUnix: Int
        let endUnix: Int
        let meanHRBPM: PhysiologicalFeature<Double>
        let imuMovementIntensityG: PhysiologicalFeature<Double>
        let imuAngularVelocityDPS: PhysiologicalFeature<Double>
        let v22MovementG: PhysiologicalFeature<Double>
        let motionArtifactFraction: Double?
        let pairedSecondCount: Int
        let imuSecondCount: Int
        var independentAccelerationSeconds: Int = 0
        var meanMagnitudeVariationG: Double? = nil
        var meanAdjacentChangeRMSG: Double? = nil
        var motionSourceProvenance: FirmwareMotionTelemetry.MotionSourceProvenance = .unavailable
        var selectedMovementG: Double? = nil
        var orientationChange5sCount: Int = 0
        var stationaryFlatFraction: Double? = nil
        var softwareMLPStepOverrideFraction: Double? = nil
        var spectralHarmonicMedianCPM: Double? = nil
        var axisZeroCrossings: [Int]? = nil
        var tag6PeakJerkG: Double? = nil
    }

    struct LiveMeasurementFeatureQuery: Equatable {
        let staleOrMismatched: Bool
        let observedAtUnix: Int?
        let liveMotionIntensityG: PhysiologicalFeature<Double>
        let liveAngularVelocityDPS: PhysiologicalFeature<Double>
        let electrodeContact: PhysiologicalFeature<Bool>
        let batteryMV: PhysiologicalFeature<Int>
        let ecgVariabilityRaw: PhysiologicalFeature<UInt16>
    }

    struct DailyWindowFeatureQuery: Equatable {
        let staleOrMismatched: Bool
        let startUnix: Int
        let endUnixExclusive: Int
        let sampleCount: Int
        let skinTempC: PhysiologicalFeature<Double>
        let opticalQuality: PhysiologicalFeature<Double>
        let spo2CandidatePct: PhysiologicalFeature<Double>
        let imuActiveSeconds: Int
        let ecgObservationSeconds: Int
    }

    // Group already-preserved R21 payloads for the gym shadow scorer only.
    // A gap or disputed second is never converted to quiet time or an adjacent sample.
    struct GymR21Support {
        let runStartTick: Int64
        let coverage: Range<Int64>

        func sharesSamples(with other: Self) -> Bool {
            runStartTick == other.runStartTick && coverage.overlaps(other.coverage)
        }
    }

    struct GymR21Run {
        let runStartTick: Int64
        let startTick: Int64
        let blocks: [Gen5IMUBuffer]
        let activeBlockCount: Int

        var coverage: Range<Int64> {
            startTick..<(startTick + Int64(blocks.count) * 32_768)
        }

        var support: GymR21Support {
            GymR21Support(runStartTick: runStartTick, coverage: coverage)
        }

        var startUnix: Double { Double(startTick) / 32_768 }
    }

    // Sort lightweight positions globally, not decoded data. This resolves duplicate
    // or conflicting timestamps even when the copies cross a 300-block boundary.
    // Only one decoded window (at most 300 blocks) is held during inference.
    static func forEachGymR21Window(
        _ frames: [[UInt8]], isActive: (Int) -> Bool = { _ in false },
        consume: (GymR21Run) -> Void
    ) {
        var positions: [(tick: Int64, index: Int)] = []
        for (index, frame) in frames.enumerated() {
            guard frame.count == 1232, frame[1] == 21,
                  frame[0] == 0x2B || frame[0] == 0x2F else { continue }
            let subsec = Int64(frame[11]) | (Int64(frame[12]) << 8)
            guard subsec < 32_768 else { continue }
            var unix: Int64 = 0
            for n in 0..<4 { unix |= Int64(frame[7 + n]) << (8 * n) }
            positions.append((unix * 32_768 + subsec, index))
        }
        positions.sort { $0.tick < $1.tick }

        let capacity = 300
        let overlap = 60
        var window: [Gen5IMUBuffer] = []
        window.reserveCapacity(capacity)
        var activeWindow: [Bool] = []
        activeWindow.reserveCapacity(capacity)
        var startTick: Int64 = 0
        var runStartTick: Int64 = 0
        var lastTick: Int64?
        var lastIndex: UInt32?
        var unseenBlocks = 0
        func finishRun() {
            if unseenBlocks > 0 {
                consume(GymR21Run(runStartTick: runStartTick, startTick: startTick, blocks: window,
                    activeBlockCount: activeWindow.filter { $0 }.count))
            }
            window.removeAll(keepingCapacity: true)
            activeWindow.removeAll(keepingCapacity: true)
            lastTick = nil
            lastIndex = nil
            unseenBlocks = 0
        }

        var i = 0
        while i < positions.count {
            let (tick, frameIndex) = positions[i]
            let first = frames[frameIndex]
            var j = i + 1
            var conflict = false
            while j < positions.count && positions[j].tick == tick {
                let other = frames[positions[j].index]
                // Transport 0x2B/0x2F may differ; every other byte must match.
                if !first.dropFirst().elementsEqual(other.dropFirst()) { conflict = true }
                j += 1
            }
            i = j

            guard !conflict, let imu = Gen5IMUBuffer.decode(first),
                  let meta = imu.rawMetadata, meta.writerFixedFieldsMatch == true,
                  meta.accelFlagsRaw == 0, meta.gyroFlagsRaw == 2,
                  imu.accelRailSampleCount == 0, imu.gyroRailSampleCount == 0,
                  imu.accelerationG.count == 3, imu.angularVelocityDPS.count == 3,
                  imu.accelerationG.allSatisfy({ $0.count == 100 }),
                  imu.angularVelocityDPS.allSatisfy({ $0.count == 100 }) else {
                finishRun()
                continue
            }
            if let prev = lastTick, let seq = lastIndex,
               tick != prev + 32_768 || imu.recordIndex != (seq &+ 1) {
                finishRun()
            }
            if window.isEmpty {
                runStartTick = tick
                startTick = tick
            }
            window.append(imu)
            activeWindow.append(isActive(frameIndex))
            unseenBlocks += 1
            lastTick = tick
            lastIndex = imu.recordIndex
            if window.count == capacity {
                consume(GymR21Run(runStartTick: runStartTick, startTick: startTick, blocks: window,
                    activeBlockCount: activeWindow.filter { $0 }.count))
                window = Array(window.suffix(overlap))
                activeWindow = Array(activeWindow.suffix(overlap))
                startTick = tick - Int64(overlap - 1) * 32_768
                unseenBlocks = 0
            }
        }
        finishRun()
    }

    // Even adjacent or overlapping tick ranges cannot prove continuity if
    // the packet sequence or subsecond phase caused a run boundary.
    static func recordGymCoverage(_ support: GymR21Support, in observed: inout [Int64: Range<Int64>]) {
        if let existing = observed[support.runStartTick] {
            let lower = min(existing.lowerBound, support.coverage.lowerBound)
            let upper = max(existing.upperBound, support.coverage.upperBound)
            observed[support.runStartTick] = lower..<upper
        } else {
            observed[support.runStartTick] = support.coverage
        }
    }

    static func isObservedGymRest(
        start: Double, end: Double, priorRun: Int64, nextRun: Int64,
        observed: [Int64: Range<Int64>]
    ) -> Bool {
        guard priorRun == nextRun, end - start >= 10.0, let coverage = observed[priorRun] else {
            return false
        }
        return Double(coverage.lowerBound) / 32_768 <= start && end <= Double(coverage.upperBound) / 32_768
    }

    struct Snapshot: Equatable {
        let deviceID: String
        let archiveRevision: Int
        let hydrationGeneration: Int
        let builtAtUnix: Int
        let clockReliable: Bool
        let droppedImplausibleClockRecords: Int
        let v18ByUnix: [Int: V18Sample]
        let imuByUnix: [Int: V21SecondSummary]
        let v20ByUnix: [Int: V20SecondSummary]
        let v22ByUnix: [Int: V22SecondSummary]
        let v26ByUnix: [Int: V26SecondSummary]
        let ecgByUnix: [Int: ECGSecondSummary]
        let v20RespiratoryBursts: [V20OpticalRespiratoryEvidence.Candidate]
        let v26RespiratoryBursts: [V26RespiratoryEvidence.Candidate]
        // Separate raw and filtered status evidence. The legacy per-second
        // index below is a deterministic representative, not a merged ECG.
        var rawECGByUnix: [Int: ECGSecondSummary] = [:]
        var filteredECGByUnix: [Int: ECGSecondSummary] = [:]
        // Retained layout observations; the legacy v22ByUnix index is only
        // the conservative one-second projection used by existing consumers.
        var v22LayoutEvidenceByUnix: [Int: [V22LayoutKey: V22LayoutEvidence]] = [:]

        func isAuthorized(
            expectedDeviceID: String,
            minArchiveRevision: Int = 0
        ) -> Bool {
            !deviceID.isEmpty
                && deviceID == expectedDeviceID
                && archiveRevision >= minArchiveRevision
        }

        // MARK: - Bounded Queries

        func querySleepEpoch(
            expectedDeviceID: String,
            sleepSessionID: String,
            epochStartUnix: Int,
            epochEndUnixExclusive: Int,
            minArchiveRevision: Int = 0
        ) -> SleepEpochFeatureQuery {
            guard isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                  epochEndUnixExclusive > epochStartUnix else {
                return .mismatched(
                    deviceID: expectedDeviceID,
                    archiveRevision: archiveRevision,
                    sleepSessionID: sleepSessionID,
                    startUnix: epochStartUnix,
                    endUnixExclusive: epochEndUnixExclusive
                )
            }
            guard clockReliable else {
                return SleepEpochFeatureQuery(
                    staleOrMismatched: false,
                    sleepSessionID: sleepSessionID,
                    startUnix: epochStartUnix,
                    endUnixExclusive: epochEndUnixExclusive,
                    hrBPM: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "bpm", artifactStatus: .clockUnreliable),
                    rrMS: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "ms", artifactStatus: .clockUnreliable),
                    imuMovementIntensityG: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "g", artifactStatus: .clockUnreliable),
                    imuAngularVelocityDPS: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "deg/s", artifactStatus: .clockUnreliable),
                    v22MovementG: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v22TaggedTelemetry, physicalUnit: "g", artifactStatus: .clockUnreliable),
                    opticalSignalQuality: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .mixed, physicalUnit: "ratio", artifactStatus: .clockUnreliable),
                    opticalRespiratoryRPM: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .mixed, physicalUnit: "rpm", artifactStatus: .clockUnreliable),
                    wearConfirmedFraction: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "ratio", artifactStatus: .clockUnreliable),
                    ecgQualityCode: .unavailable(deviceID: deviceID, archiveRevision: archiveRevision, revision: .v17FilteredECG, physicalUnit: "code", artifactStatus: .clockUnreliable)
                )
            }
            let width = epochEndUnixExclusive - epochStartUnix
            let range = epochStartUnix..<epochEndUnixExclusive

            let v18Rows = range.compactMap { v18ByUnix[$0] }
            let wearConfirmed = v18Rows.filter { $0.wearing }
            let hrValues = wearConfirmed.filter { (30...220).contains($0.heartRate) }.map { Double($0.heartRate) }
            let rrValues = wearConfirmed.flatMap(\.rrIntervalsMS).filter { (300...2000).contains($0) }

            let wearFraction = v18Rows.isEmpty ? nil : Double(wearConfirmed.count) / Double(v18Rows.count)
            let wearFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: v18Rows.last?.unix,
                revision: .v18Biometric,
                physicalUnit: "ratio",
                value: wearFraction,
                signalQuality: wearFraction,
                coverageFraction: Double(v18Rows.count) / Double(width),
                freshnessSeconds: 0,
                artifactStatus: v18Rows.isEmpty ? .missingData : (wearFraction == 0 ? .electrodeOffBody : .clean),
                calibrationStatus: .calibrated,
                confidence: v18Rows.count >= width / 2 ? .high : (v18Rows.isEmpty ? .unavailable : .moderate)
            )

            let hrMean = hrValues.isEmpty ? nil : Stats.mean(hrValues)
            let hrCov = Double(hrValues.count) / Double(width)
            let hrFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: wearConfirmed.last?.unix,
                revision: .v18Biometric,
                physicalUnit: "bpm",
                value: hrMean,
                signalQuality: hrCov,
                coverageFraction: hrCov,
                freshnessSeconds: 0,
                artifactStatus: hrValues.isEmpty ? (v18Rows.isEmpty ? .missingData : .electrodeOffBody) : .clean,
                calibrationStatus: .calibrated,
                confidence: hrCov >= 0.8 ? .high : (hrCov >= 0.4 ? .moderate : (hrValues.isEmpty ? .unavailable : .low))
            )

            let rrFeature = PhysiologicalFeature<[Int]>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: wearConfirmed.last?.unix,
                revision: .v18Biometric,
                physicalUnit: "ms",
                value: rrValues.isEmpty ? nil : rrValues,
                signalQuality: Double(rrValues.count) / Double(max(1, width)),
                coverageFraction: Double(wearConfirmed.filter { !$0.rrIntervalsMS.isEmpty }.count) / Double(width),
                freshnessSeconds: 0,
                artifactStatus: rrValues.isEmpty ? .missingData : .clean,
                calibrationStatus: .calibrated,
                confidence: rrValues.count >= 12 ? .high : (rrValues.isEmpty ? .unavailable : .low)
            )

            let imuRows = range.compactMap { imuByUnix[$0] }.filter { $0.qualifiedCenteredAccelerationRMSG != nil }
            let imuCov = Double(imuRows.count) / Double(width)
            let imuIntensity = imuRows.isEmpty ? nil : Stats.mean(imuRows.map(\.centeredAccelerationRMSG))
            let gyroRows = range.compactMap { imuByUnix[$0] }.filter { $0.qualifiedAngularVelocityRMSDPS != nil }
            let gyroValues = gyroRows.compactMap(\.qualifiedAngularVelocityRMSDPS)
            let gyroCov = Double(gyroRows.count) / Double(width)
            let imuGyro = gyroValues.isEmpty ? nil : Stats.mean(gyroValues)
            let imuIntensityFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: imuRows.last?.unix,
                revision: .v21HighFreqIMU,
                physicalUnit: "g",
                value: imuIntensity,
                signalQuality: imuCov,
                coverageFraction: imuCov,
                freshnessSeconds: 0,
                artifactStatus: imuRows.isEmpty ? .missingData : ((imuIntensity ?? 0) > 0.08 ? .motionArtifact : .clean),
                calibrationStatus: .validatedCandidate,
                confidence: imuCov >= 0.6 ? .high : (imuRows.isEmpty ? .unavailable : .moderate)
            )
            let imuGyroFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: gyroRows.last?.unix,
                revision: .v21HighFreqIMU,
                physicalUnit: "deg/s",
                value: imuGyro,
                signalQuality: gyroCov,
                coverageFraction: gyroCov,
                freshnessSeconds: gyroRows.isEmpty ? nil : 0,
                artifactStatus: gyroRows.isEmpty ? .missingData : .clean,
                calibrationStatus: .validatedCandidate,
                confidence: gyroCov >= 0.6 ? .high : (gyroRows.isEmpty ? .unavailable : .moderate)
            )

            let v22AccelValues = range.compactMap { v22ByUnix[$0]?.accelCenteredRMSG }
            let v22Cov = Double(v22AccelValues.count) / Double(width)
            let v22Feature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: range.reversed().first { v22ByUnix[$0]?.accelCenteredRMSG != nil },
                revision: .v22TaggedTelemetry,
                physicalUnit: "g",
                value: v22AccelValues.isEmpty ? nil : Stats.mean(v22AccelValues),
                signalQuality: v22Cov,
                coverageFraction: v22Cov,
                freshnessSeconds: 0,
                artifactStatus: v22AccelValues.isEmpty ? .missingData : .clean,
                calibrationStatus: .validatedCandidate,
                confidence: v22Cov >= 0.5 ? .moderate : (v22AccelValues.isEmpty ? .unavailable : .low)
            )

            let v20Rows = range.compactMap { v20ByUnix[$0] }
            let v26Rows = range.compactMap { v26ByUnix[$0] }
            let opticalQualityScore: Double? = {
                var scores: [Double] = []
                for row in v20Rows {
                    if let frac = row.validFraction {
                        let satPenalty = row.saturatedSamples > 0 || row.flatlineSlots > 0 || row.hasConflictingFrames ? 0.4 : 1.0
                        scores.append(frac * satPenalty)
                    }
                }
                for row in v26Rows where row.sampleRateHz == 25 {
                    scores.append(row.isClean25Hz ? 1.0 : 0.4)
                }
                return scores.isEmpty ? nil : Stats.mean(scores)
            }()
            let opticalHasSaturation = v20Rows.contains { $0.saturatedSamples > 0 || $0.hasConflictingFrames }
                || v26Rows.contains { $0.hasSaturationEvidence }
            let opticalHasFlatline = v26Rows.contains { $0.isFlatline == true }
            let opticalHasUnqualifiedWaveform = v26Rows.contains { !$0.isClean25Hz }
            let opticalHasNon25 = v20Rows.contains { $0.sampleRateHz != 25 } || v26Rows.contains { $0.sampleRateHz != 25 }
            let optCov = Double(Set(v20Rows.map(\.unix)).union(v26Rows.map(\.unix)).count) / Double(width)
            let optArtifact: FeatureArtifactStatus = opticalQualityScore == nil
                ? .missingData
                : (opticalHasNon25 ? .unsupportedSampleRate : (opticalHasSaturation ? .opticalSaturation :
                    (opticalHasFlatline ? .flatline : (opticalHasUnqualifiedWaveform ? .missingData : .clean))))
            let opticalFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: [v20Rows.last?.unix, v26Rows.last?.unix].compactMap { $0 }.max(),
                revision: .mixed,
                physicalUnit: "ratio",
                value: opticalQualityScore,
                signalQuality: opticalQualityScore,
                coverageFraction: optCov,
                freshnessSeconds: 0,
                artifactStatus: optArtifact,
                calibrationStatus: .validatedCandidate,
                confidence: opticalQualityScore.map { $0 >= 0.8 && optCov >= 0.5 ? .high : .moderate } ?? .unavailable
            )

            // Attribute 40s respiratory bursts strictly by true temporal overlap with
            // [epochStartUnix, epochEndUnixExclusive), using measured spectral concentration
            // and actual motion/wear coverage (zero hardcoded quality/clean assumptions).
            var overlapSeconds = Set<Int>()
            var matchingV26: [V26RespiratoryEvidence.Candidate] = []
            for burst in v26RespiratoryBursts {
                let bEnd = Int(burst.endUnix)
                let bStart = bEnd - 39
                let ovStart = max(bStart, epochStartUnix)
                let ovEnd = min(bEnd, epochEndUnixExclusive - 1)
                if ovEnd >= ovStart {
                    matchingV26.append(burst)
                    for u in ovStart...ovEnd { overlapSeconds.insert(u) }
                }
            }
            var matchingV20: [V20OpticalRespiratoryEvidence.Candidate] = []
            for burst in v20RespiratoryBursts {
                let bEnd = Int(burst.endUnix)
                let bStart = bEnd - (V20OpticalRespiratoryEvidence.seconds - 1)
                let ovStart = max(bStart, epochStartUnix)
                let ovEnd = min(bEnd, epochEndUnixExclusive - 1)
                if ovEnd >= ovStart {
                    matchingV20.append(burst)
                    for u in ovStart...ovEnd { overlapSeconds.insert(u) }
                }
            }

            let combinedResp = matchingV26.map(\.breathsPerMinute) + matchingV20.map(\.breathsPerMinute)
            let concentrations = matchingV26.map { min($0.intensityConcentration, $0.amplitudeConcentration) }
                + matchingV20.map { min($0.intensityConcentration, $0.amplitudeConcentration) }
            let measuredConc = concentrations.isEmpty ? nil : Stats.median(concentrations)
            let respQuality: Double? = {
                guard let measuredConc else { return nil }
                if let optQ = opticalQualityScore {
                    return min(measuredConc, optQ)
                }
                return measuredConc
            }()
            let respCoverage = Double(overlapSeconds.count) / Double(width)
            let motionMeasuredInEpoch = range.contains { unix in
                imuByUnix[unix]?.qualifiedCenteredAccelerationRMSG != nil || v22ByUnix[unix]?.accelCenteredRMSG != nil || v18ByUnix[unix]?.dynamicAccelG != nil
            }
            let highMotionInEpoch = (imuIntensity ?? 0) > 0.08
                || (v22AccelValues.isEmpty ? false : Stats.mean(v22AccelValues) > 0.08)
                || v18Rows.contains { ($0.dynamicAccelG ?? 0) > 0.08 }

            let respArtifact: FeatureArtifactStatus = {
                guard !combinedResp.isEmpty else { return .missingData }
                if wearFraction == 0 { return .electrodeOffBody }
                if opticalHasNon25 { return .unsupportedSampleRate }
                if opticalHasSaturation { return .opticalSaturation }
                if highMotionInEpoch { return .motionArtifact }
                guard let wearFraction, wearFraction >= 0.8, motionMeasuredInEpoch else { return .missingData }
                return .clean
            }()
            let respValue = combinedResp.isEmpty ? nil : Stats.median(combinedResp)
            let respConfidence: FeatureConfidence = {
                guard respValue != nil else { return .unavailable }
                guard respArtifact == .clean else { return .low }
                return respCoverage >= 0.8 && (respQuality ?? 0) >= 0.65 ? .high : .moderate
            }()
            let respFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: respValue == nil ? nil : (overlapSeconds.max() ?? (epochEndUnixExclusive - 1)),
                revision: !matchingV26.isEmpty && matchingV20.isEmpty ? .v26PIPWaveform
                    : (matchingV26.isEmpty && !matchingV20.isEmpty ? .v20OpticalPPG : .mixed),
                physicalUnit: "rpm",
                value: respValue,
                signalQuality: respQuality,
                coverageFraction: respCoverage,
                freshnessSeconds: 0,
                artifactStatus: respArtifact,
                calibrationStatus: .validatedCandidate,
                confidence: respConfidence
            )

            let ecgRows = range.compactMap { ecgByUnix[$0] }.filter { !$0.hasConflictingFrames }
            let latestECG = ecgRows.last
            let ecgArtifact: FeatureArtifactStatus = {
                guard let row = latestECG else { return .missingData }
                if !row.electrodePresent { return .electrodeOffBody }
                if row.wireSignalShape == .flatline { return .flatline }
                // A status-only packet, progress percentage or unreadable
                // waveform is not evidence of a clean electrical signal.
                if row.wireSignalShape != .varying || row.unreadableFlagsRaw != 0 || row.progressRaw == 255 {
                    return .missingData
                }
                return .clean
            }()
            let ecgFeature = PhysiologicalFeature<UInt8>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: latestECG?.unix,
                revision: latestECG?.revision == 16 ? .v16RawECG : .v17FilteredECG,
                physicalUnit: "code",
                value: latestECG?.qualityCode,
                signalQuality: nil,
                coverageFraction: Double(ecgRows.count) / Double(width),
                freshnessSeconds: latestECG == nil ? nil : 0,
                artifactStatus: ecgArtifact,
                calibrationStatus: .uncalibratedRaw,
                confidence: latestECG == nil ? .unavailable : .low
            )

            return SleepEpochFeatureQuery(
                staleOrMismatched: false,
                sleepSessionID: sleepSessionID,
                startUnix: epochStartUnix,
                endUnixExclusive: epochEndUnixExclusive,
                hrBPM: hrFeature,
                rrMS: rrFeature,
                imuMovementIntensityG: imuIntensityFeature,
                imuAngularVelocityDPS: imuGyroFeature,
                v22MovementG: v22Feature,
                opticalSignalQuality: opticalFeature,
                opticalRespiratoryRPM: respFeature,
                wearConfirmedFraction: wearFeature,
                ecgQualityCode: ecgFeature,
                overlappingV20BurstEndUnix: matchingV20.map(\.endUnix),
                overlappingV26BurstEndUnix: matchingV26.map(\.endUnix)
            )
        }

        func querySleepSession(
            expectedDeviceID: String,
            session: SleepSession,
            minArchiveRevision: Int = 0
        ) -> SleepSessionFeatureQuery {
            let start = session.startUnix
            let end = session.endUnix
            guard isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                  clockReliable,
                  end > start else {
                return SleepSessionFeatureQuery(
                    staleOrMismatched: !isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                    sleepSessionID: session.lifecycleID,
                    startUnix: start,
                    endUnixExclusive: end,
                    v18CoverageFraction: 0,
                    imuCoverageFraction: 0,
                    v20CoverageFraction: 0,
                    v22CoverageFraction: 0,
                    v26Valid25HzCoverageFraction: 0,
                    v26Structural25HzCoverageFraction: 0,
                    v20RespiratoryBursts: [],
                    v26RespiratoryBursts: [],
                    meanIMUCenteredAccelG: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "g", artifactStatus: clockReliable ? .missingData : .clockUnreliable),
                    opticalSignalQuality: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .mixed, physicalUnit: "ratio", artifactStatus: clockReliable ? .missingData : .clockUnreliable),
                    ecgRecordCount: 0
                )
            }
            let total = Double(end - start)
            let range = start..<end
            let v18Count = range.filter { v18ByUnix[$0] != nil }.count
            let imuRows = range.compactMap { imuByUnix[$0] }.filter { $0.qualifiedCenteredAccelerationRMSG != nil }
            let v20Rows = range.compactMap { v20ByUnix[$0] }
            let v22Count = range.filter { v22ByUnix[$0] != nil }.count
            let v26ValidCount = range.filter { v26ByUnix[$0]?.isMorphologyEligible25Hz == true }.count
            let v26StructuralCount = range.filter { v26ByUnix[$0]?.isStructural25Hz == true }.count
            let v20Bursts = v20RespiratoryBursts.filter {
                let burstStart = Int($0.endUnix) - (V20OpticalRespiratoryEvidence.seconds - 1)
                return burstStart >= start && Int($0.endUnix) < end
            }
            let v26Bursts = v26RespiratoryBursts.filter {
                let burstStart = Int($0.endUnix) - 39
                return burstStart >= start && Int($0.endUnix) < end
            }
            let ecgCount = range.filter { ecgByUnix[$0] != nil }.count

            let meanIMU = imuRows.isEmpty ? nil : Stats.mean(imuRows.map(\.centeredAccelerationRMSG))
            let imuCov = Double(imuRows.count) / total
            let imuFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: imuRows.last?.unix,
                revision: .v21HighFreqIMU,
                physicalUnit: "g",
                value: meanIMU,
                signalQuality: imuCov,
                coverageFraction: imuCov,
                freshnessSeconds: 0,
                artifactStatus: imuRows.isEmpty ? .missingData : .clean,
                calibrationStatus: .validatedCandidate,
                confidence: imuCov >= 0.5 ? .high : (imuRows.isEmpty ? .unavailable : .moderate)
            )

            let optCov = Double(v20Rows.count) / total
            let optFeature = qualifiedV20OpticalQuality(v20Rows, total: total)

            return SleepSessionFeatureQuery(
                staleOrMismatched: false,
                sleepSessionID: session.lifecycleID,
                startUnix: start,
                endUnixExclusive: end,
                v18CoverageFraction: Double(v18Count) / total,
                imuCoverageFraction: imuCov,
                v20CoverageFraction: optCov,
                v22CoverageFraction: Double(v22Count) / total,
                v26Valid25HzCoverageFraction: Double(v26ValidCount) / total,
                v26Structural25HzCoverageFraction: Double(v26StructuralCount) / total,
                v20RespiratoryBursts: v20Bursts,
                v26RespiratoryBursts: v26Bursts,
                meanIMUCenteredAccelG: imuFeature,
                opticalSignalQuality: optFeature,
                ecgRecordCount: ecgCount
            )
        }

        func queryActivity(
            expectedDeviceID: String,
            session: ActivitySession,
            minArchiveRevision: Int = 0
        ) -> ActivityFeatureQuery {
            guard isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                  clockReliable,
                  session.endUnix >= session.startUnix else {
                let reasonArtifact: FeatureArtifactStatus = clockReliable ? .missingData : .clockUnreliable
                return ActivityFeatureQuery(
                    staleOrMismatched: !isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                    activityID: session.id,
                    kind: session.kind,
                    startUnix: session.startUnix,
                    endUnix: session.endUnix,
                    meanHRBPM: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "bpm", artifactStatus: reasonArtifact),
                    imuMovementIntensityG: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "g", artifactStatus: reasonArtifact),
                    imuAngularVelocityDPS: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "deg/s", artifactStatus: reasonArtifact),
                    v22MovementG: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v22TaggedTelemetry, physicalUnit: "g", artifactStatus: reasonArtifact),
                    motionArtifactFraction: nil,
                    pairedSecondCount: 0,
                    imuSecondCount: 0
                )
            }
            let range = session.startUnix...session.endUnix
            let width = Double(max(1, session.endUnix - session.startUnix + 1))
            let v18Rows = range.compactMap { v18ByUnix[$0] }.filter { $0.wearing && (35...220).contains($0.heartRate) }
            let imuRows = range.compactMap { imuByUnix[$0] }.filter { $0.qualifiedCenteredAccelerationRMSG != nil }
            let v22Accel = range.compactMap { v22ByUnix[$0]?.accelCenteredRMSG }

            let hrCov = Double(v18Rows.count) / width
            let meanHR = v18Rows.isEmpty ? nil : Stats.mean(v18Rows.map { Double($0.heartRate) })
            let imuCov = Double(imuRows.count) / width
            let meanAccel = imuRows.isEmpty ? nil : Stats.mean(imuRows.map(\.centeredAccelerationRMSG))
            let gyroRows = range.compactMap { imuByUnix[$0] }.filter { $0.qualifiedAngularVelocityRMSDPS != nil }
            let gyroValues = gyroRows.compactMap(\.qualifiedAngularVelocityRMSDPS)
            let gyroCov = Double(gyroRows.count) / width
            let meanGyro = gyroValues.isEmpty ? nil : Stats.mean(gyroValues)
            let v22Cov = Double(v22Accel.count) / width
            let meanV22 = v22Accel.isEmpty ? nil : Stats.mean(v22Accel)

            // The HR summary already requires positive wear and in-range HR.
            // Pair against those exact seconds, not merely a V18 row's presence.
            let paired = v18Rows.filter { imuByUnix[$0.unix]?.qualifiedCenteredAccelerationRMSG != nil }.count
            let independentAccel = imuRows.compactMap(\.qualifiedAccelerationFeatures)
            let adjacentChanges = independentAccel.compactMap(\.adjacentMagnitudeChangeRMSG)
            let highMotionCount = imuRows.filter { $0.centeredAccelerationRMSG >= 0.08 }.count
            let artifactFrac = imuRows.isEmpty ? nil : Double(highMotionCount) / Double(imuRows.count)

            let v18AllRows = range.compactMap { v18ByUnix[$0] }
            let telemetry = FirmwareMotionTelemetry.analyze(v18AllRows)
            let provenance: FirmwareMotionTelemetry.MotionSourceProvenance
            let selectedMoveG: Double?
            if !imuRows.isEmpty {
                provenance = .r21Primary
                selectedMoveG = meanAccel
            } else if !v22Accel.isEmpty {
                provenance = .r22Tag6Fallback
                selectedMoveG = meanV22
            } else {
                provenance = .unavailable
                selectedMoveG = nil
            }
            let totalProvSeconds = telemetry.steps.hardwareEDMPSeconds + telemetry.steps.softwareMLPOverrideSeconds
            let swOverrideFrac: Double? = totalProvSeconds > 0
                ? Double(telemetry.steps.softwareMLPOverrideSeconds) / Double(totalProvSeconds)
                : nil
            let tag6Rows = range.compactMap { v22ByUnix[$0] }
            let zcRows: [[Int]] = tag6Rows.compactMap(\.tag6AxisZeroCrossings).filter { $0.count == 3 }
            let meanZC: [Int]?
            if zcRows.isEmpty {
                meanZC = nil
            } else {
                var sumX: Int = 0
                var sumY: Int = 0
                var sumZ: Int = 0
                for row in zcRows {
                    sumX += row[0]
                    sumY += row[1]
                    sumZ += row[2]
                }
                let count: Int = zcRows.count
                meanZC = [sumX / count, sumY / count, sumZ / count]
            }
            let tag6Jerks = tag6Rows.compactMap(\.tag6PeakJerkG)
            let meanTag6Jerk = tag6Jerks.isEmpty ? nil : Stats.mean(tag6Jerks)

            return ActivityFeatureQuery(
                staleOrMismatched: false,
                activityID: session.id,
                kind: session.kind,
                startUnix: session.startUnix,
                endUnix: session.endUnix,
                meanHRBPM: PhysiologicalFeature(
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: v18Rows.last?.unix,
                    revision: .v18Biometric, physicalUnit: "bpm", value: meanHR,
                    signalQuality: hrCov, coverageFraction: hrCov, freshnessSeconds: 0,
                    artifactStatus: v18Rows.isEmpty ? .missingData : .clean,
                    calibrationStatus: .calibrated,
                    confidence: hrCov >= 0.6 ? .high : (v18Rows.isEmpty ? .unavailable : .moderate)
                ),
                imuMovementIntensityG: PhysiologicalFeature(
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: imuRows.last?.unix,
                    revision: .v21HighFreqIMU, physicalUnit: "g", value: meanAccel,
                    signalQuality: imuCov, coverageFraction: imuCov, freshnessSeconds: 0,
                    artifactStatus: imuRows.isEmpty ? .missingData : .clean,
                    calibrationStatus: .validatedCandidate,
                    confidence: imuCov >= 0.5 ? .high : (imuRows.isEmpty ? .unavailable : .moderate)
                ),
                imuAngularVelocityDPS: PhysiologicalFeature(
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: gyroRows.last?.unix,
                    revision: .v21HighFreqIMU, physicalUnit: "deg/s", value: meanGyro,
                    signalQuality: gyroCov, coverageFraction: gyroCov, freshnessSeconds: gyroRows.isEmpty ? nil : 0,
                    artifactStatus: gyroRows.isEmpty ? .missingData : .clean,
                    calibrationStatus: .validatedCandidate,
                    confidence: gyroCov >= 0.5 ? .high : (gyroRows.isEmpty ? .unavailable : .moderate)
                ),
                v22MovementG: PhysiologicalFeature(
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: range.reversed().first { v22ByUnix[$0]?.accelCenteredRMSG != nil },
                    revision: .v22TaggedTelemetry, physicalUnit: "g", value: meanV22,
                    signalQuality: v22Cov, coverageFraction: v22Cov, freshnessSeconds: 0,
                    artifactStatus: v22Accel.isEmpty ? .missingData : .clean,
                    calibrationStatus: .validatedCandidate,
                    confidence: v22Accel.isEmpty ? .unavailable : .moderate
                ),
                motionArtifactFraction: artifactFrac,
                pairedSecondCount: paired,
                imuSecondCount: imuRows.count,
                independentAccelerationSeconds: independentAccel.count,
                meanMagnitudeVariationG: independentAccel.isEmpty ? nil : Stats.mean(independentAccel.map(\.magnitudeVariationG)),
                meanAdjacentChangeRMSG: adjacentChanges.isEmpty ? nil : Stats.mean(adjacentChanges),
                motionSourceProvenance: provenance,
                selectedMovementG: selectedMoveG,
                orientationChange5sCount: telemetry.orientation.orientationChange5sCount,
                stationaryFlatFraction: telemetry.orientation.stationaryFlatFraction,
                softwareMLPStepOverrideFraction: swOverrideFrac,
                spectralHarmonicMedianCPM: telemetry.optical.medianSpectralPeakCPM,
                axisZeroCrossings: meanZC,
                tag6PeakJerkG: meanTag6Jerk
            )
        }

        struct ContinuousActivityAndGymReport: Codable, Equatable {
            let deviceID: String
            let archiveRevision: Int
            let continuousSessions: [ContinuousActivityIntelligence.ContinuousSession]
            let telemetrySummary: FirmwareMotionTelemetry.Summary?
            var gymSummary: GymExerciseIntelligence.Summary? = nil
        }

        func evaluateContinuousActivityAndGym(
            expectedDeviceID: String,
            restingHR: Double = 62.0,
            minArchiveRevision: Int = 0,
            deepFrames: [[UInt8]] = []
        ) -> ContinuousActivityAndGymReport? {
            guard isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                  clockReliable else { return nil }
            let orderedV18 = v18ByUnix.keys.sorted().compactMap { v18ByUnix[$0] }
            guard !orderedV18.isEmpty else {
                return ContinuousActivityAndGymReport(
                    deviceID: deviceID,
                    archiveRevision: archiveRevision,
                    continuousSessions: [],
                    telemetrySummary: nil,
                    gymSummary: nil
                )
            }
            // Extract lightweight 25 Hz raw IMU summaries during the single-pass R21 decode when deepFrames exist
            // so ContinuousActivityIntelligence gets full TITAN V2 + Stage E 6-DOF inference with bounded memory,
            // and track active frame flags so resting gym chunks can skip redundant 100 Hz decodes.
            var rawIMU25ByUnix: [Int: ContinuousActivityIntelligence.RawIMUSecondWindow] = [:]
            var frameIsActive = [Bool](repeating: false, count: deepFrames.count)
            if !deepFrames.isEmpty {
                for (frameIdx, frame) in deepFrames.enumerated() {
                    autoreleasepool {
                        guard let rec = Gen5IMUBuffer.decode(frame),
                              rec.rawSubsecond < 32_768,
                              rec.accelerationG.count == 3 else { return }
                        let unixSec = Int(rec.unix)
                        let na = min(rec.accelerationG[0].count, min(rec.accelerationG[1].count, rec.accelerationG[2].count))
                        guard na >= 20 else { return }
                        let stride = max(1, Int((Double(na) / 25.0).rounded()))
                        var ax25: [Double] = [], ay25: [Double] = [], az25: [Double] = []
                        var gx25: [Double] = [], gy25: [Double] = [], gz25: [Double] = []
                        let hasG = rec.angularVelocityDPS.count == 3 &&
                            min(rec.angularVelocityDPS[0].count, min(rec.angularVelocityDPS[1].count, rec.angularVelocityDPS[2].count)) >= na
                        var j = 0
                        while j + stride <= na {
                            let inv = 1.0 / Double(stride)
                            var sx = 0.0, sy = 0.0, sz = 0.0
                            for k in j..<(j + stride) {
                                sx += rec.accelerationG[0][k]
                                sy += rec.accelerationG[1][k]
                                sz += rec.accelerationG[2][k]
                            }
                            ax25.append(sx * inv); ay25.append(sy * inv); az25.append(sz * inv)
                            if hasG {
                                var gsx = 0.0, gsy = 0.0, gsz = 0.0
                                for k in j..<(j + stride) {
                                    gsx += rec.angularVelocityDPS[0][k]
                                    gsy += rec.angularVelocityDPS[1][k]
                                    gsz += rec.angularVelocityDPS[2][k]
                                }
                                gx25.append(gsx * inv); gy25.append(gsy * inv); gz25.append(gsz * inv)
                            }
                            j += stride
                        }
                        if !ax25.isEmpty {
                            let m25 = Double(ax25.count)
                            let mx = ax25.reduce(0.0, +) / m25, my = ay25.reduce(0.0, +) / m25, mz = az25.reduce(0.0, +) / m25
                            var dynSq = 0.0
                            for idx in 0..<ax25.count {
                                let dx = ax25[idx] - mx, dy = ay25[idx] - my, dz = az25[idx] - mz
                                dynSq += dx * dx + dy * dy + dz * dz
                            }
                            var angSq = 0.0
                            if hasG {
                                let gmx = gx25.reduce(0.0, +) / m25, gmy = gy25.reduce(0.0, +) / m25, gmz = gz25.reduce(0.0, +) / m25
                                for idx in 0..<gx25.count {
                                    let dx = gx25[idx] - gmx, dy = gy25[idx] - gmy, dz = gz25[idx] - gmz
                                    angSq += dx * dx + dy * dy + dz * dz
                                }
                            }
                            let active = (dynSq / m25).squareRoot() >= 0.035 || (hasG && (angSq / m25).squareRoot() >= 15.0)
                            frameIsActive[frameIdx] = active
                            // A partial second cannot be stretched to the model rate.
                            // Leave the independent gym frame activity flag unchanged.
                            guard na == 100, rec.rawMetadata?.accelODRHz == 100,
                                  rawIMU25ByUnix[unixSec] == nil else { return }
                            let fullGyro = hasG && rec.rawMetadata?.gyroODRHz == 100
                                && rec.rawMetadata?.gyroCountRaw == 100
                            rawIMU25ByUnix[unixSec] = ContinuousActivityIntelligence.RawIMUSecondWindow(
                                unix: unixSec,
                                ax: ax25, ay: ay25, az: az25,
                                gxDPS: fullGyro ? gx25 : nil,
                                gyDPS: fullGyro ? gy25 : nil,
                                gzDPS: fullGyro ? gz25 : nil,
                                accelRailSamples: rec.accelRailSampleCount ?? 0,
                                gyroRailSamples: rec.gyroRailSampleCount ?? 0,
                                recordIndex: rec.recordIndex, subsecQ15: rec.rawSubsecond
                            )
                        }
                    }
                }
            }
            let sessions = ContinuousActivityIntelligence.detect(
                samples: orderedV18,
                imuByUnix: imuByUnix,
                v22ByUnix: v22ByUnix,
                restingHR: restingHR,
                rawIMUByUnix: rawIMU25ByUnix
            )
            rawIMU25ByUnix.removeAll(keepingCapacity: false)
            let telemetry = FirmwareMotionTelemetry.analyze(orderedV18)

            // Gym shadows use ordered packet time, with a bounded 300-block
            // decoded window and overlap only inside verified contiguous runs.
            var gymSummary: GymExerciseIntelligence.Summary? = nil
            if !deepFrames.isEmpty {
                var mergedSets: [(set: GymExerciseIntelligence.ExerciseSetSegment, support: GymR21Support)] = []
                var observedRanges: [Int64: Range<Int64>] = [:]
                PhysiologicalFeatureProvider.forEachGymR21Window(deepFrames, isActive: { frameIsActive[$0] }) { run in
                    autoreleasepool {
                        let support = run.support
                        PhysiologicalFeatureProvider.recordGymCoverage(support, in: &observedRanges)
                        // Keep main's idle-chunk guard on actual unique blocks;
                        // coverage still records every verified block for rest attribution.
                        guard run.activeBlockCount >= 3 else { return }
                        let cap = run.blocks.count * 100
                        var ax: [Double] = []; ax.reserveCapacity(cap)
                        var ay: [Double] = []; ay.reserveCapacity(cap)
                        var az: [Double] = []; az.reserveCapacity(cap)
                        var gx: [Double] = []; gx.reserveCapacity(cap)
                        var gy: [Double] = []; gy.reserveCapacity(cap)
                        var gz: [Double] = []; gz.reserveCapacity(cap)
                        for record in run.blocks {
                            ax.append(contentsOf: record.accelerationG[0])
                            ay.append(contentsOf: record.accelerationG[1])
                            az.append(contentsOf: record.accelerationG[2])
                            gx.append(contentsOf: record.angularVelocityDPS[0])
                            gy.append(contentsOf: record.angularVelocityDPS[1])
                            gz.append(contentsOf: record.angularVelocityDPS[2])
                        }
                        let chunkSummary = GymExerciseIntelligence.analyzeSession(
                            ax: ax, ay: ay, az: az,
                            gxDPS: gx, gyDPS: gy, gzDPS: gz,
                            sampleRateHz: 100.0, startUnix: run.startUnix,
                            source: "r21_primary_100hz"
                        )
                        for cand in chunkSummary.sets {
                            if let existingIdx = mergedSets.firstIndex(where: {
                                $0.support.sharesSamples(with: support)
                                    && (abs($0.set.startUnix - cand.startUnix) <= 2.5
                                        || ($0.set.endUnix >= cand.startUnix - 1.0
                                            && cand.endUnix >= $0.set.startUnix - 1.0))
                            }) {
                                if cand.repCount > mergedSets[existingIdx].set.repCount {
                                    mergedSets[existingIdx] = (cand, support)
                                }
                            } else {
                                mergedSets.append((cand, support))
                            }
                        }
                    }
                }
                if !mergedSets.isEmpty {
                    let ordered = mergedSets.sorted { $0.set.startUnix < $1.set.startUnix }
                    let sets = ordered.map { $0.set }
                    var mergedRests: [GymExerciseIntelligence.RestSegment] = []
                    for i in 1..<ordered.count {
                        let prior = ordered[i - 1]
                        let next = ordered[i]
                        let start = prior.set.endUnix
                        let end = next.set.startUnix
                        // Missing or disputed continuity is unknown, not gym rest.
                        if PhysiologicalFeatureProvider.isObservedGymRest(
                            start: start, end: end, priorRun: prior.support.runStartTick,
                            nextRun: next.support.runStartTick, observed: observedRanges
                        ) {
                            mergedRests.append(.init(startUnix: start, endUnix: end, durationSeconds: end - start))
                        }
                    }
                    gymSummary = GymExerciseIntelligence.Summary(
                        sets: sets, rests: mergedRests, totalReps: sets.reduce(0) { $0 + $1.repCount }
                    )
                }
            }
            return ContinuousActivityAndGymReport(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                continuousSessions: sessions,
                telemetrySummary: telemetry,
                gymSummary: gymSummary
            )
        }

        func firmwareTelemetrySummary(
            startUnix: Int? = nil,
            endUnixInclusive: Int? = nil
        ) -> (
            telemetry: FirmwareMotionTelemetry.Summary,
            motionSource: FirmwareMotionTelemetry.MotionSourceSelection,
            shadowVitals: FirmwareMotionTelemetry.ShadowVitalQualityEvidence
        )? {
            guard !v18ByUnix.isEmpty || !imuByUnix.isEmpty || !v22ByUnix.isEmpty else { return nil }
            let lo = startUnix ?? ([v18ByUnix.keys.min(), imuByUnix.keys.min(), v22ByUnix.keys.min()].compactMap { $0 }.min() ?? 0)
            let hi = endUnixInclusive ?? ([v18ByUnix.keys.max(), imuByUnix.keys.max(), v22ByUnix.keys.max()].compactMap { $0 }.max() ?? lo)
            guard hi >= lo else { return nil }
            let v18Slice = v18ByUnix.values.filter { $0.unix >= lo && $0.unix <= hi }
            let imuSlice = imuByUnix.values.filter { $0.unix >= lo && $0.unix <= hi && $0.qualifiedCenteredAccelerationRMSG != nil }
            let v22AccelSlice = v22ByUnix.values.filter { $0.unix >= lo && $0.unix <= hi && $0.accelCenteredRMSG != nil }
            let r22Tag5Dupes = v22ByUnix.values.filter { $0.unix >= lo && $0.unix <= hi && $0.isOpticalRingCopyOfR26 }.count

            let provenance: FirmwareMotionTelemetry.MotionSourceProvenance
            let selectedMean: Double?
            if !imuSlice.isEmpty {
                provenance = .r21Primary
                selectedMean = Stats.mean(imuSlice.map(\.centeredAccelerationRMSG))
            } else if !v22AccelSlice.isEmpty {
                provenance = .r22Tag6Fallback
                selectedMean = Stats.mean(v22AccelSlice.compactMap(\.accelCenteredRMSG))
            } else {
                provenance = .unavailable
                selectedMean = nil
            }
            return (
                telemetry: FirmwareMotionTelemetry.analyze(v18Slice),
                motionSource: FirmwareMotionTelemetry.MotionSourceSelection(
                    provenance: provenance,
                    r21Seconds: imuSlice.count,
                    r22Tag6Seconds: v22AccelSlice.count,
                    r22Tag5DuplicateSuppressedCount: r22Tag5Dupes,
                    selectedMeanMovementG: selectedMean
                ),
                shadowVitals: FirmwareMotionTelemetry.shadowVitalQuality(v18Slice)
            )
        }

        func queryLiveMeasurement(
            expectedDeviceID: String,
            nowUnix: Int,
            maxFreshnessSeconds: Int = 15,
            liveIMU: NativeDeepTelemetry.Motion? = nil,
            liveStatus: WhoopStatusPacket? = nil,
            ecgSummary: NativeDeepTelemetry.ECGSummary? = nil,
            minArchiveRevision: Int = 0
        ) -> LiveMeasurementFeatureQuery {
            guard isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision) else {
                return LiveMeasurementFeatureQuery(
                    staleOrMismatched: true,
                    observedAtUnix: nil,
                    liveMotionIntensityG: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .type43LiveIMU, physicalUnit: "g"),
                    liveAngularVelocityDPS: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .type43LiveIMU, physicalUnit: "deg/s"),
                    electrodeContact: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v17FilteredECG, physicalUnit: "bool"),
                    batteryMV: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "mV"),
                    ecgVariabilityRaw: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v17FilteredECG, physicalUnit: "raw_u16")
                )
            }
            let liveIMUUnix = liveIMU.map { Int($0.unix) }
            let liveAge = liveIMUUnix.map { nowUnix - $0 }
            let liveFresh = clockReliable
                && (liveAge.map { $0 >= 0 && $0 <= maxFreshnessSeconds } ?? false)
            let imuClockUnreliable = liveIMU != nil
                && (!clockReliable || (liveAge.map { $0 < 0 } ?? false))
            let liveAccel = liveFresh ? liveIMU?.qualifiedCenteredAccelerationRMSG : nil
            let accelAvailable = liveAccel != nil
            let motionFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: accelAvailable ? liveIMUUnix : nil,
                revision: .type43LiveIMU,
                physicalUnit: "g",
                value: liveAccel,
                signalQuality: accelAvailable ? 1.0 : nil,
                coverageFraction: accelAvailable ? 1.0 : 0.0,
                freshnessSeconds: liveAge,
                artifactStatus: imuClockUnreliable ? .clockUnreliable : (accelAvailable ? .clean : .missingData),
                calibrationStatus: .validatedCandidate,
                confidence: accelAvailable ? .high : .unavailable
            )
            let liveGyro = liveFresh ? liveIMU?.qualifiedAngularVelocityRMSDPS : nil
            let gyroAvailable = liveGyro != nil
            let gyroFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: gyroAvailable ? liveIMUUnix : nil,
                revision: .type43LiveIMU,
                physicalUnit: "deg/s",
                value: liveGyro,
                signalQuality: gyroAvailable ? 1.0 : nil,
                coverageFraction: gyroAvailable ? 1.0 : 0.0,
                freshnessSeconds: liveAge,
                artifactStatus: imuClockUnreliable ? .clockUnreliable : (gyroAvailable ? .clean : .missingData),
                calibrationStatus: .validatedCandidate,
                confidence: gyroAvailable ? .high : .unavailable
            )
            let ecgUnix = ecgSummary.map { Int($0.unix) }
            let ecgAge = ecgUnix.map { nowUnix - $0 }
            let ecgFresh = clockReliable && ecgSummary?.packetType == 43
                && (ecgAge.map { $0 >= 0 && $0 <= maxFreshnessSeconds } ?? false)
            let liveECG = ecgFresh ? ecgSummary : nil
            let ecgClockUnreliable = ecgSummary != nil
                && (!clockReliable || (ecgAge.map { $0 < 0 } ?? false))
            let contactFeature = PhysiologicalFeature<Bool>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: ecgFresh ? ecgUnix : nil,
                revision: ecgSummary?.revision == 16 ? .v16RawECG : .v17FilteredECG,
                physicalUnit: "bool",
                value: liveECG?.electrodePresent,
                signalQuality: nil,
                coverageFraction: liveECG == nil ? 0 : 1,
                freshnessSeconds: ecgAge,
                artifactStatus: ecgClockUnreliable ? .clockUnreliable : (liveECG.map { $0.electrodePresent ? .clean : .electrodeOffBody } ?? .missingData),
                calibrationStatus: .uncalibratedRaw,
                confidence: liveECG == nil ? .unavailable : .low
            )
            let mvFeature = PhysiologicalFeature<Int>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: nowUnix,
                revision: .v18Biometric,
                physicalUnit: "mV",
                value: liveStatus?.batteryMV,
                signalQuality: liveStatus?.batteryMV == nil ? nil : 1.0,
                coverageFraction: liveStatus?.batteryMV == nil ? 0 : 1,
                freshnessSeconds: 0,
                artifactStatus: liveStatus?.batteryMV == nil ? .missingData : .clean,
                calibrationStatus: .calibrated,
                confidence: liveStatus?.batteryMV == nil ? .unavailable : .high
            )
            let varFeature = PhysiologicalFeature<UInt16>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: liveECG?.variabilityRaw != nil ? ecgUnix : nil,
                revision: ecgSummary?.revision == 16 ? .v16RawECG : .v17FilteredECG,
                physicalUnit: "raw_u16",
                value: liveECG?.variabilityRaw,
                signalQuality: nil,
                coverageFraction: liveECG?.variabilityRaw == nil ? 0 : 1,
                freshnessSeconds: ecgAge,
                artifactStatus: ecgClockUnreliable ? .clockUnreliable : .missingData,
                calibrationStatus: .uncalibratedRaw,
                confidence: liveECG?.variabilityRaw == nil ? .unavailable : .low
            )
            return LiveMeasurementFeatureQuery(
                staleOrMismatched: false,
                observedAtUnix: [accelAvailable || gyroAvailable ? liveIMUUnix : nil,
                                 ecgFresh ? ecgUnix : nil].compactMap { $0 }.max(),
                liveMotionIntensityG: motionFeature,
                liveAngularVelocityDPS: gyroFeature,
                electrodeContact: contactFeature,
                batteryMV: mvFeature,
                ecgVariabilityRaw: varFeature
            )
        }

        private func qualifiedV20OpticalQuality(
            _ v20Rows: [V20SecondSummary], total: Double
        ) -> PhysiologicalFeature<Double> {
            // Keep received coverage distinct from qualified evidence coverage.
            // A conflicting or unsupported second cannot establish clean optical quality.
            let qualifiedV20 = v20Rows.filter {
                $0.sampleRateHz == 25 && $0.isConflictFreeClean25Hz
                    && $0.saturatedSamples == 0 && $0.flatlineSlots == 0
                    && ($0.validFraction.map { $0.isFinite && (0...1).contains($0) } ?? false)
            }
            let v20CleanFractions = qualifiedV20.compactMap(\.validFraction)
            let optVal = v20CleanFractions.isEmpty ? nil : Stats.mean(v20CleanFractions)
            let qualifiedOptCov = Double(qualifiedV20.count) / total
            let optArtifact: FeatureArtifactStatus = {
                if v20Rows.contains(where: { $0.hasConflictingFrames || $0.saturatedSamples > 0 }) { return .opticalSaturation }
                if v20Rows.contains(where: { $0.sampleRateHz != 25 }) { return .unsupportedSampleRate }
                if v20Rows.contains(where: { $0.flatlineSlots > 0 }) { return .flatline }
                return optVal == nil ? .missingData : .clean
            }()
            return PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: qualifiedV20.last?.unix,
                revision: .v20OpticalPPG,
                physicalUnit: "ratio",
                value: optVal,
                signalQuality: optVal,
                coverageFraction: qualifiedOptCov,
                freshnessSeconds: 0,
                artifactStatus: optArtifact,
                calibrationStatus: .validatedCandidate,
                confidence: optVal.map { value in
                    guard optArtifact == .clean else { return .low }
                    return value >= 0.8 && qualifiedOptCov >= 0.5 ? .high : .moderate
                } ?? .unavailable
            )
        }

        func queryDailyWindow(
            expectedDeviceID: String,
            startUnix: Int,
            endUnixExclusive: Int,
            minArchiveRevision: Int = 0
        ) -> DailyWindowFeatureQuery {
            guard isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                  clockReliable,
                  endUnixExclusive > startUnix else {
                let reasonArtifact: FeatureArtifactStatus = clockReliable ? .missingData : .clockUnreliable
                return DailyWindowFeatureQuery(
                    staleOrMismatched: !isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                    startUnix: startUnix,
                    endUnixExclusive: endUnixExclusive,
                    sampleCount: 0,
                    skinTempC: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "degC", artifactStatus: reasonArtifact),
                    opticalQuality: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v20OpticalPPG, physicalUnit: "ratio", artifactStatus: reasonArtifact),
                    spo2CandidatePct: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "pct", artifactStatus: reasonArtifact),
                    imuActiveSeconds: 0,
                    ecgObservationSeconds: 0
                )
            }
            let width = Double(endUnixExclusive - startUnix)
            let range = startUnix..<endUnixExclusive
            let v18Rows = range.compactMap { v18ByUnix[$0] }
            let temps = v18Rows.filter(\.wearing).compactMap(\.skinTempC).filter { (20...43).contains($0) }
            let spo2 = v18Rows.filter {
                $0.wearing && $0.spo2CandidateKind == .pct && $0.opticalSaturated != true
            }.compactMap(\.spo2CandidatePct).map(Double.init)
            let v20Rows = range.compactMap { v20ByUnix[$0] }
            let opticalFeature = qualifiedV20OpticalQuality(v20Rows, total: width)
            let imuRows = range.compactMap { imuByUnix[$0] }.filter { $0.qualifiedCenteredAccelerationRMSG != nil }
            let ecgCount = range.filter { ecgByUnix[$0] != nil }.count

            return DailyWindowFeatureQuery(
                staleOrMismatched: false,
                startUnix: startUnix,
                endUnixExclusive: endUnixExclusive,
                sampleCount: v18Rows.count,
                skinTempC: PhysiologicalFeature(
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: v18Rows.last?.unix,
                    revision: .v18Biometric, physicalUnit: "degC",
                    value: temps.isEmpty ? nil : Stats.median(temps),
                    signalQuality: Double(temps.count) / width,
                    coverageFraction: Double(temps.count) / width,
                    freshnessSeconds: 0,
                    artifactStatus: temps.isEmpty ? .missingData : .clean,
                    calibrationStatus: .calibrated,
                    confidence: temps.count >= 300 ? .high : (temps.isEmpty ? .unavailable : .low)
                ),
                opticalQuality: opticalFeature,
                spo2CandidatePct: PhysiologicalFeature(
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: v18Rows.last?.unix,
                    revision: .v18Biometric, physicalUnit: "pct",
                    value: spo2.isEmpty ? nil : Stats.median(spo2),
                    signalQuality: Double(spo2.count) / width,
                    coverageFraction: Double(spo2.count) / width,
                    freshnessSeconds: 0,
                    artifactStatus: spo2.isEmpty ? .missingData : .clean,
                    calibrationStatus: .uncalibratedRaw,
                    confidence: spo2.isEmpty ? .unavailable : .low
                ),
                imuActiveSeconds: imuRows.filter { $0.centeredAccelerationRMSG >= 0.08 }.count,
                ecgObservationSeconds: ecgCount
            )
        }
    }

    // MARK: - Snapshot Builder

        static func prefersV20(_ candidate: V20SecondSummary, over existing: V20SecondSummary) -> Bool {
            if candidate.isConflictFreeClean25Hz != existing.isConflictFreeClean25Hz {
                return candidate.isConflictFreeClean25Hz
            }
            let cand25 = candidate.sampleRateHz == 25
            let exist25 = existing.sampleRateHz == 25
            if cand25 != exist25 { return cand25 }
            let candClean = candidate.saturatedSamples == 0 && candidate.flatlineSlots == 0
            let existClean = existing.saturatedSamples == 0 && existing.flatlineSlots == 0
            if candClean != existClean { return candClean }
            let candFrac = candidate.validFraction ?? -1
            let existFrac = existing.validFraction ?? -1
            if candFrac != existFrac { return candFrac > existFrac }
            if candidate.activeBlockCount != existing.activeBlockCount {
                return candidate.activeBlockCount > existing.activeBlockCount
            }
            return candidate.distinctEmitterConfigs > existing.distinctEmitterConfigs
        }

        static func prefersV26(_ candidate: V26SecondSummary, over existing: V26SecondSummary) -> Bool {
            if candidate.isMorphologyEligible25Hz != existing.isMorphologyEligible25Hz { return candidate.isMorphologyEligible25Hz }
            if candidate.isStructural25Hz != existing.isStructural25Hz { return candidate.isStructural25Hz }
            let cand25 = candidate.sampleRateHz == 25
            let exist25 = existing.sampleRateHz == 25
            if cand25 != exist25 { return cand25 }
            if candidate.outOfRangeCount != existing.outOfRangeCount {
                return candidate.outOfRangeCount < existing.outOfRangeCount
            }
            return candidate.pipStateCounter > existing.pipStateCounter
        }

        static func build(
            deviceID: String,
            archiveRevision: Int,
            hydrationGeneration: Int,
            samples: [V18Sample],
            deepFrames: [[UInt8]],
            clockReliable: Bool = true,
            persistedV20Bursts: [V20OpticalRespiratoryEvidence.Candidate] = [],
            persistedV26Bursts: [V26RespiratoryEvidence.Candidate] = [],
            persistedIMUSummaries: [V21SecondSummary] = [],
            now: Date = Date()
        ) -> Snapshot {
            let maxPlausibleUnix = Int(now.timeIntervalSince1970) + 300
            func isPlausibleUnix(_ u: Int) -> Bool {
                u >= DataRangeResponse.minPlausibleUnix && u <= maxPlausibleUnix
            }

            // Compute retention cutoff BEFORE full decode/dictionary growth so
            // multi-day archives never allocate beyond the 72-hour window.
            func headerUnix(_ frame: [UInt8]) -> Int? {
                guard frame.count >= 11 else { return nil }
                let u = UInt32(frame[7])
                    | (UInt32(frame[8]) << 8)
                    | (UInt32(frame[9]) << 16)
                    | (UInt32(frame[10]) << 24)
                return Int(u)
            }

            var maxUnix: Int?
            for sample in samples where isPlausibleUnix(sample.unix) {
                if maxUnix.map({ sample.unix > $0 }) ?? true { maxUnix = sample.unix }
            }
            for frame in deepFrames {
                if let u = headerUnix(frame), isPlausibleUnix(u), maxUnix.map({ u > $0 }) ?? true {
                    maxUnix = u
                }
            }
            for summary in persistedIMUSummaries where isPlausibleUnix(summary.unix) {
                if maxUnix.map({ summary.unix > $0 }) ?? true { maxUnix = summary.unix }
            }
            let cutoff = maxUnix.map { $0 - maxRetainedSeconds }

            var droppedClockRecords = 0
            var canonicalV18: [Int: V18Sample] = [:]
            canonicalV18.reserveCapacity(min(samples.count, maxRetainedSeconds))
            for sample in samples {
                guard isPlausibleUnix(sample.unix) else {
                    droppedClockRecords += 1
                    continue
                }
                if let cutoff, sample.unix < cutoff { continue }
                if let existing = canonicalV18[sample.unix],
                   !HistoricalRecordSelection.prefers(sample, over: existing) { continue }
                canonicalV18[sample.unix] = sample
            }

            var imuByUnix: [Int: V21SecondSummary] = [:]
            if !persistedIMUSummaries.isEmpty {
                imuByUnix.reserveCapacity(min(persistedIMUSummaries.count, maxRetainedSeconds))
                for summary in persistedIMUSummaries {
                    guard isPlausibleUnix(summary.unix) else { droppedClockRecords += 1; continue }
                    if let cutoff, summary.unix < cutoff { continue }
                    if let existing = imuByUnix[summary.unix] {
                        imuByUnix[summary.unix] = V21SecondSummary.merge(existing, with: summary)
                    } else {
                        imuByUnix[summary.unix] = summary
                    }
                }
            }
            var v20ByUnix: [Int: V20SecondSummary] = [:]
            var v20RecordsByUnix: [Int: Gen5V20Record] = [:]
            var v22Evidence = V22EvidenceAccumulator()
            var v26ByUnix: [Int: V26SecondSummary] = [:]
            var v26RecordsByUnix: [Int: Gen5V26Record] = [:]
            var ecgByUnix: [Int: ECGSecondSummary] = [:]
            var rawECGByUnix: [Int: ECGSecondSummary] = [:]
            var filteredECGByUnix: [Int: ECGSecondSummary] = [:]
            var rawECGPayloads: [Int: [UInt8]] = [:]
            var filteredECGPayloads: [Int: [UInt8]] = [:]

            // Ignore only the equivalent live/history transport byte. Do
            // not treat matching counts or quality flags as matching payloads.
            func recordECG(_ candidate: ECGSecondSummary, frame: [UInt8],
                           into rows: inout [Int: ECGSecondSummary],
                           payloads: inout [Int: [UInt8]]) {
                let unix = candidate.unix
                var payload = frame
                payload[0] = 0x2F
                if let existing = rows[unix], let old = payloads[unix] {
                    let conflict = existing.hasConflictingFrames || old != payload
                    // Stable representative regardless of input order.
                    let preferNew = candidate.sampleCount > existing.sampleCount
                        || (candidate.sampleCount == existing.sampleCount && payload.lexicographicallyPrecedes(old))
                    var winner = preferNew ? candidate : existing
                    winner.hasConflictingFrames = conflict
                    rows[unix] = winner
                    if preferNew { payloads[unix] = payload }
                } else {
                    rows[unix] = candidate
                    payloads[unix] = payload
                }
            }

            for frame in deepFrames {
                if let rawU = headerUnix(frame) {
                    guard isPlausibleUnix(rawU) else {
                        droppedClockRecords += 1
                        continue
                    }
                    if let cutoff, rawU < cutoff { continue }
                }
                if let candidate = V21SecondSummary.from(frame: frame) {
                    let unix = candidate.unix
                    guard isPlausibleUnix(unix) else { droppedClockRecords += 1; continue }
                    if let existing = imuByUnix[unix] {
                        imuByUnix[unix] = V21SecondSummary.merge(existing, with: candidate)
                    } else {
                        imuByUnix[unix] = candidate
                    }
                } else if let v20 = Gen5V20Record.decode(frame) {
                    let unix = Int(v20.header.unix)
                    guard isPlausibleUnix(unix) else { droppedClockRecords += 1; continue }
                    var q = Gen5V20DrainQuality()
                    q.record(v20)
                    let activeBlocks = v20.blocks.filter { !$0.detectorA.samples.isEmpty || !$0.detectorB.samples.isEmpty }
                    let coverage = v20.clean25HzCoverage
                    let configs = coverage.drivenEmitterConfigurations
                    let clean25 = coverage.drivenSlots > 0
                        && (q.validSampleFraction ?? 0) >= 0.9
                        && q.saturatedSamples == 0 && q.flatlineSlots == 0
                    let candidate = V20SecondSummary(
                        unix: unix,
                        sampleRateHz: v20.sampleRateHz,
                        activeBlockCount: activeBlocks.count,
                        distinctEmitterConfigs: configs,
                        validFraction: q.validSampleFraction,
                        saturatedSamples: q.saturatedSamples,
                        flatlineSlots: q.flatlineSlots,
                        hasClean25HzChannel: clean25,
                        hasConflictingFrames: false
                    )
                    if let existing = v20ByUnix[unix] {
                        // Equal quality summaries do not establish duplicate
                        // waveforms. Gen5V20Record retains the raw body.
                        let same = v20RecordsByUnix[unix] == v20
                        let conflicted = existing.hasConflictingFrames || !same
                        var winner = prefersV20(candidate, over: existing) ? candidate : existing
                        winner.hasConflictingFrames = conflicted
                        v20ByUnix[unix] = winner
                        if prefersV20(candidate, over: existing) {
                            v20RecordsByUnix[unix] = v20
                        }
                    } else {
                        v20ByUnix[unix] = candidate
                        v20RecordsByUnix[unix] = v20
                    }
                } else if let v22 = Gen5V22Record.decode(frame) {
                    let unix = Int(v22.header.unix)
                    guard isPlausibleUnix(unix) else { droppedClockRecords += 1; continue }
                    v22Evidence.ingest(v22)
                } else if let v26 = Gen5V26Record.decode(frame) {
                    let unix = Int(v26.header.unix)
                    guard isPlausibleUnix(unix) else { droppedClockRecords += 1; continue }
                    let candidate = V26SecondSummary.from(record: v26)
                    if let existing = v26ByUnix[unix] {
                        // Equal delta RMS does not prove equal reconstructed
                        // waveform, acquisition state, timing or flags.
                        let same = v26RecordsByUnix[unix] == v26
                        let conflicted = existing.hasConflictingFrames || !same
                        var winner = prefersV26(candidate, over: existing) ? candidate : existing
                        winner.hasConflictingFrames = conflicted
                        v26ByUnix[unix] = winner
                        if prefersV26(candidate, over: existing) {
                            v26RecordsByUnix[unix] = v26
                        }
                    } else {
                        v26ByUnix[unix] = candidate
                        v26RecordsByUnix[unix] = v26
                    }
                } else if let rawECG = MGRawECGPacket.decodeVerifiedInner(frame) {
                    let unix = Int(rawECG.strapSeconds)
                    guard isPlausibleUnix(unix) else { droppedClockRecords += 1; continue }
                    let candidate = ECGSecondSummary(
                        unix: unix, revision: 16, qualityCode: rawECG.status.qualityCode,
                        electrodePresent: rawECG.status.presence, progressRaw: rawECG.status.progressRaw,
                        classifierCode: rawECG.status.classifierCode, sampleCount: rawECG.samples.count,
                        variabilityRaw: rawECG.status.variabilityRaw, heartKeyStressRaw: rawECG.status.heartKeyStressRaw,
                        wireSignalShape: rawECG.wireSignalShape, unreadableFlagsRaw: rawECG.status.flagsRaw
                    )
                    recordECG(candidate, frame: frame, into: &rawECGByUnix, payloads: &rawECGPayloads)
                } else if let filteredECG = MGEcgPacket.decodeVerifiedInner(frame), let status = filteredECG.status {
                    let unix = Int(filteredECG.strapSeconds)
                    guard isPlausibleUnix(unix) else { droppedClockRecords += 1; continue }
                    let candidate = ECGSecondSummary(
                        unix: unix, revision: 17, qualityCode: status.qualityCode,
                        electrodePresent: status.presence, progressRaw: status.progressRaw,
                        classifierCode: status.classifierCode, sampleCount: filteredECG.samples.count,
                        variabilityRaw: status.variabilityRaw, heartKeyStressRaw: status.heartKeyStressRaw,
                        wireSignalShape: filteredECG.wireSignalShape, unreadableFlagsRaw: status.flagsRaw
                    )
                    recordECG(candidate, frame: frame, into: &filteredECGByUnix, payloads: &filteredECGPayloads)
                }
            }

            // Preserve independent raw and filtered streams. Only an exact
            // same-identity, same-status pair can prefer a varying R16 over a
            // flatline/status-only R17 for the diagnostic projection.
            for unix in Set(rawECGByUnix.keys).union(filteredECGByUnix.keys) {
                ecgByUnix[unix] = ECGSecondSummary.representative(
                    raw: rawECGByUnix[unix], filtered: filteredECGByUnix[unix],
                    rawPayload: rawECGPayloads[unix], filteredPayload: filteredECGPayloads[unix])
            }

            let v22Snapshot = v22Evidence.finalize()

            // Replay canonical winning optical records in strict chronological order so
            // duplicate/out-of-order frames produce deterministic burst candidates.
            var v20Resp = V20OpticalRespiratoryEvidence()
            for unix in v20RecordsByUnix.keys.sorted() {
                if v20ByUnix[unix]?.hasConflictingFrames == true { continue }
                if let rec = v20RecordsByUnix[unix] { v20Resp.ingest(rec) }
            }
            var v26Resp = V26RespiratoryEvidence()
            for unix in v26RecordsByUnix.keys.sorted() {
                if v26ByUnix[unix]?.hasConflictingFrames == true { continue }
                if let rec = v26RecordsByUnix[unix] { v26Resp.ingest(rec) }
            }

            var v20BurstMap: [UInt32: V20OpticalRespiratoryEvidence.Candidate] = [:]
            var persistedV20Ends: Set<UInt32> = []
            for item in persistedV20Bursts {
                if let cutoff, Int(item.endUnix) < cutoff { continue }
                let windowConflict = (Int(item.endUnix) - 39...Int(item.endUnix)).contains {
                    v20ByUnix[$0]?.hasConflictingFrames == true
                }
                if windowConflict { continue }
                v20BurstMap[item.endUnix] = item
                persistedV20Ends.insert(item.endUnix)
            }
            for item in v20Resp.acceptedBursts {
                if !persistedV20Ends.contains(item.endUnix),
                   persistedV20Ends.contains(where: { abs(Int($0) - Int(item.endUnix)) < 40 }) {
                    // Bounded recentFrames replay began mid-run with a shifted 40 s phase;
                    // preserve the canonical persisted burst instead of emitting overlapping duplicates.
                    continue
                }
                v20BurstMap[item.endUnix] = item
            }

            var v26BurstMap: [UInt32: V26RespiratoryEvidence.Candidate] = [:]
            var persistedV26Ends: Set<UInt32> = []
            for item in persistedV26Bursts {
                if let cutoff, Int(item.endUnix) < cutoff { continue }
                let windowConflict = (Int(item.endUnix) - 39...Int(item.endUnix)).contains {
                    v26ByUnix[$0]?.hasConflictingFrames == true
                }
                if windowConflict { continue }
                v26BurstMap[item.endUnix] = item
                persistedV26Ends.insert(item.endUnix)
            }
            for item in v26Resp.acceptedBursts {
                if !persistedV26Ends.contains(item.endUnix),
                   persistedV26Ends.contains(where: { abs(Int($0) - Int(item.endUnix)) < 40 }) {
                    continue
                }
                v26BurstMap[item.endUnix] = item
            }

            return Snapshot(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                hydrationGeneration: hydrationGeneration,
                builtAtUnix: Int(now.timeIntervalSince1970),
                clockReliable: clockReliable,
                droppedImplausibleClockRecords: droppedClockRecords,
                v18ByUnix: canonicalV18,
                imuByUnix: imuByUnix,
                v20ByUnix: v20ByUnix,
                v22ByUnix: v22Snapshot.representatives,
                v26ByUnix: v26ByUnix,
                ecgByUnix: ecgByUnix,
                v20RespiratoryBursts: v20BurstMap.values.sorted { $0.endUnix < $1.endUnix },
                v26RespiratoryBursts: v26BurstMap.values.sorted { $0.endUnix < $1.endUnix },
                rawECGByUnix: rawECGByUnix,
                filteredECGByUnix: filteredECGByUnix,
                v22LayoutEvidenceByUnix: v22Snapshot.layouts
            )
        }
    }
