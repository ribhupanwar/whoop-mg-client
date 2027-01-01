import Foundation

enum HealthVital: String, CaseIterable { case respiration, oxygen, rhr, hrv, temperature }

/// Presentation evidence travels with the evaluated snapshot. The window
/// is the selected overnight interval, not a claimed individual sample time.
struct HealthMonitorObservation: Equatable {
    enum Night: Equatable {
        case notRecorded
        case noCurrentNight
        case awaitingAnalysis
        case selected(startUnix: Int, endUnix: Int, timeZoneIdentifier: String, recordedZone: Bool)
    }

    var night: Night = .notRecorded
    /// Set only by the actual publisher, never inferred from a sensor date.
    var publishedAt: Date? = nil
}

/// Only facts already retained by the existing exact-night production inputs.
/// These labels do not admit a measurement or change its qualification.
struct HealthMonitorSignalEvidence: Equatable {
    var source: String? = nil
    var facts: [String] = []
    var reason: String? = nil
    /// Bounds and selected-value linkage only; not a per-sample timestamp or
    /// independently validated device/physiological provenance.
    var exactNightValueLinked = false
}

struct HealthReading {
    enum Status: Equatable { case unavailable, calibrating, candidate, withinRange, outsideRange }
    let vital: HealthVital
    let value: Double?
    let status: Status
    let baselineDays: Int
    let reference: ClosedRange<Double>?
    var nightlyTemperatureCandidate: Double? = nil
    // Research-only candidate; deliberately excluded from measured vital counts.
    var nightlyOxygenCandidate: Double? = nil
    var unavailableReason: String? = nil
    var signalEvidence: HealthMonitorSignalEvidence? = nil
    var verifiedWithinRange: Bool { status == .withinRange }
    var statusText: String {
        switch status {
        case .unavailable: return "UNAVAILABLE"
        case .calibrating: return "BUILDING BASELINE"
        case .candidate: return "UNVALIDATED CANDIDATE"
        case .withinRange: return "WITHIN PERSONAL RANGE"
        case .outsideRange: return "OUTSIDE PERSONAL RANGE"
        }
    }
    // Presentation only: a directional departure from a personal range
    // is not necessarily an adverse finding. Keep the underlying status
    // and within-range counts unchanged.
    var isFavourableDirection: Bool {
        guard status == .outsideRange, let value, let reference else { return false }
        return (vital == .rhr && value < reference.lowerBound)
            || (vital == .hrv && value > reference.upperBound)
    }
    // Green describes the direction relative to history, never clinical
    // normality. Very low resting HR keeps a caution indicator.
    var monitorShowsPositiveDirection: Bool {
        isFavourableDirection && (vital != .rhr || (value ?? 0) >= 50)
    }
    private var monitorNumberFormat: String {
        let base = vital == .respiration || vital == .temperature ? 1 : 0
        guard let value, let reference else { return "%." + String(base) + "f" }
        for digits in base...4 {
            let format = "%." + String(digits) + "f"
            let low = String(format: format, reference.lowerBound)
            let high = String(format: format, reference.upperBound)
            let shown = String(format: format, value)
            if reference.lowerBound != reference.upperBound && low == high { continue }
            if value < reference.lowerBound && shown == low { continue }
            if value > reference.upperBound && shown == high { continue }
            return format
        }
        return "%.4f"
    }
    var monitorValueText: String? {
        value.map { String(format: monitorNumberFormat, $0) }
    }
    /// Presentation of the qualified V18 research candidate only. This is
    /// deliberately separate from monitorValueText and the measured value.
    /// A percentage-like wire byte is not a calibrated saturation reading.
    private var oxygenCandidateForDisplay: Double? {
        guard vital == .oxygen, status == .candidate, value == nil, reference == nil,
              let candidate = nightlyOxygenCandidate, candidate.isFinite,
              (70...100).contains(candidate) else { return nil }
        return candidate
    }

    var oxygenCandidateDisplayText: String? {
        oxygenCandidateForDisplay.map { String(format: "%.1f", $0) }
    }

    /// Round only the prominent card value, directly from the saved estimate.
    /// Keep fractional precision for diagnostic details and historical evidence.
    var roundedOxygenCandidateDisplayText: String? {
        oxygenCandidateForDisplay.map { String(Int($0.rounded())) }
    }

    // Compare a band-derived temperature deviation only with its own
    // qualified personal history. These presentation flags deliberately do
    // not promote a sensor estimate into a clinically verified vital.
    private var temperatureComparisonRange: ClosedRange<Double>? {
        guard vital == .temperature, status == .candidate, baselineDays >= 7,
              let nightly = nightlyTemperatureCandidate, nightly.isFinite,
              (20...43).contains(nightly), let value, value.isFinite,
              let reference, reference.lowerBound.isFinite,
              reference.upperBound.isFinite else { return nil }
        return reference
    }

    private func signedTemperatureText(_ number: Double) -> String {
        String(format: "%+.1f", abs(number) < 0.05 ? 0.0 : number)
    }

    var temperatureDeltaDisplayText: String? {
        guard temperatureComparisonRange != nil, let value else { return nil }
        return signedTemperatureText(value)
    }

    var monitorTemperatureWithinRange: Bool {
        guard let range = temperatureComparisonRange, let value else { return false }
        return range.contains(value)
    }

    var monitorTemperatureOutsideRange: Bool {
        temperatureComparisonRange != nil && !monitorTemperatureWithinRange
    }

    var monitorStatusText: String {
        if vital == .temperature, let range = temperatureComparisonRange, let value {
            let low = signedTemperatureText(range.lowerBound)
            let high = signedTemperatureText(range.upperBound)
            if range.contains(value) { return "within \(low) to \(high)" }
            // Keep full precision for classification. A rounded value equal
            // to a boundary must not be paired with a contradictory inequality.
            let shown = signedTemperatureText(value)
            if value < range.lowerBound {
                return shown == low ? "Below personal range" : "low < \(low)"
            }
            return shown == high ? "Above personal range" : "high > \(high)"
        }
        if status == .candidate { return vital == .oxygen || vital == .temperature ? "Band estimate" : "Unverified estimate" }
        guard let value, let reference else { return statusText }
        let format = monitorNumberFormat
        let low = String(format: format, reference.lowerBound)
        let high = String(format: format, reference.upperBound)
        let shown = String(format: format, value)
        if (value < reference.lowerBound && shown == low) || (value > reference.upperBound && shown == high) || (reference.lowerBound != reference.upperBound && low == high) { return statusText }
        switch status {
        case .withinRange: return "within \(low) – \(high)"
        case .outsideRange:
            if value < reference.lowerBound { return "low < \(low)" }
            return vital == .hrv ? "elevated > \(high)" : "high > \(high)"
        default: return statusText
        }
    }
    var monitorShowsWarning: Bool {
        status == .outsideRange && !monitorShowsPositiveDirection
    }
    var referenceText: String {
        if vital == .oxygen { return "Research estimate only — not a validated oxygen reading" }
        if value == nil, let unavailableReason { return unavailableReason }
        guard let reference else { return "Personal baseline: \(baselineDays)/7 prior nights" }
        let format = vital == .temperature ? "%+.1f to %+.1f °C" :
            (vital == .respiration ? "%.1f–%.1f rpm" : (vital == .rhr ? "%.0f–%.0f bpm" : "%.0f–%.0f ms"))
        return "Personal range: " + String(format: format, reference.lowerBound, reference.upperBound)
    }
}

/// Phase 5 upstream SpO2 evidence & calibration blocker assessment. Never assumes
/// single-channel PPG sufficiency, invents a ratio-of-ratios calibration curve, or
/// hardcodes normal oxygen values.
struct OxygenPipelineAssessment: Equatable, Codable {
    enum CalibrationProvenance: String, Codable, Equatable {
        case hardwareDerivedCandidate
        case multipleEmitterConfigsUnverifiedWavelengths
        case singleEmitterConfigInsufficient
        case blockedNoQualifiedOpticalSignal
    }

    let deviceID: String
    let archiveRevision: Int
    let sleepSessionID: String?
    let v18CandidatePct: Double?
    let v18QualifiedSeconds: Int
    let v20ActiveSeconds: Int
    let v20DistinctEmitterConfigs: Int
    let v20SaturatedOrFlatlineSeconds: Int
    let quietContactConfirmedSeconds: Int
    let calibrationProvenance: CalibrationProvenance
    let confidence: FeatureConfidence
    let wavelengthMappingVerified: Bool
    let blocker: String
    // Optional for backward-compatible decoding of existing assessments.
    var writerCensus: V18OxygenWriterCensus? = nil

    /// Coverage and rejection evidence, not a calibrated oxygen measurement.
    /// Optional on the outer assessment to retain older Codable compatibility.
    struct EvidenceCounts: Equatable, Codable {
        let v18EligibleSeconds: Int
        let v18QualityAcceptedSeconds: Int
        let v18ObservedWindows: Int
        let v18AcceptedWindows: Int
        // Wire occurrences only, deduplicated by second. A raw 98 code does
        // not distinguish the reference firmware's zero-input fallback from
        // a computed candidate; do not infer how many are fallback readings.
        let v18ObservedRaw98Seconds: Int
        let v20QualifiedSeconds: Int
        let quietMultiConfigSeconds: Int
        // Structural 25 Hz coverage only; not wavelength or SpO2 evidence.
        let v26Structural25HzSeconds: Int
        // Optional to keep prior persisted diagnostic exports decodable.
        var v26MorphologyEligible25HzSeconds: Int? = nil
    }

    var evidenceCounts: EvidenceCounts? = nil

    func belongsTo(deviceID: String?, archiveRevision: Int?, sleepSessionID: String?) -> Bool {
        guard let sleepSessionID, self.sleepSessionID == sleepSessionID else { return false }
        if let deviceID, !deviceID.isEmpty, self.deviceID != deviceID { return false }
        if let archiveRevision, self.archiveRevision != archiveRevision { return false }
        return true
    }

    static func assess(
        day: DayMetrics?,
        session: SleepSession?,
        samples: [V18Sample],
        provider: PhysiologicalFeatureProvider.Snapshot? = nil,
        deviceID: String? = nil
    ) -> OxygenPipelineAssessment {
        // Never attach candidate evidence from an unscoped archive,
        // an unauthorized source, or an unreliable band clock to a night.
        func blocked(_ reason: String) -> OxygenPipelineAssessment {
            OxygenPipelineAssessment(
                deviceID: deviceID ?? "",
                archiveRevision: provider?.archiveRevision ?? 0,
                sleepSessionID: session?.lifecycleID,
                v18CandidatePct: nil, v18QualifiedSeconds: 0,
                v20ActiveSeconds: 0, v20DistinctEmitterConfigs: 0,
                v20SaturatedOrFlatlineSeconds: 0, quietContactConfirmedSeconds: 0,
                calibrationProvenance: .blockedNoQualifiedOpticalSignal,
                confidence: .unavailable, wavelengthMappingVerified: false,
                blocker: reason
            )
        }
        guard let session, session.endUnix > session.startUnix else {
            return blocked("No valid canonical sleep window for oxygen assessment")
        }
        if let provider {
            guard let deviceID, provider.isAuthorized(expectedDeviceID: deviceID) else {
                return blocked("Optical evidence device identity does not match the requested source")
            }
            guard provider.clockReliable else {
                return blocked("Band clock unreliable during capture; oxygen candidate assessment blocked")
            }
        }

        let sessionSamples = samples.filter {
            session.startUnix <= $0.unix && $0.unix < session.endUnix
        }
        let highSignal = OxygenHighSignalEvidence.calculate(sessionSamples)
        let raw98Seconds = Set(sessionSamples.lazy.filter { $0.spo2CandidateRaw == 98 }.map(\.unix)).count
        let writerCensus = V18OxygenWriterCensus(observations: sessionSamples.lazy.map {
            V18OxygenWriterCensus.Observation(unix: $0.unix, raw: $0.spo2CandidateRaw, wearing: $0.wearing)
        })

        var v20Active = 0
        var maxEmitterConfigs = 0
        var maxQuietEmitterConfigs = 0
        var v20ArtifactSeconds = 0
        var quietConfirmed = 0
        var v20Qualified = 0
        var quietMultiConfig = 0
        var v26Structural = 0
        var v26MorphologyEligible = 0

        if let provider {
            let start = session.startUnix
            let end = session.endUnix
            for unix in start..<end {
                if provider.v26ByUnix[unix]?.isStructural25Hz == true {
                    v26Structural += 1
                }
                if provider.v26ByUnix[unix]?.isMorphologyEligible25Hz == true {
                    v26MorphologyEligible += 1
                }
                if let v20 = provider.v20ByUnix[unix] {
                    v20Active += 1
                    maxEmitterConfigs = max(maxEmitterConfigs, v20.distinctEmitterConfigs)
                    if v20.saturatedSamples > 0 || v20.flatlineSlots > 0 || v20.hasConflictingFrames {
                        v20ArtifactSeconds += 1
                    }
                    // Align with the existing V20 producer's clean 25 Hz,
                    // >=90% valid-sample, driven-channel and artifact gates.
                    // An asserted clean-channel flag alone is insufficient.
                    guard v20.sampleRateHz == 25, v20.isConflictFreeClean25Hz,
                          v20.distinctEmitterConfigs > 0,
                          v20.saturatedSamples == 0, v20.flatlineSlots == 0,
                          let fraction = v20.validFraction, fraction.isFinite,
                          (0.9...1).contains(fraction) else { continue }
                    v20Qualified += 1

                    // Never treat missing wear or missing motion as proof of a motion-free optical window.
                    guard let v18 = provider.v18ByUnix[unix], v18.wearing else { continue }
                    let imuG = provider.imuByUnix[unix]?.qualifiedCenteredAccelerationRMSG
                    let v22G = provider.v22ByUnix[unix]?.accelCenteredRMSG
                    let v18G = v18.dynamicAccelG
                    // A gyro-only block, an ambiguous IMU second, or a
                    // single acceleration sample cannot prove stillness.
                    guard imuG != nil || v22G != nil || v18G != nil else { continue }
                    let quietV18 = v18G.map { $0.isFinite && (0...0.02).contains($0) } ?? true
                    let quietIMU = imuG.map { $0 <= 0.025 } ?? true
                    let quietV22 = v22G.map { $0.isFinite && (0...0.025).contains($0) } ?? true
                    if quietV18 && quietIMU && quietV22 {
                        quietConfirmed += 1
                        // Configurations (including drive settings) are not
                        // physical emitter identities or verified wavelengths.
                        maxQuietEmitterConfigs = max(maxQuietEmitterConfigs, v20.distinctEmitterConfigs)
                        if v20.distinctEmitterConfigs >= 2 { quietMultiConfig += 1 }
                    }
                }
            }
        }

        // Use the existing qualified-burst recipe from daily persistence.
        // A partial set of seconds from separate, unqualified bursts cannot authorize a value
        // or borrow a candidate from a previous analysis snapshot.
        let consistentCandidatePct = highSignal.candidateMedian

        let provenance: CalibrationProvenance
        let confidence: FeatureConfidence
        let blocker: String

        if maxQuietEmitterConfigs >= 2 {
            provenance = .multipleEmitterConfigsUnverifiedWavelengths
            confidence = .low
            blocker = "Multiple V20 emitter configurations observed, but LED wavelengths (red/IR vs green) and SpO2 ratio-of-ratios calibration are unverified"
        } else if consistentCandidatePct != nil && highSignal.acceptedWindows > 0 {
            provenance = .hardwareDerivedCandidate
            confidence = .low
            blocker = "V18 byte-74 candidate present without independent optical wavelength/calibration proof"
        } else if v20Active > 0 && maxEmitterConfigs == 1 {
            provenance = .singleEmitterConfigInsufficient
            confidence = .unavailable
            blocker = "Single V20 emitter config observed; calibrated SpO2 requires verified dual-wavelength red/IR channels"
        } else {
            provenance = .blockedNoQualifiedOpticalSignal
            confidence = .unavailable
            blocker = "No qualified resting multi-emitter optical window or calibration model available"
        }

        return OxygenPipelineAssessment(
            deviceID: deviceID ?? "",
            archiveRevision: provider?.archiveRevision ?? 0,
            sleepSessionID: session.lifecycleID,
            v18CandidatePct: consistentCandidatePct,
            v18QualifiedSeconds: highSignal.acceptedWindowSeconds,
            v20ActiveSeconds: v20Active,
            v20DistinctEmitterConfigs: maxEmitterConfigs,
            v20SaturatedOrFlatlineSeconds: v20ArtifactSeconds,
            quietContactConfirmedSeconds: quietConfirmed,
            calibrationProvenance: provenance,
            confidence: confidence,
            wavelengthMappingVerified: false,
            blocker: writerCensus.observedSeconds > 0 ? blocker + " · " + writerCensus.diagnosticText : blocker,
            writerCensus: writerCensus,
            evidenceCounts: EvidenceCounts(
                v18EligibleSeconds: highSignal.eligibleSeconds,
                v18QualityAcceptedSeconds: highSignal.acceptedSeconds,
                v18ObservedWindows: highSignal.observedWindows,
                v18AcceptedWindows: highSignal.acceptedWindows,
                v18ObservedRaw98Seconds: raw98Seconds,
                v20QualifiedSeconds: v20Qualified,
                quietMultiConfigSeconds: quietMultiConfig,
                v26Structural25HzSeconds: v26Structural,
                v26MorphologyEligible25HzSeconds: v26MorphologyEligible
            )
        )
    }
}

struct HealthMonitorSnapshot {
    /// `current`: values come from the session's own saved analysis.
    /// `recalculating`: analysis or upgrade reconciliation is active. Any
    /// visible readings still belong to the exact session; missing readings
    /// remain unavailable until evidence arrives.
    enum Freshness: Equatable { case current, recalculating }
    let readings: [HealthReading]
    var freshness: Freshness = .current
    var oxygenAssessment: OxygenPipelineAssessment? = nil
    var respiratoryAssessment: RespiratoryEvidenceSummary? = nil
    var observation = HealthMonitorObservation()
    subscript(_ vital: HealthVital) -> HealthReading { readings.first { $0.vital == vital }! }
    var withinCount: Int { readings.filter(\.verifiedWithinRange).count }
    var availableCount: Int { readings.filter { $0.value != nil }.count }
}

/// Empirical personal ranges from distinct, earlier, qualifying sleep nights.
/// Data availability, clinical validation and an in-range result are distinct.
enum HealthMonitor {
    static func make(days: [DayMetrics], session: SleepSession?,
                     analyzing: Bool = false,
                     calendar: Calendar = .current,
                     oxygenAssessment: OxygenPipelineAssessment? = nil,
                     respiratoryAssessment: RespiratoryEvidenceSummary? = nil,
                     dailyVitals: DailyMetricPresentation? = nil,
                     respiratoryCoverageMayBeMixed: Bool = false) -> HealthMonitorSnapshot {
        let recordedCalendar = session.map {
            SleepReliabilityV5.wakeDayCalendar(for: $0, fallback: calendar)
        } ?? calendar
        let key = session.map {
            JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)), calendar: recordedCalendar)
        }
        let fallbackKey = session.map {
            JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)), calendar: calendar)
        }
        // A day's vitals belong to the exact sleep window they were calculated
        // from. Analysis in progress never widens this match: a same-date row
        // with different (or unknown) bounds can hold HRV, RHR, respiration,
        // temperature and oxygen from a superseded window.
        func belongsToSession(_ day: DayMetrics) -> Bool {
            guard day.state == "sleep", let session,
                  let start = day.sleepStartUnix, let end = day.sleepEndUnix else { return false }
            return start == session.startUnix && end == session.endUnix - 1
        }
        let matching = days.filter(belongsToSession)
        // Prefer the recorded wake date; a legacy/full-analysis row may have
        // been keyed in the supplied calendar. Exact physical bounds are still
        // mandatory, so this fallback cannot select another night's values.
        let current = matching.first { $0.dateKey == key }
            ?? matching.first { $0.dateKey == fallbackKey }
        let prior = priorWindows(days, before: session, key: key, calendar: recordedCalendar)
        let readings = HealthVital.allCases.map { vital -> HealthReading in
            let value: Double?
            if let dailyVitals, vital == .hrv {
                value = dailyVitals.hrv
            } else if let dailyVitals, vital == .rhr {
                value = dailyVitals.rhr
            } else if let dailyVitals, vital == .respiration {
                value = dailyVitals.respiration
            } else {
                value = current.flatMap { measurement($0, vital: vital) }
            }
            let usesDailyVitals = dailyVitals != nil && [.hrv, .rhr, .respiration].contains(vital)
            let evidenceDay = usesDailyVitals
                ? (dailyVitals?.pending == false && dailyVitals?.sleepSessionID == session?.lifecycleID
                   ? dailyVitals?.day.flatMap { belongsToSession($0) ? $0 : nil } : nil)
                : current
            let evidence = signalEvidence(vital: vital, day: evidenceDay,
                value: value, selectedSession: session,
                pending: analyzing || dailyVitals?.pending == true,
                oxygenAssessment: oxygenAssessment, respiratoryAssessment: respiratoryAssessment,
                respiratoryCoverageMayBeMixed: respiratoryCoverageMayBeMixed)
            let values = baselineValues(prior, vital: vital)
            let enough = values.count >= 7
            let center = enough ? Stats.mean(values) : nil
            var range: ClosedRange<Double>?
            if enough, let low = values.min(), let high = values.max() { range = low...high }
            if vital == .oxygen {
                // Expose only the saved same-night candidate, separately from
                // the unavailable measured value. Never classify its range.
                let oxyBlocker = oxygenAssessment?.blocker
                return HealthReading(vital: vital, value: nil, status: value == nil ? .unavailable : .candidate,
                                     baselineDays: values.count, reference: nil,
                                     nightlyOxygenCandidate: value, unavailableReason: oxyBlocker,
                                     signalEvidence: evidence)
            }
            if vital == .temperature {
                let delta = value.flatMap { reading in center.map { reading - $0 } }
                let deviationRange = range.flatMap { raw in center.map { (raw.lowerBound - $0)...(raw.upperBound - $0) } }
                return HealthReading(vital: vital, value: delta,
                    status: value == nil ? .unavailable : (enough ? .candidate : .calibrating),
                    baselineDays: values.count, reference: deviationRange, nightlyTemperatureCandidate: value,
                    signalEvidence: evidence)
            }
            let status: HealthReading.Status
            if let value { status = range.map { $0.contains(value) ? .withinRange : .outsideRange } ?? .calibrating }
            else { status = .unavailable }
            let reason: String? = vital == .respiration && value == nil
                ? (current?.respiratoryReason ?? respiratoryAssessment?.safeFallbackReason)
                : nil
            return HealthReading(vital: vital, value: value, status: status,
                                 baselineDays: values.count, reference: range, unavailableReason: reason,
                                 signalEvidence: evidence)
        }
        let night: HealthMonitorObservation.Night
        if let session, session.startUnix > 0, session.endUnix > session.startUnix,
           session.endUnix <= Int(UInt32.max) + 1 {
            night = .selected(startUnix: session.startUnix, endUnix: session.endUnix,
                              timeZoneIdentifier: recordedCalendar.timeZone.identifier,
                              recordedZone: session.timezoneIdentifier.flatMap(TimeZone.init(identifier:)) != nil)
        } else {
            night = (analyzing || dailyVitals?.pending == true) ? .awaitingAnalysis : .noCurrentNight
        }
        return HealthMonitorSnapshot(readings: readings,
                                     freshness: analyzing ? .recalculating : .current,
                                     oxygenAssessment: oxygenAssessment,
                                     respiratoryAssessment: respiratoryAssessment,
                                     observation: HealthMonitorObservation(night: night))
    }

    /// Explain recorded coverage/availability without recalculating any vital.
    /// An unlinked daily override may not lend its duration to the selected night.
    private static func signalEvidence(vital: HealthVital, day: DayMetrics?, value: Double?,
                                       selectedSession: SleepSession?, pending: Bool,
                                       oxygenAssessment: OxygenPipelineAssessment?,
                                       respiratoryAssessment: RespiratoryEvidenceSummary?,
                                       respiratoryCoverageMayBeMixed: Bool) -> HealthMonitorSignalEvidence {
        guard let session = selectedSession else {
            return .init(reason: pending
                ? "Awaiting the current night's qualified analysis."
                : "No confirmed sleep analysis for the current night is available.")
        }
        var facts: [String] = []
        func appendCount(_ label: String, _ count: Int?, suffix: String = "") {
            if let count, count >= 0 { facts.append("\(label): \(count)\(suffix)") }
        }
        // This is supplemental signal-quality evidence, not an alternate
        // source of the stored candidate or a measured saturation percentage.
        if vital == .oxygen {
            let assessment = oxygenAssessment.flatMap { $0.sleepSessionID == session.lifecycleID ? $0 : nil }
            if let assessment {
                appendCount("Optical assessment candidate coverage", assessment.v18QualifiedSeconds, suffix: " s")
                appendCount("Optical assessment accepted windows", assessment.evidenceCounts?.v18AcceptedWindows)
                appendCount("Optical assessment observed windows", assessment.evidenceCounts?.v18ObservedWindows)
            }
            return .init(source: day != nil && value != nil ? "Source: saved band optical candidate (unverified)" : nil,
                         facts: facts,
                         reason: assessment?.blocker ?? (value == nil
                            ? "No qualified optical candidate or calibrated oxygen reading is available."
                            : "The saved band candidate has no independently validated oxygen calibration."),
                         exactNightValueLinked: day != nil && value != nil)
        }
        guard let day else {
            if value != nil {
                return .init(reason: "The saved value's evidence is not linked to this selected sleep window.")
            }
            if vital == .respiration, let assessment = respiratoryAssessment,
               assessment.sleepSessionID == session.lifecycleID, let reason = assessment.safeFallbackReason {
                return .init(reason: reason)
            }
            return .init(reason: pending
                ? "Awaiting the current night's qualified analysis."
                : "No exact-night saved analysis is available for this reading.")
        }
        switch vital {
        case .hrv:
            appendCount("Saved resting HRV window", day.hrvWindowSeconds, suffix: " s")
            return .init(source: "Source: saved overnight R–R (RMSSD) analysis", facts: facts,
                         reason: value == nil
                            ? (day.hrvWindowSeconds >= 0 && day.hrvWindowSeconds < 300
                                ? "The saved resting HRV window is shorter than the existing 300-second qualification requirement."
                                : "The saved overnight window has no qualified HRV result.")
                            : nil, exactNightValueLinked: value != nil)
        case .rhr:
            let seconds = day.restingHRWindowSeconds ?? day.hrvWindowSeconds
            appendCount(day.restingHRWindowSeconds == nil ? "Legacy shared overnight window" : "Saved resting HR window",
                        seconds, suffix: " s")
            return .init(source: "Source: saved overnight resting-heart-rate analysis", facts: facts,
                         reason: value == nil
                            ? (seconds >= 0 && seconds < 300
                                ? "The saved resting HR window is shorter than the existing 300-second qualification requirement."
                                : "The saved overnight window has no qualified resting heart rate.")
                            : nil, exactNightValueLinked: value != nil)
        case .respiration:
            appendCount("Saved accepted respiratory windows", day.respiratoryWindows)
            if respiratoryCoverageMayBeMixed {
                // With an exact-night partial morning overlay, a matching row
                // (including a duplicate daily override) does not establish
                // that its archived RR coverage belongs to the selected rate.
                facts.append("R–R coverage not shown: this night includes a morning respiratory overlay.")
            } else {
                appendCount("Saved valid R–R payload coverage", day.rrCoverageSeconds, suffix: " s")
            }
            let assessment = respiratoryAssessment.flatMap { $0.sleepSessionID == session.lifecycleID ? $0 : nil }
            return .init(source: "Source: saved overnight R–R timing (RSA estimate)", facts: facts,
                         reason: value == nil
                            ? (day.respiratoryReason ?? assessment?.safeFallbackReason ?? "No qualified respiratory estimate was saved for this window.")
                            : nil, exactNightValueLinked: value != nil)
        case .temperature:
            appendCount("Saved skin-temperature evidence", day.skinTemperatureSeconds, suffix: " s")
            let reason: String?
            if value != nil { reason = nil }
            else if day.sleepDurationReliable != true { reason = "The selected sleep window does not have the required reliable coverage for skin temperature." }
            else if day.skinTemperatureSource != NightTemperature.source { reason = "The saved skin-temperature source has not qualified for this estimate." }
            else if let seconds = day.skinTemperatureSeconds, seconds >= 0, seconds < 300 {
                reason = "The saved skin-temperature coverage is shorter than the existing 300-second qualification requirement."
            } else { reason = "No qualified skin-temperature estimate was saved for this window." }
            return .init(source: day.skinTemperatureSource == NightTemperature.source
                         ? "Source: saved band skin-temperature estimate" : nil, facts: facts, reason: reason,
                         exactNightValueLinked: value != nil)
        case .oxygen:
            return .init() // Handled above without treating optical estimates as measured.
        }
    }

    private struct Window: Hashable {
        let start: Int
        let end: Int // DayMetrics stores the last second inclusively.
    }

    private struct PriorWindow {
        let bounds: Window
        let key: String
        let rows: [DayMetrics]
    }

    /// DayMetrics has no historical device ID or revision. Consume the caller's
    /// scoped history; do not invent either field or join nonidentical windows.
    private static func priorWindows(_ days: [DayMetrics], before session: SleepSession?,
                                     key: String?, calendar: Calendar) -> [PriorWindow] {
        guard let session, let key else { return [] }
        var byBounds: [Window: [DayMetrics]] = [:]
        for day in days where day.state == "sleep" {
            guard let start = day.sleepStartUnix, let end = day.sleepEndUnix,
                  start >= 0, start <= end, end < session.startUnix else { continue }
            byBounds[Window(start: start, end: end), default: []].append(day)
        }
        return byBounds.compactMap { bounds, rows in
            let keys = Set(rows.map(\.dateKey))
            let selected: String
            if keys.count == 1, let existing = keys.first {
                selected = existing   // Keep an unambiguous recorded wake date after travel.
            } else {
                let wake = Date(timeIntervalSince1970: Double(bounds.end))
                let canonical = JournalStore.dayKey(for: wake, calendar: calendar)
                guard keys.contains(canonical) else { return nil }
                selected = canonical  // Choose an observed alias, never construct a new day.
            }
            guard selected < key else { return nil }
            return PriorWindow(bounds: bounds, key: selected, rows: rows)
        }
    }

    private static func baselineValues(_ nights: [PriorWindow], vital: HealthVital) -> [Double] {
        var candidates: [(night: PriorWindow, value: Double, representative: Bool)] = []
        for night in nights {
            let eligible = night.rows.filter { measurement($0, vital: vital) != nil }
            let values = Set(eligible.compactMap { measurement($0, vital: vital) })
            // No persisted revision can adjudicate disagreeing qualified values.
            // Exclude this vital only; other measures may still agree.
            guard values.count == 1, let value = values.first else { continue }
            candidates.append((night, value, vital != .temperature ||
                eligible.contains(where: isRepresentativeTemperatureBaselineDay)))
        }
        let preferRepresentative = vital == .temperature && candidates.contains { $0.representative }
        var distinct: [String: (window: Window, value: Double)] = [:]
        for (night, value, representative) in candidates where !preferRepresentative || representative {
            // One observation per wake date. Do not merge channels across naps or revisions.
            if let old = distinct[night.key]?.window,
               old.end > night.bounds.end || (old.end == night.bounds.end && old.start <= night.bounds.start) {
                continue
            }
            distinct[night.key] = (night.bounds, value)
        }
        return distinct.sorted { $0.key < $1.key }.suffix(30).map { $0.value.value }
    }

    private static func isRepresentativeTemperatureBaselineDay(_ day: DayMetrics) -> Bool {
        guard let seconds = day.skinTemperatureSeconds, seconds >= 300 else { return false }
        guard let start = day.sleepStartUnix, let end = day.sleepEndUnix, end >= start else {
            return true
        }
        let span = end - start + 1
        if span >= 14_400 {
            let required = max(1800, Int((Double(span) * NightTemperature.minimumCoverageFraction).rounded()))
            return seconds >= required
        }
        return true
    }

    private static func measurement(_ day: DayMetrics, vital: HealthVital) -> Double? {
        let value: Double?
        switch vital {
        case .rhr: return DailyMetricPresentation.qualifiedRHR(day)
        case .hrv: return DailyMetricPresentation.qualifiedHRV(day)
        case .respiration: return day.qualifiedRespiratoryRate
        case .temperature:
            value = day.qualifiedSkinTemperature
        case .oxygen: value = day.qualifiedOxygenCandidate
        }
        guard let value, value.isFinite, value > 0 else { return nil }
        switch vital {
        case .rhr, .hrv: return value
        case .respiration: return value
        case .temperature: return (20...43).contains(value) ? value : nil
        case .oxygen: return (70...100).contains(value) ? value : nil
        }
    }
}
