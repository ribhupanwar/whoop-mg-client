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
        let distinctEmitterConfigs: Int
        let validFraction: Double?
        let saturatedSamples: Int
        let flatlineSlots: Int
        let hasClean25HzChannel: Bool
    }

    struct V21SecondSummary: Equatable {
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
    }

    struct V26SecondSummary: Equatable {
        let unix: Int
        let sampleRateHz: Int
        let pipStateCounter: UInt16
        let deltaRMSADC: Double?
        let outOfRangeCount: Int
        let hasAmbiguousDeltas: Bool
        let accelDeltaG: Double?
        var isClean25Hz: Bool {
            sampleRateHz == 25 && outOfRangeCount == 0 && !hasAmbiguousDeltas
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
        let v26Valid25HzCoverageFraction: Double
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

    struct Snapshot: Equatable {
        let deviceID: String
        let archiveRevision: Int
        let hydrationGeneration: Int
        let builtAtUnix: Int
        let v18ByUnix: [Int: V18Sample]
        let imuByUnix: [Int: V21SecondSummary]
        let v20ByUnix: [Int: V20SecondSummary]
        let v22ByUnix: [Int: V22SecondSummary]
        let v26ByUnix: [Int: V26SecondSummary]
        let ecgByUnix: [Int: ECGSecondSummary]
        let v20RespiratoryBursts: [V20OpticalRespiratoryEvidence.Candidate]
        let v26RespiratoryBursts: [V26RespiratoryEvidence.Candidate]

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

            let imuRows = range.compactMap { imuByUnix[$0] }
            let imuCov = Double(imuRows.count) / Double(width)
            let imuIntensity = imuRows.isEmpty ? nil : Stats.mean(imuRows.map(\.centeredAccelerationRMSG))
            let imuGyro = imuRows.isEmpty ? nil : Stats.mean(imuRows.map(\.angularVelocityRMSDPS))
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
                observedAtUnix: imuRows.last?.unix,
                revision: .v21HighFreqIMU,
                physicalUnit: "deg/s",
                value: imuGyro,
                signalQuality: imuCov,
                coverageFraction: imuCov,
                freshnessSeconds: 0,
                artifactStatus: imuRows.isEmpty ? .missingData : .clean,
                calibrationStatus: .validatedCandidate,
                confidence: imuCov >= 0.6 ? .high : (imuRows.isEmpty ? .unavailable : .moderate)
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
                        let satPenalty = row.saturatedSamples > 0 || row.flatlineSlots > 0 ? 0.4 : 1.0
                        scores.append(frac * satPenalty)
                    }
                }
                for row in v26Rows where row.sampleRateHz == 25 {
                    scores.append(row.isClean25Hz ? 1.0 : 0.4)
                }
                return scores.isEmpty ? nil : Stats.mean(scores)
            }()
            let opticalHasSaturation = v20Rows.contains { $0.saturatedSamples > 0 } || v26Rows.contains { $0.outOfRangeCount > 0 }
            let opticalHasNon25 = v20Rows.contains { $0.sampleRateHz != 25 } || v26Rows.contains { $0.sampleRateHz != 25 }
            let optCov = Double(Set(v20Rows.map(\.unix)).union(v26Rows.map(\.unix)).count) / Double(width)
            let optArtifact: FeatureArtifactStatus = opticalQualityScore == nil
                ? .missingData
                : (opticalHasNon25 ? .unsupportedSampleRate : (opticalHasSaturation ? .opticalSaturation : .clean))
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

            // Match nearby V26 / V20 40s respiratory bursts whose endUnix sits inside [epochStartUnix, epochEndUnixExclusive + 39].
            let matchingV26Resp = v26RespiratoryBursts.filter {
                Int($0.endUnix) >= epochStartUnix && Int($0.endUnix) < epochEndUnixExclusive + 40
            }.map(\.breathsPerMinute)
            let matchingV20Resp = v20RespiratoryBursts.filter {
                Int($0.endUnix) >= epochStartUnix && Int($0.endUnix) < epochEndUnixExclusive + 40
            }.map(\.breathsPerMinute)
            let combinedResp = matchingV26Resp + matchingV20Resp
            let respValue = combinedResp.isEmpty ? nil : Stats.median(combinedResp)
            let respFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: respValue == nil ? nil : epochEndUnixExclusive - 1,
                revision: !matchingV26Resp.isEmpty && matchingV20Resp.isEmpty ? .v26PIPWaveform
                    : (matchingV26Resp.isEmpty && !matchingV20Resp.isEmpty ? .v20OpticalPPG : .mixed),
                physicalUnit: "rpm",
                value: respValue,
                signalQuality: respValue == nil ? nil : (matchingV26Resp.isEmpty ? 0.75 : 0.85),
                coverageFraction: respValue == nil ? 0 : 1,
                freshnessSeconds: 0,
                artifactStatus: respValue == nil ? .missingData : .clean,
                calibrationStatus: .validatedCandidate,
                confidence: respValue == nil ? .unavailable : (combinedResp.count >= 2 ? .high : .moderate)
            )

            let ecgRows = range.compactMap { ecgByUnix[$0] }
            let latestECG = ecgRows.last
            let ecgFeature = PhysiologicalFeature<UInt8>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: latestECG?.unix,
                revision: latestECG?.revision == 16 ? .v16RawECG : .v17FilteredECG,
                physicalUnit: "code",
                value: latestECG?.qualityCode,
                signalQuality: latestECG.map { min(1.0, Double($0.progressRaw) / 100.0) },
                coverageFraction: Double(ecgRows.count) / Double(width),
                freshnessSeconds: 0,
                artifactStatus: latestECG.map { $0.electrodePresent ? .clean : .electrodeOffBody } ?? .missingData,
                calibrationStatus: .uncalibratedRaw,
                confidence: latestECG.map { $0.electrodePresent ? .moderate : .low } ?? .unavailable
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
                ecgQualityCode: ecgFeature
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
                  end > start else {
                return SleepSessionFeatureQuery(
                    staleOrMismatched: true,
                    sleepSessionID: session.lifecycleID,
                    startUnix: start,
                    endUnixExclusive: end,
                    v18CoverageFraction: 0,
                    imuCoverageFraction: 0,
                    v20CoverageFraction: 0,
                    v22CoverageFraction: 0,
                    v26Valid25HzCoverageFraction: 0,
                    v20RespiratoryBursts: [],
                    v26RespiratoryBursts: [],
                    meanIMUCenteredAccelG: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "g"),
                    opticalSignalQuality: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .mixed, physicalUnit: "ratio"),
                    ecgRecordCount: 0
                )
            }
            let total = Double(end - start)
            let range = start..<end
            let v18Count = range.filter { v18ByUnix[$0] != nil }.count
            let imuRows = range.compactMap { imuByUnix[$0] }
            let v20Rows = range.compactMap { v20ByUnix[$0] }
            let v22Count = range.filter { v22ByUnix[$0] != nil }.count
            let v26ValidCount = range.filter { v26ByUnix[$0]?.isClean25Hz == true }.count
            let v20Bursts = v20RespiratoryBursts.filter {
                let burstStart = Int($0.endUnix) - (V20OpticalRespiratoryEvidence.seconds - 1)
                return burstStart >= start && Int($0.endUnix) < end
            }
            let v26Bursts = v26RespiratoryBursts.filter {
                let burstStart = Int($0.endUnix) - (V26RespiratoryEvidence.seconds - 1)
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

            let v20CleanFractions = v20Rows.compactMap(\.validFraction)
            let optVal = v20CleanFractions.isEmpty ? nil : Stats.mean(v20CleanFractions)
            let optCov = Double(v20Rows.count) / total
            let optFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: v20Rows.last?.unix,
                revision: .v20OpticalPPG,
                physicalUnit: "ratio",
                value: optVal,
                signalQuality: optVal,
                coverageFraction: optCov,
                freshnessSeconds: 0,
                artifactStatus: optVal == nil ? .missingData : .clean,
                calibrationStatus: .validatedCandidate,
                confidence: optVal.map { $0 >= 0.8 ? .high : .moderate } ?? .unavailable
            )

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
                  session.endUnix >= session.startUnix else {
                return ActivityFeatureQuery(
                    staleOrMismatched: true,
                    activityID: session.id,
                    kind: session.kind,
                    startUnix: session.startUnix,
                    endUnix: session.endUnix,
                    meanHRBPM: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "bpm"),
                    imuMovementIntensityG: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "g"),
                    imuAngularVelocityDPS: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v21HighFreqIMU, physicalUnit: "deg/s"),
                    v22MovementG: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v22TaggedTelemetry, physicalUnit: "g"),
                    motionArtifactFraction: nil,
                    pairedSecondCount: 0,
                    imuSecondCount: 0
                )
            }
            let range = session.startUnix...session.endUnix
            let width = Double(max(1, session.endUnix - session.startUnix + 1))
            let v18Rows = range.compactMap { v18ByUnix[$0] }.filter { $0.wearing && (35...220).contains($0.heartRate) }
            let imuRows = range.compactMap { imuByUnix[$0] }
            let v22Accel = range.compactMap { v22ByUnix[$0]?.accelCenteredRMSG }

            let hrCov = Double(v18Rows.count) / width
            let meanHR = v18Rows.isEmpty ? nil : Stats.mean(v18Rows.map { Double($0.heartRate) })
            let imuCov = Double(imuRows.count) / width
            let meanAccel = imuRows.isEmpty ? nil : Stats.mean(imuRows.map(\.centeredAccelerationRMSG))
            let meanGyro = imuRows.isEmpty ? nil : Stats.mean(imuRows.map(\.angularVelocityRMSDPS))
            let v22Cov = Double(v22Accel.count) / width
            let meanV22 = v22Accel.isEmpty ? nil : Stats.mean(v22Accel)

            let paired = range.filter { v18ByUnix[$0] != nil && imuByUnix[$0] != nil }.count
            let highMotionCount = imuRows.filter { $0.centeredAccelerationRMSG >= 0.08 }.count
            let artifactFrac = imuRows.isEmpty ? nil : Double(highMotionCount) / Double(imuRows.count)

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
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: imuRows.last?.unix,
                    revision: .v21HighFreqIMU, physicalUnit: "deg/s", value: meanGyro,
                    signalQuality: imuCov, coverageFraction: imuCov, freshnessSeconds: 0,
                    artifactStatus: imuRows.isEmpty ? .missingData : .clean,
                    calibrationStatus: .validatedCandidate,
                    confidence: imuCov >= 0.5 ? .high : (imuRows.isEmpty ? .unavailable : .moderate)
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
                imuSecondCount: imuRows.count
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
            let liveFresh = liveAge.map { $0 >= 0 && $0 <= maxFreshnessSeconds } ?? false
            let motionFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: liveIMUUnix,
                revision: .type43LiveIMU,
                physicalUnit: "g",
                value: liveFresh ? liveIMU?.centeredAccelerationRMSG : nil,
                signalQuality: liveFresh ? 1.0 : nil,
                coverageFraction: liveFresh ? 1.0 : 0.0,
                freshnessSeconds: liveAge,
                artifactStatus: liveIMU == nil ? .missingData : (liveFresh ? .clean : .clockUnreliable),
                calibrationStatus: .validatedCandidate,
                confidence: liveFresh ? .high : .unavailable
            )
            let gyroFeature = PhysiologicalFeature<Double>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: liveIMUUnix,
                revision: .type43LiveIMU,
                physicalUnit: "deg/s",
                value: liveFresh ? liveIMU?.angularVelocityRMSDPS : nil,
                signalQuality: liveFresh ? 1.0 : nil,
                coverageFraction: liveFresh ? 1.0 : 0.0,
                freshnessSeconds: liveAge,
                artifactStatus: liveIMU == nil ? .missingData : (liveFresh ? .clean : .clockUnreliable),
                calibrationStatus: .validatedCandidate,
                confidence: liveFresh ? .high : .unavailable
            )
            let ecgUnix = ecgSummary.map { Int($0.unix) }
            let ecgAge = ecgUnix.map { nowUnix - $0 }
            let contactFeature = PhysiologicalFeature<Bool>(
                deviceID: deviceID,
                archiveRevision: archiveRevision,
                observedAtUnix: ecgUnix,
                revision: ecgSummary?.revision == 16 ? .v16RawECG : .v17FilteredECG,
                physicalUnit: "bool",
                value: ecgSummary?.electrodePresent,
                signalQuality: ecgSummary.map { $0.electrodePresent ? 1.0 : 0.0 },
                coverageFraction: ecgSummary == nil ? 0 : 1,
                freshnessSeconds: ecgAge,
                artifactStatus: ecgSummary.map { $0.electrodePresent ? .clean : .electrodeOffBody } ?? .missingData,
                calibrationStatus: .calibrated,
                confidence: ecgSummary == nil ? .unavailable : .high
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
                observedAtUnix: ecgUnix,
                revision: ecgSummary?.revision == 16 ? .v16RawECG : .v17FilteredECG,
                physicalUnit: "raw_u16",
                value: ecgSummary?.variabilityRaw,
                signalQuality: ecgSummary.map { min(1.0, Double($0.progressRaw) / 100.0) },
                coverageFraction: ecgSummary?.variabilityRaw == nil ? 0 : 1,
                freshnessSeconds: ecgAge,
                artifactStatus: ecgSummary?.variabilityRaw == nil ? .missingData : .clean,
                calibrationStatus: .uncalibratedRaw,
                confidence: ecgSummary?.variabilityRaw == nil ? .unavailable : .low
            )
            return LiveMeasurementFeatureQuery(
                staleOrMismatched: false,
                observedAtUnix: [liveIMUUnix, ecgUnix].compactMap { $0 }.max(),
                liveMotionIntensityG: motionFeature,
                liveAngularVelocityDPS: gyroFeature,
                electrodeContact: contactFeature,
                batteryMV: mvFeature,
                ecgVariabilityRaw: varFeature
            )
        }

        func queryDailyWindow(
            expectedDeviceID: String,
            startUnix: Int,
            endUnixExclusive: Int,
            minArchiveRevision: Int = 0
        ) -> DailyWindowFeatureQuery {
            guard isAuthorized(expectedDeviceID: expectedDeviceID, minArchiveRevision: minArchiveRevision),
                  endUnixExclusive > startUnix else {
                return DailyWindowFeatureQuery(
                    staleOrMismatched: true,
                    startUnix: startUnix,
                    endUnixExclusive: endUnixExclusive,
                    sampleCount: 0,
                    skinTempC: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "degC"),
                    opticalQuality: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v20OpticalPPG, physicalUnit: "ratio"),
                    spo2CandidatePct: .unavailable(deviceID: expectedDeviceID, archiveRevision: archiveRevision, revision: .v18Biometric, physicalUnit: "pct"),
                    imuActiveSeconds: 0,
                    ecgObservationSeconds: 0
                )
            }
            let width = Double(endUnixExclusive - startUnix)
            let range = startUnix..<endUnixExclusive
            let v18Rows = range.compactMap { v18ByUnix[$0] }
            let temps = v18Rows.filter(\.wearing).compactMap(\.skinTempC).filter { (20...43).contains($0) }
            let spo2 = v18Rows.filter { $0.wearing && $0.spo2CandidateKind == .pct }
                .compactMap(\.spo2CandidatePct).map(Double.init)
            let v20Rows = range.compactMap { v20ByUnix[$0] }
            let v20Qual = v20Rows.compactMap(\.validFraction)
            let imuRows = range.compactMap { imuByUnix[$0] }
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
                opticalQuality: PhysiologicalFeature(
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: v20Rows.last?.unix,
                    revision: .v20OpticalPPG, physicalUnit: "ratio",
                    value: v20Qual.isEmpty ? nil : Stats.mean(v20Qual),
                    signalQuality: v20Qual.isEmpty ? nil : Stats.mean(v20Qual),
                    coverageFraction: Double(v20Rows.count) / width,
                    freshnessSeconds: 0,
                    artifactStatus: v20Qual.isEmpty ? .missingData : .clean,
                    calibrationStatus: .validatedCandidate,
                    confidence: v20Rows.isEmpty ? .unavailable : .moderate
                ),
                spo2CandidatePct: PhysiologicalFeature(
                    deviceID: deviceID, archiveRevision: archiveRevision, observedAtUnix: v18Rows.last?.unix,
                    revision: .v18Biometric, physicalUnit: "pct",
                    value: spo2.isEmpty ? nil : Stats.median(spo2),
                    signalQuality: Double(spo2.count) / width,
                    coverageFraction: Double(spo2.count) / width,
                    freshnessSeconds: 0,
                    artifactStatus: spo2.isEmpty ? .missingData : .clean,
                    calibrationStatus: .uncalibratedRaw,
                    confidence: .low
                ),
                imuActiveSeconds: imuRows.filter { $0.centeredAccelerationRMSG >= 0.08 }.count,
                ecgObservationSeconds: ecgCount
            )
        }
    }

    // MARK: - Snapshot Builder

    static func build(
        deviceID: String,
        archiveRevision: Int,
        hydrationGeneration: Int,
        samples: [V18Sample],
        deepFrames: [[UInt8]],
        now: Date = Date()
    ) -> Snapshot {
        // Compute retention cutoff BEFORE full decode/dictionary growth so
        // multi-day archives never allocate beyond the 72-hour window.
        func headerUnix(_ frame: [UInt8]) -> Int? {
            guard frame.count >= 11 else { return nil }
            let u = UInt32(frame[7])
                | (UInt32(frame[8]) << 8)
                | (UInt32(frame[9]) << 16)
                | (UInt32(frame[10]) << 24)
            let val = Int(u)
            return val >= DataRangeResponse.minPlausibleUnix ? val : nil
        }

        var maxUnix: Int?
        for sample in samples {
            if maxUnix.map({ sample.unix > $0 }) ?? true { maxUnix = sample.unix }
        }
        for frame in deepFrames {
            if let u = headerUnix(frame), maxUnix.map({ u > $0 }) ?? true { maxUnix = u }
        }
        let cutoff = maxUnix.map { $0 - maxRetainedSeconds }

        var canonicalV18: [Int: V18Sample] = [:]
        canonicalV18.reserveCapacity(min(samples.count, maxRetainedSeconds))
        for sample in samples {
            if let cutoff, sample.unix < cutoff { continue }
            if let existing = canonicalV18[sample.unix],
               !HistoricalRecordSelection.prefers(sample, over: existing) { continue }
            canonicalV18[sample.unix] = sample
        }

        var imuByUnix: [Int: V21SecondSummary] = [:]
        var v20ByUnix: [Int: V20SecondSummary] = [:]
        var v22ByUnix: [Int: V22SecondSummary] = [:]
        var v26ByUnix: [Int: V26SecondSummary] = [:]
        var ecgByUnix: [Int: ECGSecondSummary] = [:]

        var v20Resp = V20OpticalRespiratoryEvidence()
        var v26Resp = V26RespiratoryEvidence()

        for frame in deepFrames {
            if let cutoff, let rawU = headerUnix(frame), rawU < cutoff { continue }
            if let imu = Gen5IMUBuffer.decode(frame) {
                let unix = Int(imu.unix)
                let accelRMS = NativeDeepTelemetry.Motion.vectorRMS(imu.accelerationG, centered: true)
                let gyroRMS = NativeDeepTelemetry.Motion.vectorRMS(imu.angularVelocityDPS, centered: false)
                let feat = imu.blockFeatures
                func axisMean(_ axisIndex: Int) -> Double? {
                    guard imu.accelerationG.indices.contains(axisIndex), !imu.accelerationG[axisIndex].isEmpty else { return nil }
                    let axis = imu.accelerationG[axisIndex]
                    return axis.reduce(0, +) / Double(axis.count)
                }
                imuByUnix[unix] = V21SecondSummary(
                    unix: unix,
                    centeredAccelerationRMSG: accelRMS,
                    angularVelocityRMSDPS: gyroRMS,
                    magnitudeVariationG: feat?.magnitudeVariationG,
                    adjacentChangeRMSG: feat?.adjacentMagnitudeChangeRMSG,
                    meanGravityXG: axisMean(0),
                    meanGravityYG: axisMean(1),
                    meanGravityZG: axisMean(2),
                    accelSampleCount: imu.accelerationG.first?.count ?? 0,
                    gyroSampleCount: imu.angularVelocityDPS.first?.count ?? 0
                )
            } else if let v20 = Gen5V20Record.decode(frame) {
                v20Resp.ingest(v20)
                let unix = Int(v20.header.unix)
                var q = Gen5V20DrainQuality()
                q.record(v20)
                let activeBlocks = v20.blocks.filter { !$0.detectorA.samples.isEmpty || !$0.detectorB.samples.isEmpty }
                let configs = Set(activeBlocks.map { "\($0.sourceA):\($0.driveA):\($0.sourceB):\($0.driveB)" }).count
                let clean25 = v20.sampleRateHz == 25 && (q.validSampleFraction ?? 0) >= 0.9 && q.saturatedSamples == 0 && q.flatlineSlots == 0
                v20ByUnix[unix] = V20SecondSummary(
                    unix: unix,
                    sampleRateHz: v20.sampleRateHz,
                    activeBlockCount: activeBlocks.count,
                    distinctEmitterConfigs: configs,
                    validFraction: q.validSampleFraction,
                    saturatedSamples: q.saturatedSamples,
                    flatlineSlots: q.flatlineSlots,
                    hasClean25HzChannel: clean25
                )
            } else if let v22 = Gen5V22Record.decode(frame) {
                let unix = Int(v22.header.unix)
                let fields = v22.taggedFields
                let accelRMS = fields.flatMap { f -> Double? in
                    guard f.accelerationAxesG.count == 3, let n = f.accelerationAxesG.first?.count, n > 0 else { return nil }
                    return NativeDeepTelemetry.Motion.vectorRMS(f.accelerationAxesG, centered: true)
                }
                let ambigCount = fields?.windows.filter { $0.firstAmbiguousIndex != nil }.count ?? 0
                v22ByUnix[unix] = V22SecondSummary(
                    unix: unix,
                    tag: v22.tag,
                    hasKnownLayout: v22.hasKnownLayout,
                    hasOpticalWindow: !(fields?.windows.isEmpty ?? true) || v22.queuedOptical != nil,
                    ambiguousOpticalWindows: ambigCount,
                    accelCenteredRMSG: accelRMS,
                    motionDeltaRaw: fields?.motionDeltaRaw,
                    channelStateRaw: fields?.channelStateRaw,
                    primaryFlagsRaw: fields?.primaryFlagsRaw
                )
            } else if let v26 = Gen5V26Record.decode(frame) {
                v26Resp.ingest(v26)
                let unix = Int(v26.header.unix)
                let squares = v26.opticalDeltas.reduce(0.0) { $0 + Double($1) * Double($1) }
                let rms = v26.opticalDeltas.isEmpty ? nil : sqrt(squares / Double(v26.opticalDeltas.count))
                let dec = v26.reconstruction
                v26ByUnix[unix] = V26SecondSummary(
                    unix: unix,
                    sampleRateHz: v26.header.ppgSampleRateHz,
                    pipStateCounter: v26.pipStateCounter,
                    deltaRMSADC: rms,
                    outOfRangeCount: dec.outOfRangeCount,
                    hasAmbiguousDeltas: dec.firstAmbiguousIndex != nil,
                    accelDeltaG: v26.accelDeltaG
                )
            } else if let rawECG = MGRawECGPacket.decodeVerifiedInner(frame) {
                let unix = Int(rawECG.strapSeconds)
                ecgByUnix[unix] = ECGSecondSummary(
                    unix: unix,
                    revision: 16,
                    qualityCode: rawECG.status.qualityCode,
                    electrodePresent: rawECG.status.presence,
                    progressRaw: rawECG.status.progressRaw,
                    classifierCode: rawECG.status.classifierCode,
                    sampleCount: rawECG.samples.count,
                    variabilityRaw: rawECG.status.variabilityRaw,
                    heartKeyStressRaw: rawECG.status.heartKeyStressRaw
                )
            } else if let filteredECG = MGEcgPacket.decodeVerifiedInner(frame), let status = filteredECG.status {
                let unix = Int(filteredECG.strapSeconds)
                ecgByUnix[unix] = ECGSecondSummary(
                    unix: unix,
                    revision: 17,
                    qualityCode: status.qualityCode,
                    electrodePresent: status.presence,
                    progressRaw: status.progressRaw,
                    classifierCode: status.classifierCode,
                    sampleCount: filteredECG.samples.count,
                    variabilityRaw: status.variabilityRaw,
                    heartKeyStressRaw: status.heartKeyStressRaw
                )
            }
        }

        // All maps already honor `cutoff` computed up front.
        return Snapshot(
            deviceID: deviceID,
            archiveRevision: archiveRevision,
            hydrationGeneration: hydrationGeneration,
            builtAtUnix: Int(now.timeIntervalSince1970),
            v18ByUnix: canonicalV18,
            imuByUnix: imuByUnix,
            v20ByUnix: v20ByUnix,
            v22ByUnix: v22ByUnix,
            v26ByUnix: v26ByUnix,
            ecgByUnix: ecgByUnix,
            v20RespiratoryBursts: v20Resp.acceptedBursts,
            v26RespiratoryBursts: v26Resp.acceptedBursts
        )
    }
}
