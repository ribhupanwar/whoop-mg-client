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
            Item(name: "Sleep stages", available: summary.latestSleepSession?.isComplete == true ? 1 : 0,
                 total: 1, reason: summary.latestSleepSession?.durationReason ??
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
            items.append(Item(
                name: "Optical quality & saturation",
                available: fw.telemetry.optical.nonSaturatedSeconds,
                total: fw.telemetry.optical.nonSaturatedSeconds + fw.telemetry.optical.saturatedSeconds,
                reason: "inner[32] median: \(fw.telemetry.optical.medianOpticalQualityRaw.map { String(format: "%.0f", $0) } ?? "n/a"); pSNR-A valid: \(fw.telemetry.optical.validPSNRASeconds); saturated: \(fw.telemetry.optical.saturatedSeconds)."
            ))
            let contamCount = snapshot?.v18ByUnix.values.filter {
                guard let g = $0.dynamicAccelG, g.isFinite, g > 0.10 else { return false }
                return ($0.opticalQualityRaw ?? 255) < 120 || ($0.availablePSNRA ?? 99) <= 5 || $0.opticalSaturated == true
            }.count ?? 0
            if contamCount > 0 {
                items.append(Item(
                    name: "Motion-contaminated optical PPG",
                    available: contamCount,
                    total: max(fw.telemetry.uniqueSeconds, contamCount),
                    reason: "\(contamCount)s had dynamic accel > 0.10 g paired with low optical quality or saturation."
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
                    name: "PPG harmonic reference (inner[97])",
                    available: fw.telemetry.optical.nonzeroSpectralPeakSeconds,
                    total: fw.telemetry.uniqueSeconds,
                    reason: "Median \(fw.telemetry.optical.medianSpectralPeakCPM.map { String(format: "%.1f cpm", $0) } ?? "n/a") (motion-cancellation reference, not rep count)."
                ))
            }
        }
        return items
    }
}
