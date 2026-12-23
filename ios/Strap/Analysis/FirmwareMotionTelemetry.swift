import Foundation

/// Clean-room Maverick firmware telemetry aggregation across verified R18 and R22 fields.
/// Aggregates 5s orientation transitions (0x000b2574), hardware EDMP vs software MLP step
/// provenance (inner[56] & 0x10), optical quality/saturation, inner[97] motion-spectrum reference coordinates,
/// and R22 Tag-6 25 Hz acceleration fallback without altering Sleep V1, HRV, Recovery, Strain,
/// BLE, temperature, or respiration paths.
enum FirmwareMotionTelemetry {
    static let orientDeltaXG = 0.20
    static let orientDeltaYG = 0.12
    static let stationaryFlatXG = 0.10
    static let stationaryFlatYG = 0.50

    struct OrientationAndStillnessSummary: Codable, Equatable {
        let validGravitySeconds: Int
        let stationaryFlatSeconds: Int
        let stationaryFlatFraction: Double?
        let evaluableFiveSecondPairs: Int
        let orientationChange5sCount: Int
        let orientationChange5sRate: Double?
    }

    struct StepProvenanceSummary: Codable, Equatable {
        let totalStepDelta: Int
        let hardwareEDMPStepDelta: Int
        let softwareMLPOverrideStepDelta: Int
        let hardwareEDMPSeconds: Int
        let softwareMLPOverrideSeconds: Int
        let unknownProvenanceSeconds: Int
        let walkGaitSeconds: Int
        let runGaitSeconds: Int
        let medianEDMPCadenceRaw: Double?
    }

    struct OpticalAndSpectralQualitySummary: Codable, Equatable {
        let opticalQualitySampleCount: Int
        let medianOpticalQualityRaw: Double?
        let saturatedSeconds: Int
        let nonSaturatedSeconds: Int
        let validPSNRASeconds: Int
        let medianPSNRA: Double?
        let validPSNRBSeconds: Int
        let medianPSNRB: Double?
        let nonzeroSpectralPeakSeconds: Int
        let medianSpectralPeakCPM: Double?
        let p90SpectralPeakCPM: Double?

        // Old Codable payloads did not qualify the wire ceiling. Keep nil
        // distinct from a fresh report that counted zero ceiling codes.
        var spectralAtCeilingSeconds: Int? = nil
        var medianInteriorSpectralCoordinateCPM: Double? = nil

        /// Diagnostic text only. The two legacy score inputs above are unchanged.
        var spectralReferenceDiagnosticLabel: String {
            guard let ceiling = spectralAtCeilingSeconds else {
                return "Wire ceiling not checked"
            }
            let interior = medianInteriorSpectralCoordinateCPM.map {
                String(format: "Interior median %.1f cpm", $0)
            }
            if ceiling > 0 {
                let ceilingLabel = "\(ceiling) s at wire ceiling"
                return interior.map { "\(ceilingLabel) · \($0)" } ?? ceilingLabel
            }
            return interior ?? "No qualified spectrum code"
        }
    }

    struct MotionIntensityFallbackSummary: Codable, Equatable {
        let r18AccelSeconds: Int
        let medianPeakJerkG: Double?
        let p95PeakJerkG: Double?
        let r22Tag6Count: Int
        let r22Tag6MedianPeakJerkG: Double?
    }

    struct Summary: Codable, Equatable {
        let uniqueSeconds: Int
        let orientation: OrientationAndStillnessSummary
        let steps: StepProvenanceSummary
        let optical: OpticalAndSpectralQualitySummary
        let motion: MotionIntensityFallbackSummary
    }

    enum MotionSourceProvenance: String, Codable, Equatable {
        case r21Primary = "r21_primary_100hz"
        case r22Tag6Fallback = "r22_tag6_25hz_fallback"
        case unavailable = "unavailable"
    }

    struct MotionSourceSelection: Codable, Equatable {
        let provenance: MotionSourceProvenance
        let r21Seconds: Int
        let r22Tag6Seconds: Int
        let r22Tag5DuplicateSuppressedCount: Int
        let selectedMeanMovementG: Double?
    }

    struct ShadowVitalQualityEvidence: Codable, Equatable {
        let respiratoryEligibleSeconds: Int
        let spo2CandidateReadings: Int
        let spo2SaturatedCount: Int
        let spo2DiagnosticCount: Int
    }

    static func shadowVitalQuality(_ samples: [V18Sample]) -> ShadowVitalQualityEvidence {
        let ordered = canonicalByUnix(samples)
        var respEligible = 0
        var spo2Readings = 0
        var spo2Sat = 0
        var spo2Diag = 0
        for s in ordered {
            if s.wearing, (35...120).contains(s.heartRate),
               let g = s.dynamicAccelG, g.isFinite, g >= 0, g <= 0.06 {
                respEligible += 1
            }
            switch s.spo2CandidateKind {
            case .pct: spo2Readings += 1
            case .saturated: spo2Sat += 1
            case .diagnostic: spo2Diag += 1
            case .absent: break
            }
        }
        return ShadowVitalQualityEvidence(
            respiratoryEligibleSeconds: respEligible,
            spo2CandidateReadings: spo2Readings,
            spo2SaturatedCount: spo2Sat,
            spo2DiagnosticCount: spo2Diag
        )
    }

    private static func percentile(_ sorted: [Double], _ q: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        if sorted.count == 1 { return sorted[0] }
        let clamped = min(max(q, 0.0), 1.0)
        let pos = clamped * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = min(sorted.count - 1, lo + 1)
        let frac = pos - Double(lo)
        return sorted[lo] + frac * (sorted[hi] - sorted[lo])
    }

    private static func canonicalByUnix(_ samples: [V18Sample]) -> [V18Sample] {
        var dedup: [Int: V18Sample] = [:]
        dedup.reserveCapacity(samples.count)
        for sample in samples {
            let unix = Int(sample.header.unix)
            if let existing = dedup[unix] {
                if sample.header.recordIndex >= existing.header.recordIndex {
                    dedup[unix] = sample
                }
            } else {
                dedup[unix] = sample
            }
        }
        return dedup.keys.sorted().compactMap { dedup[$0] }
    }

    static func evaluateOrientationAndStillness(_ ordered: [V18Sample]) -> OrientationAndStillnessSummary {
        var byUnixGravity: [Int: (x: Double, y: Double, z: Double)] = [:]
        var flatCount = 0

        for sample in ordered {
            guard let gx = sample.gravityXG, gx.isFinite,
                  let gy = sample.gravityYG, gy.isFinite,
                  let gz = sample.gravityZG, gz.isFinite else {
                continue
            }
            let unix = Int(sample.header.unix)
            byUnixGravity[unix] = (gx, gy, gz)
            if abs(gx) < stationaryFlatXG && abs(gy) < stationaryFlatYG {
                flatCount += 1
            }
        }

        var evaluable = 0
        var changes = 0
        for (unix, cur) in byUnixGravity {
            guard (1...5).allSatisfy({ byUnixGravity[unix - $0] != nil }),
                  let prev5 = byUnixGravity[unix - 5] else {
                continue
            }
            evaluable += 1
            if abs(cur.x - prev5.x) >= orientDeltaXG || abs(cur.y - prev5.y) >= orientDeltaYG {
                changes += 1
            }
        }

        let validN = byUnixGravity.count
        return OrientationAndStillnessSummary(
            validGravitySeconds: validN,
            stationaryFlatSeconds: flatCount,
            stationaryFlatFraction: validN > 0 ? Double(flatCount) / Double(validN) : nil,
            evaluableFiveSecondPairs: evaluable,
            orientationChange5sCount: changes,
            orientationChange5sRate: evaluable > 0 ? Double(changes) / Double(evaluable) : nil
        )
    }

    static func summarizeStepProvenance(_ ordered: [V18Sample]) -> StepProvenanceSummary {
        var totalDelta = 0
        var hwDelta = 0
        var swDelta = 0
        var hwSeconds = 0
        var swSeconds = 0
        var unknownSeconds = 0
        var walkTicks = 0
        var runTicks = 0
        var cadences: [Double] = []
        var prevStep: Int? = nil

        for sample in ordered {
            let provenance = sample.stepSourceProvenance
            switch provenance {
            case .hardwareEDMP: hwSeconds += 1
            case .softwareMLP: swSeconds += 1
            case .unknown: unknownSeconds += 1
            }

            if sample.activityClass == 1 { walkTicks += 1 }
            else if sample.activityClass == 2 { runTicks += 1 }

            if let cadence = sample.stepCadence, cadence > 0, cadence < 255 {
                cadences.append(Double(cadence))
            }

            if let curStep = sample.stepCounter, curStep >= 0 {
                if let prev = prevStep {
                    let delta = curStep >= prev ? (curStep - prev) : curStep
                    totalDelta += delta
                    switch provenance {
                    case .hardwareEDMP: hwDelta += delta
                    case .softwareMLP: swDelta += delta
                    case .unknown: break
                    }
                }
                prevStep = curStep
            }
        }

        return StepProvenanceSummary(
            totalStepDelta: totalDelta,
            hardwareEDMPStepDelta: hwDelta,
            softwareMLPOverrideStepDelta: swDelta,
            hardwareEDMPSeconds: hwSeconds,
            softwareMLPOverrideSeconds: swSeconds,
            unknownProvenanceSeconds: unknownSeconds,
            walkGaitSeconds: walkTicks,
            runGaitSeconds: runTicks,
            medianEDMPCadenceRaw: cadences.isEmpty ? nil : Stats.median(cadences)
        )
    }

    static func summarizeOpticalAndSpectralQuality(_ ordered: [V18Sample]) -> OpticalAndSpectralQualitySummary {
        var qualities: [Double] = []
        var sat = 0
        var nonSat = 0
        var psnrA: [Double] = []
        var psnrB: [Double] = []
        var spectral: [Double] = []
        var atCeiling = 0

        for sample in ordered {
            if let q = sample.opticalQualityRaw { qualities.append(Double(q)) }
            if let isSat = sample.opticalSaturated {
                if isSat { sat += 1 } else { nonSat += 1 }
            }
            if let a = sample.availablePSNRA { psnrA.append(Double(a)) }
            if let b = sample.availablePSNRB { psnrB.append(Double(b)) }
            if let cpm = sample.spectralPeakCPM, cpm > 0 {
                spectral.append(cpm)
                if sample.spectralPeakBinRaw == 255 { atCeiling += 1 }
            }
        }

        let spectralSorted = spectral.sorted()
        // Code 255 maps to the largest legacy coordinate. The sorted prefix
        // is therefore the interior set; no second per-second buffer needed.
        let interiorCount = spectralSorted.count - atCeiling
        let interiorMedian: Double?
        if interiorCount == 0 {
            interiorMedian = nil
        } else {
            let middle = interiorCount / 2
            interiorMedian = interiorCount.isMultiple(of: 2)
                ? (spectralSorted[middle - 1] + spectralSorted[middle]) / 2
                : spectralSorted[middle]
        }
        return OpticalAndSpectralQualitySummary(
            opticalQualitySampleCount: qualities.count,
            medianOpticalQualityRaw: qualities.isEmpty ? nil : Stats.median(qualities),
            saturatedSeconds: sat,
            nonSaturatedSeconds: nonSat,
            validPSNRASeconds: psnrA.count,
            medianPSNRA: psnrA.isEmpty ? nil : Stats.median(psnrA),
            validPSNRBSeconds: psnrB.count,
            medianPSNRB: psnrB.isEmpty ? nil : Stats.median(psnrB),
            nonzeroSpectralPeakSeconds: spectralSorted.count,
            medianSpectralPeakCPM: spectralSorted.isEmpty ? nil : Stats.median(spectralSorted),
            p90SpectralPeakCPM: percentile(spectralSorted, 0.90),
            spectralAtCeilingSeconds: atCeiling,
            medianInteriorSpectralCoordinateCPM: interiorMedian
        )
    }

    static func analyze(
        _ samples: [V18Sample],
        tag6Records: [Gen5V22Record.Tag6WireFields] = []
    ) -> Summary {
        let ordered = canonicalByUnix(samples)
        let accels = ordered.compactMap { s -> Double? in
            guard let g = s.dynamicAccelG, g.isFinite, g >= 0 else { return nil }
            return g
        }.sorted()
        let tag6Jerks = tag6Records.compactMap { $0.dynamicAccelPeakJerkG }.filter { $0.isFinite }.sorted()

        return Summary(
            uniqueSeconds: ordered.count,
            orientation: evaluateOrientationAndStillness(ordered),
            steps: summarizeStepProvenance(ordered),
            optical: summarizeOpticalAndSpectralQuality(ordered),
            motion: MotionIntensityFallbackSummary(
                r18AccelSeconds: accels.count,
                medianPeakJerkG: accels.isEmpty ? nil : Stats.median(accels),
                p95PeakJerkG: percentile(accels, 0.95),
                r22Tag6Count: tag6Records.count,
                r22Tag6MedianPeakJerkG: tag6Jerks.isEmpty ? nil : Stats.median(tag6Jerks)
            )
        )
    }
}
