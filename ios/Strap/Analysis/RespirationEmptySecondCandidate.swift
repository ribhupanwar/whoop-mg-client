import Foundation

/// RESEARCH / SHADOW ONLY. No production call site; `Respiration.estimate(_:)` is untouched.
///
/// Candidate for the low-heart-rate coverage defect: production `Respiration.beatSegments`
/// ends the R-R train at every one-second record that carries no beat. Below 60 bpm a
/// second with no beat is normal (about `1 - HR/60` of seconds under the assumption that
/// each R-R value is reported in the second in which its closing beat occurs), so the
/// 150 s beat-time requirement is rarely reachable.
///
/// This candidate separates the cases production merges together:
/// - observed empty second: a record exists, wrist-worn, valid HR, valid motion, valid
///   padding, zero R-R values. Tolerated only when physically consistent.
/// - missing record: no record for that second. Always ends the segment.
/// - conflicting replay: same second, different content. Ends the segment.
/// - off-wrist / no HR, missing or excessive motion, invalid R-R, invalid padding.
///   Each ends the segment.
///
/// Physical consistency rule: if beats end at e0 (second u0) and e1 (second u1), then
/// `u1 - u0 - 1 < e1 - e0 = firstRR`. A run of N observed empty seconds is therefore only
/// plausible when `N < firstRR / 1000`. A longer run means beats were lost.
///
/// Everything downstream of segmentation (beat-time coverage 0.80...1.05, spectral SNR,
/// consensus, plausible band) reuses the production helpers and thresholds unchanged.
/// Nothing here is a validated measurement and nothing may be promoted without
/// independent retained-hardware replay.
enum RespirationEmptySecondCandidate {
    typealias Beat = (unix: Int, rr: Int)

    enum BreakReason: String, CaseIterable {
        case missingRecord
        case conflictingReplay
        case offWristOrNoHeartRate
        case motionMissing
        case motionExcess
        case invalidRR
        case invalidPadding
        case implausibleEmptyRun
        case rawQualityUnavailable
    }

    struct Configuration: Equatable {
        /// Same motion ceiling as production `beatSegments`.
        var maxMotionG = 0.10
        /// Missing record seconds tolerated between adjacent records. Default: none.
        var maxMissingRecordSeconds = 0
    }

    struct SegmentationReport: Equatable {
        var segmentCount = 0
        var longestSegmentSeconds = 0
        var observedEmptySecondsTolerated = 0
        var breaks: [BreakReason: Int] = [:]

        func count(_ reason: BreakReason) -> Int { breaks[reason] ?? 0 }
    }

    struct Output: Equatable {
        let breathsPerMinute: Double?
        let reason: String?
        let beats: Int
        let attemptedWindows: Int
        let acceptedWindows: Int
        let agreeingWindows: Int
        let segmentation: SegmentationReport
    }

    // MARK: - Segmentation

    static func buildSegments(
        _ samples: [V18Sample],
        configuration: Configuration = Configuration(),
        rawQualityBySecond: [Int: V18RRDisposition]? = nil
    ) -> (segments: [[Beat]], report: SegmentationReport) {
        var bySecond: [Int: V18Sample] = [:]
        var conflicts = Set<Int>()
        for sample in samples {
            if let existing = bySecond[sample.unix] {
                if !sameContent(existing, sample) { conflicts.insert(sample.unix) }
            } else {
                bySecond[sample.unix] = sample
            }
        }

        var report = SegmentationReport()
        var segments: [[Beat]] = []
        var current: [Beat] = []
        var emptyRun = 0
        var previousUnix: Int?

        func close(_ reason: BreakReason?) {
            if !current.isEmpty { segments.append(current) }
            current = []
            emptyRun = 0
            if let reason { report.breaks[reason, default: 0] += 1 }
        }

        for unix in bySecond.keys.sorted() {
            if let previous = previousUnix,
               unix - previous - 1 > configuration.maxMissingRecordSeconds {
                close(.missingRecord)
            }
            previousUnix = unix

            if conflicts.contains(unix) { close(.conflictingReplay); continue }
            guard let sample = bySecond[unix] else { continue }
            guard sample.wearing,
                  (V18Decoder.minHR...V18Decoder.maxHR).contains(sample.heartRate) else {
                close(.offWristOrNoHeartRate); continue
            }
            guard let motion = sample.dynamicAccelG, motion.isFinite else {
                close(.motionMissing); continue
            }
            guard (0...configuration.maxMotionG).contains(motion) else {
                close(.motionExcess); continue
            }
            guard sample.rrPaddingValid else { close(.invalidPadding); continue }

            // New decoded records retain raw slot provenance through Codable storage.
            // Legacy samples have unknown provenance; raw-backed mode can require it.
            if let declared = sample.rrDeclaredCount {
                guard (0...V18Decoder.maxRRCount).contains(declared),
                      let mask = sample.rrInvalidSlotMask, mask == 0,
                      declared == sample.rrIntervalsMS.count else {
                    close(.invalidRR); continue
                }
            }
            // Decoded arrays alone cannot establish whether zero beats were declared.
            // A raw-backed replay must fail closed on missing or corrupt provenance.
            if let rawQualityBySecond {
                guard let quality = rawQualityBySecond[unix] else {
                    close(.rawQualityUnavailable); continue
                }
                switch quality {
                case .observedEmpty:
                    guard sample.rrIntervalsMS.isEmpty else { close(.invalidRR); continue }
                case .beats(let valid, let invalid, let paddingValid):
                    guard paddingValid else { close(.invalidPadding); continue }
                    guard invalid == 0, valid == sample.rrIntervalsMS.count else {
                        close(.invalidRR); continue
                    }
                case .emptyWithInvalidPadding:
                    close(.invalidPadding); continue
                case .allRRInvalid, .declaredOverCapacity, .undecodable:
                    close(.invalidRR); continue
                }
            }
            let rr = sample.rrIntervalsMS
            if rr.isEmpty {
                // Observed empty second. A leading empty second starts nothing.
                if !current.isEmpty { emptyRun += 1 }
                continue
            }
            guard rr.allSatisfy({ (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0) }) else {
                close(.invalidRR); continue
            }
            if emptyRun > 0 {
                if Double(emptyRun) >= Double(rr[0]) / 1000.0 {
                    close(.implausibleEmptyRun)
                } else {
                    report.observedEmptySecondsTolerated += emptyRun
                }
            }
            emptyRun = 0
            for value in rr { current.append((unix: unix, rr: value)) }
        }
        close(nil)

        report.segmentCount = segments.count
        report.longestSegmentSeconds = segments
            .map { ($0.last?.unix ?? 0) - ($0.first?.unix ?? 0) + 1 }
            .max() ?? 0
        return (segments, report)
    }

    private static func sameContent(_ a: V18Sample, _ b: V18Sample) -> Bool {
        a.rrIntervalsMS == b.rrIntervalsMS && a.rrPaddingValid == b.rrPaddingValid &&
            a.rrDeclaredCount == b.rrDeclaredCount && a.rrInvalidSlotMask == b.rrInvalidSlotMask &&
            a.wearing == b.wearing && a.heartRate == b.heartRate &&
            a.dynamicAccelG == b.dynamicAccelG
    }

    /// Raw-backed shadow replay. Classify before lossy decoding; conflicting raw
    /// dispositions invalidate the second rather than selecting the nicer replay.
    /// Undecodable records do not synthesize a timestamp or a beat.
    static func rawReplayInputs(_ records: [[UInt8]]) -> (samples: [V18Sample], quality: [Int: V18RRDisposition]) {
        var samples: [V18Sample] = []
        var quality: [Int: V18RRDisposition] = [:]
        for record in records {
            guard let sample = V18Decoder.decode(record) else { continue }
            let disposition = V18RRClassifier.classify(record)
            if let previous = quality[sample.unix], previous != disposition {
                quality[sample.unix] = .undecodable
            } else {
                quality[sample.unix] = disposition
            }
            samples.append(sample)
        }
        return (samples, quality)
    }

    static func estimateRaw(_ records: [[UInt8]], configuration: Configuration = Configuration()) -> Output {
        let inputs = rawReplayInputs(records)
        return estimate(inputs.samples, configuration: configuration, rawQualityBySecond: inputs.quality)
    }

    // MARK: - Estimate (production downstream logic, candidate segmentation)

    static func estimate(
        _ samples: [V18Sample],
        configuration: Configuration = Configuration(),
        rawQualityBySecond: [Int: V18RRDisposition]? = nil
    ) -> Output {
        let built = buildSegments(samples, configuration: configuration, rawQualityBySecond: rawQualityBySecond)
        let segments = built.segments
        let totalBeats = segments.reduce(0) { $0 + $1.count }

        func output(_ rpm: Double?, _ reason: String?, attempted: Int = 0,
                    accepted: Int = 0, agreeing: Int = 0) -> Output {
            Output(breathsPerMinute: rpm, reason: reason, beats: totalBeats,
                   attemptedWindows: attempted, acceptedWindows: accepted,
                   agreeingWindows: agreeing, segmentation: built.report)
        }

        guard totalBeats >= Respiration.minBeats else {
            return output(nil, "needs at least \(Respiration.minBeats) R-R beats")
        }

        var rates: [Double] = []
        var spectralRates: [Double] = []
        var attempted = 0
        let windowSamples = Int((Respiration.windowS * Respiration.resampleHz).rounded())
        let minSamples = Int((Respiration.windowS * Respiration.resampleHz / 2.0).rounded())
        for segment in segments {
            guard segment.count >= Respiration.minBeats,
                  let first = segment.first, let last = segment.last else { continue }
            let span = Double(last.unix - first.unix + 1)
            let beatSeconds = segment.reduce(0.0) { $0 + Double($1.rr) } / 1000
            guard beatSeconds <= span * 1.05,
                  beatSeconds >= span * Respiration.minimumBeatCoverage else { continue }
            var times: [Double] = []
            var elapsed = 0.0
            for beat in segment {
                elapsed += Double(beat.rr) / 1000.0
                times.append(elapsed)
            }
            guard elapsed >= Respiration.windowS / 2.0 else { continue }
            let grid = Respiration.resampleBeatTimes(times, values: segment.map { $0.rr })
            guard grid.count >= 8 else { continue }
            let detrended = Respiration.detrend(grid)
            attempted += detrended.count / windowSamples
            if detrended.count % windowSamples >= minSamples { attempted += 1 }
            guard Stats.populationStdev(detrended) > 1e-9 else { continue }
            let medianRRSec = Stats.median(segment.map { Double($0.rr) / 1000.0 })
            spectralRates.append(contentsOf:
                Respiration.spectralWindowRates(detrended, medianRRSeconds: medianRRSec))
            rates.append(contentsOf: Respiration.windowRates(detrended))
        }

        guard !spectralRates.isEmpty else {
            return output(nil, "no usable RSA peak train", attempted: attempted)
        }
        let center = Stats.median(spectralRates)
        let agreeing = spectralRates.filter { abs($0 - center) <= Respiration.rateAgreementRPM }.count
        let corroborated = !rates.isEmpty &&
            abs(Stats.median(rates) - center) <= Respiration.rateAgreementRPM
        guard agreeing * 2 >= attempted, spectralRates.count >= 3 || corroborated else {
            return output(nil, "insufficient RSA consensus", attempted: attempted,
                          accepted: spectralRates.count, agreeing: agreeing)
        }
        guard center >= Respiration.plausibleMinBPM, center <= Respiration.plausibleMaxBPM else {
            return output(nil, "RSA estimate outside plausible band", attempted: attempted,
                          accepted: spectralRates.count, agreeing: agreeing)
        }
        return output(Stats.rounded(center, 1), nil, attempted: attempted,
                      accepted: spectralRates.count, agreeing: agreeing)
    }
}
