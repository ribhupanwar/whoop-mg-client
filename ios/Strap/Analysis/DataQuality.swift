import Foundation

/// Explain measured data coverage without inventing sensor values.
enum DataQuality {
    struct Item: Identifiable {
        let name: String
        let available: Int
        let total: Int
        let reason: String
        var id: String { name }
        var percentage: Int { total > 0 ? Int((100.0 * Double(available) / Double(total)).rounded()) : 0 }
    }

    struct OpticalDiagnostics {
        var total = 0
        var nonSaturated = 0
        var saturated = 0
        var saturationUnknown = 0
        var contaminated = 0
        var qualified = 0
        var unqualified: Int { total - qualified - contaminated }
        // Shadow-only R18 inner[105..108] log-variance diagnostic parity with Python SensorQualityMonitor.
        // Validated across 3 diagnostic DBs (non-overlapping holdout AUC 0.9026-0.9296; sleep-2 0.9727-0.9766).
        // Trailing/contemporaneous indicator only; never score-gating.
        var signalQualityLogVarianceAssessed = 0
        var signalQualityLogVarianceElevated = 0
        var signalQualityLogVarianceMedian: Double?
        static let signalQualityLogVarianceThreshold = -5.2
        /// Derived HR tracker 1-sigma (BPM) from median `ln(Var[Hz^2])`: `60 * exp(lv / 2)`.
        /// Traced in Maverick 50.41.1.0 (0x63d08 -> logf, 0x63d56 -> *60). Diagnostic-only.
        var pdafHRSigmaBPMMedian: Double? {
            DataQuality.pdafHRSigmaBPM(signalQualityLogVarianceMedian)
        }
    }

    static func pdafHRSigmaBPM(_ logVariance: Double?) -> Double? {
        guard let lv = logVariance, lv.isFinite, (-20.0...20.0).contains(lv) else { return nil }
        return (60.0 * exp(lv / 2.0) * 1000.0).rounded() / 1000.0
    }

    /// Rows already selected once per second by the provider. The status
    /// counts are independent from the disjoint quality evidence populations.
    /// This is explanatory only; never feed it to a physiological estimator.
    static func opticalDiagnostics(_ rows: [V18Sample]) -> OpticalDiagnostics {
        var result = OpticalDiagnostics()
        var logVariances: [Double] = []
        for row in rows {
            result.total += 1
            if let lv = row.signalQualityLogVariance, lv.isFinite {
                logVariances.append(lv)
                if lv >= OpticalDiagnostics.signalQualityLogVarianceThreshold {
                    result.signalQualityLogVarianceElevated += 1
                }
            }
            let saturation = row.opticalSaturated
            if saturation == true { result.saturated += 1 }
            else if saturation == false { result.nonSaturated += 1 }
            else { result.saturationUnknown += 1 }
            let quality = row.opticalQualityRaw
            let psnr = row.availablePSNRA
            guard let motion = row.dynamicAccelG, motion.isFinite, motion >= 0 else { continue }
            let contaminated = motion > 0.10 &&
                (quality.map { $0 < 120 } == true || psnr.map { $0 <= 5 } == true || saturation == true)
            if contaminated {
                result.contaminated += 1
            } else if row.wearing, saturation == false,
                      let quality, (120...255).contains(quality),
                      let psnr, (6...127).contains(psnr) {
                result.qualified += 1
            }
        }
        result.signalQualityLogVarianceAssessed = logVariances.count
        if !logVariances.isEmpty {
            logVariances.sort()
            let mid = logVariances.count / 2
            result.signalQualityLogVarianceMedian = logVariances.count.isMultiple(of: 2)
                ? (logVariances[mid - 1] + logVariances[mid]) / 2.0
                : logVariances[mid]
        }
        return result
    }

    static func inspect(
        _ summary: CaptureSummary?,
        snapshot: PhysiologicalFeatureProvider.Snapshot? = nil
    ) -> [Item] {
        guard let summary, summary.sampleCount > 0 else {
            return [Item(name: "Capture", available: 0, total: 0,
                         reason: "No band history has been analyzed yet. Connect and sync your band.")]
        }
        let total = summary.sampleCount
        var items = [
            Item(name: "On-wrist HR", available: summary.wearingCount, total: total,
                 reason: "Off-wrist and missing records cannot support HR-based estimates."),
            Item(name: "Steps", available: summary.steps == nil ? 0 : 1, total: 1,
                 reason: summary.steps == nil ? "No decoded step counter in this capture." :
                    "Step counter was decoded, but per-sample coverage is not available; this is availability, not coverage."),
            Item(name: "HRV", available: summary.hrv.rmssdMS == nil ? 0 : 1, total: 1,
                 reason: summary.hrv.rmssdMS == nil ? "No qualifying resting R-R window." :
                    "Resting R-R estimate available."),
            Item(name: "Sleep stages", available: !summary.latestHeldWakeEvaluationPending && summary.latestSleepSession?.isComplete == true ? 1 : 0,
                 total: 1, reason: summary.latestHeldWakeEvaluationPending ? "Current sleep evaluation pending." : summary.latestSleepSession?.durationReason ??
                    "A complete estimated night is required for reliable sleep duration."),
            Item(name: "Activity detection", available: summary.activities.isEmpty ? 0 : 1, total: 1,
                 reason: summary.activities.isEmpty ?
                    "No sustained motion/HR session met detection thresholds." :
                    "Detected sessions require measured evidence; verify against your workout log."),
            Item(name: "Respiration (shadow/RR)",
                 available: summary.respiration.available ? summary.respiration.windows : 0,
                 total: max(summary.respiration.windows, summary.respiration.available ? 1 : 0),
                 reason: summary.respiration.breathsPerMinute.map {
                     String(format: "RSA consensus %.1f rpm across %d beats / %d windows.", $0, summary.respiration.beats, summary.respiration.windows)
                 } ?? (summary.respiration.reason ?? "Insufficient stationary RSA windows.")),
            Item(name: "SpO₂ candidate (shadow)",
                 available: summary.spo2.readings,
                 total: summary.spo2.readings + summary.spo2.saturated + summary.spo2.diagnostic,
                 reason: "Candidate byte only (\(summary.spo2.readings) in-band, \(summary.spo2.saturated) saturated, \(summary.spo2.diagnostic) diagnostic); never clinical SpO₂.")
        ]

        if let fw = snapshot?.firmwareTelemetrySummary() {
            let totalMotionSec = max(fw.motionSource.r21Seconds + fw.motionSource.r22Tag6Seconds, 1)
            let activeMotionSec = fw.motionSource.provenance == .r21Primary
                ? fw.motionSource.r21Seconds : fw.motionSource.r22Tag6Seconds
            items.append(Item(
                name: "Motion source provenance",
                available: activeMotionSec,
                total: totalMotionSec,
                reason: "Source: \(fw.motionSource.provenance.rawValue); R22 Tag-5/R26 duplicates suppressed: \(fw.motionSource.r22Tag5DuplicateSuppressedCount)."
            ))
            let optical = opticalDiagnostics(snapshot.map { Array($0.v18ByUnix.values) } ?? [])
            let qualityMedian = fw.telemetry.optical.medianOpticalQualityRaw.map { String(format: "%.0f", $0) } ?? "n/a"
            items.append(Item(
                name: "Optical saturation flags",
                available: optical.nonSaturated,
                total: optical.total,
                reason: "Qualified clear flags: \(optical.nonSaturated); flagged: \(optical.saturated); unknown: \(optical.saturationUnknown). Not a signal-quality decision."
            ))
            items.append(Item(
                name: "Qualified optical diagnostics (shadow)",
                available: optical.qualified,
                total: optical.total,
                reason: "Raw quality median: \(qualityMedian); pSNR-A available: \(fw.telemetry.optical.validPSNRASeconds). Positive diagnostic agreement only; contaminated: \(optical.contaminated); unqualified or unknown: \(optical.unqualified). Not a clinical quality gate."
            ))
            if optical.contaminated > 0 {
                items.append(Item(
                    name: "Motion-contaminated optical PPG",
                    available: optical.contaminated,
                    total: optical.total,
                    reason: "\(optical.contaminated)s had dynamic accel > 0.10 g paired with low optical quality or saturation."
                ))
            }
            if optical.signalQualityLogVarianceAssessed > 0 {
                let lvMedian = optical.signalQualityLogVarianceMedian.map { String(format: "%.2f", $0) } ?? "n/a"
                let sigma = optical.pdafHRSigmaBPMMedian.map { String(format: " (~%.1f bpm 1σ)", $0) } ?? ""
                items.append(Item(
                    name: "R18 log-variance quality (shadow)",
                    available: optical.signalQualityLogVarianceAssessed - optical.signalQualityLogVarianceElevated,
                    total: optical.total > 0 ? optical.signalQualityLogVarianceAssessed : 0,
                    reason: String(format: "Median: %@%@; >= %.1f: %d s (PDAF tracker log-var; non-gating).", lvMedian, sigma, OpticalDiagnostics.signalQualityLogVarianceThreshold, optical.signalQualityLogVarianceElevated)
                ))
            }
            items.append(Item(
                name: "Step & orientation telemetry",
                available: fw.telemetry.steps.hardwareEDMPSeconds + fw.telemetry.steps.softwareMLPOverrideSeconds,
                total: fw.telemetry.uniqueSeconds,
                reason: "HW-EDMP: \(fw.telemetry.steps.hardwareEDMPSeconds)s, SW-MLP override: \(fw.telemetry.steps.softwareMLPOverrideSeconds)s, 5s orientation shifts: \(fw.telemetry.orientation.orientationChange5sCount)."
            ))
            if fw.telemetry.optical.nonzeroSpectralPeakSeconds > 0 {
                items.append(Item(
                    name: "R18 motion spectrum (inner[97])",
                    available: fw.telemetry.optical.nonzeroSpectralPeakSeconds,
                    total: fw.telemetry.uniqueSeconds,
                    reason: "\(fw.telemetry.optical.spectralReferenceDiagnosticLabel). Reference grid, not step cadence."
                ))
            }
        }
        return items
    }
}
