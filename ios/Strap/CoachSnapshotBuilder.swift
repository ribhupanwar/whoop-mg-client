import Foundation

/// Builds a structured, multi-day grounded biometric snapshot for STRAP Coach.
/// Exposes today's in-progress data, yesterday's finalized baseline, 7-day norms,
/// recent workouts, and Health Monitor status without fabricating numbers.
struct CoachBiometricSnapshotBuilder {
    static func build(
        days: [DayMetrics],
        runningObservations: [RunningVO2Observation] = [],
        recoveryScore: Double?,
        dayStrain: Double?,
        lastCaptureHRV: Double?,
        measuredRHR: Double?,
        recordedNights: [RecordedNight],
        detectedActivities: [ActivitySession],
        manualActivities: [ManualActivity] = [],
        healthMonitor: HealthMonitorSnapshot? = nil,
        now: Date = Date(),
        calendar: Calendar = .current,
        dailyVitals: DailyMetricPresentation? = nil
    ) -> String {
        let todayKey = JournalStore.dayKey(for: now, calendar: calendar)
        let yesterdayKey = calendar.date(byAdding: .day, value: -1, to: now)
            .map { JournalStore.dayKey(for: $0, calendar: calendar) }
        let historyStartKey = calendar.date(byAdding: .day, value: -7, to: now)
            .map { JournalStore.dayKey(for: $0, calendar: calendar) } ?? todayKey
        let sortedDays = Dictionary(days.map { ($0.dateKey, $0) }, uniquingKeysWith: { _, latest in latest })
            .values.sorted { $0.dateKey < $1.dateKey }
        func strain(_ value: Double?) -> Double? {
            value.flatMap { (0...21).contains($0) ? $0 : nil }
        }
        func pulse(_ value: Double?) -> Double? {
            value.flatMap { (35...220).contains($0) ? $0 : nil }
        }

        var sections: [String] = []

        // 1. TODAY's In-Progress Metrics
        let recText = recoveryScore.flatMap { (0...100).contains($0) ? $0 : nil }.map { "\(Int($0.rounded()))%" } ?? "Pending"
        let strainText = strain(dayStrain).map { String(format: "%.1f / 21.0", $0) } ?? "Unavailable"
        let todayNightlyHRV = dailyVitals != nil ? dailyVitals?.hrv : sortedDays.last(where: { $0.dateKey == todayKey })
            .flatMap(DailyMetricPresentation.qualifiedHRV)
        let latestNightlyDay = sortedDays.last(where: {
            $0.dateKey < todayKey && DailyMetricPresentation.qualifiedHRV($0) != nil
        })
        let latestNightlyText: String = {
            if let v = todayNightlyHRV {
                return String(format: "%.0f ms (qualified nightly)", v)
            }
            if let d = latestNightlyDay, let v = DailyMetricPresentation.qualifiedHRV(d) {
                return String(format: "Unavailable today (most recent qualified nightly: %.0f ms on %@)", v, d.dateKey)
            }
            return "Unavailable"
        }()
        let captureHRVText = lastCaptureHRV.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            .map { String(format: "%.0f ms (whole-capture resting summary, not nightly Recovery HRV)", $0) }
        let rhrText = pulse(measuredRHR).map { String(format: "%.0f bpm", $0) } ?? "Unavailable"

        var todayLines = [
            "• TODAY (\(todayKey)):",
            "  - Recovery: \(recText)",
            "  - Live Day Strain: \(strainText)",
            "  - Latest qualified nightly HRV: \(latestNightlyText)",
            "  - Current Resting HR: \(rhrText)"
        ]
        if let captureHRVText {
            todayLines.append("  - Whole-capture HRV summary: \(captureHRVText)")
        }
        if let lastNight = recordedNights.last(where: { $0.dateKey == todayKey }),
           lastNight.actualHours.isFinite, lastNight.actualHours > 0,
           lastNight.neededHours.isFinite, lastNight.neededHours > 0 {
            todayLines.append("  - Last Night's Sleep: \(String(format: "%.1f", lastNight.actualHours))h actual vs \(String(format: "%.1f", lastNight.neededHours))h needed")
        }
        sections.append(todayLines.joined(separator: "\n"))

        // 2. YESTERDAY's Finalized Metrics
        if let yesterday = sortedDays.last(where: { $0.dateKey == yesterdayKey }) {
            var yLines = ["• YESTERDAY (\(yesterday.dateKey)):"]
            if let yStrain = strain(yesterday.strain) {
                yLines.append("  - Final Day Strain: \(String(format: "%.1f", yStrain))")
            }
            if let duration = yesterday.reliableSleepHours {
                yLines.append("  - Sleep Duration: \(String(format: "%.1f", duration)) hrs")
            }
            if let yRHR = DailyMetricPresentation.qualifiedRHR(yesterday) {
                yLines.append("  - Resting HR: \(String(format: "%.0f bpm", yRHR))")
            }
            if let yHRV = DailyMetricPresentation.qualifiedHRV(yesterday) {
                yLines.append("  - RMSSD HRV: \(String(format: "%.0f ms", yHRV))")
            }
            sections.append(yLines.joined(separator: "\n"))
        }

        // 3. 7-DAY BASELINE TRENDS
        let last7 = sortedDays.filter { $0.dateKey >= historyStartKey && $0.dateKey < todayKey }
        if !last7.isEmpty {
            let validHRVs = last7.compactMap(DailyMetricPresentation.qualifiedHRV)
            let validRHRs = last7.compactMap(DailyMetricPresentation.qualifiedRHR)
            let validStrains = last7.compactMap { strain($0.strain) }

            var trendLines = [
                "• 7-DAY BASELINE TRENDS:",
                "  - Recorded days: \(last7.count) of 7"
            ]
            if let minH = validHRVs.min(), let maxH = validHRVs.max() {
                trendLines.append("  - Typical HRV Range: \(String(format: "%.0f–%.0f", minH, maxH)) ms")
            }
            if let minR = validRHRs.min(), let maxR = validRHRs.max() {
                trendLines.append("  - Typical RHR Range: \(String(format: "%.0f–%.0f", minR, maxR)) bpm")
            }
            if !validStrains.isEmpty {
                let avgStrain = validStrains.reduce(0.0, +) / Double(validStrains.count)
                trendLines.append("  - Average Day Strain: \(String(format: "%.1f", avgStrain))")
            }
            let sleep = last7.compactMap(\.reliableSleepHours).filter { $0.isFinite && $0 > 0 }
            if !sleep.isEmpty {
                let mean = sleep.reduce(0, +) / Double(sleep.count)
                trendLines.append("  - Recorded sleep mean: \(String(format: "%.1f", mean)) h (\(sleep.count) nights)")
            }
            trendLines.append("  - Days with HRV \(validHRVs.count), resting HR \(validRHRs.count), strain \(validStrains.count)")
            sections.append(trendLines.joined(separator: "\n"))
        }

        // 4. RECENT WORKOUTS
        var workoutLines = ["• RECENT WORKOUTS:"]
        var renderedWorkouts = 0
        let nowUnix = now.timeIntervalSince1970
        let earliestWorkout = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now))?
            .timeIntervalSince1970 ?? nowUnix
        let recentDetected = detectedActivities.filter {
            Double($0.startUnix) >= earliestWorkout && Double($0.endUnix) <= nowUnix && $0.endUnix >= $0.startUnix
        }.sorted { $0.startUnix > $1.startUnix }
        let runs = recentDetected.filter { $0.kind == "run" }
        if !runs.isEmpty {
            let minutes = runs.reduce(0.0) { $0 + $1.minutes }
            workoutLines.append("  - Detected running: \(Int(minutes.rounded())) min across \(runs.count) sessions since \(historyStartKey), including today")
        }
        let stamp = Int(nowUnix)
        if let current = RunningVO2Evaluator.trend(from: runningObservations, nowUnix: stamp) {
            let value = String(format: "%.1f", current.value)
            workoutLines.append("  - Running VO₂max estimate: \(value) ml/kg/min, 30-day GPS and HR median, \(current.qualifiedRuns) runs on \(current.distinctDays) days")
            if let prior = RunningVO2Evaluator.trend(from: runningObservations, nowUnix: stamp - 30 * 86_400 - 1) {
                workoutLines.append("  - Previous window estimate: \(String(format: "%.1f", prior.value)) ml/kg/min. Measurement noise is unknown.")
            }
        } else {
            workoutLines.append("  - Running VO₂max estimate: Unavailable")
        }
        for w in recentDetected.prefix(4) {
            let dur = Int(round(w.minutes))
            let s = strain(w.strain).map { String(format: "Strain %.1f", $0) } ?? "No strain"
            let hr = pulse(w.meanHR).map { String(format: "Avg HR %.0f bpm", $0) } ?? ""
            let details = [s, hr].filter { !$0.isEmpty }.joined(separator: ", ")
            workoutLines.append("  - \(w.kind.capitalized): \(dur) min (\(details))")
            renderedWorkouts += 1
        }
        let recentManual = manualActivities.filter { $0.dateKey >= historyStartKey && $0.dateKey <= todayKey }
            .sorted { $0.dateKey > $1.dateKey }
        for m in recentManual.prefix(max(0, 4 - renderedWorkouts)) {
            let label = m.name.isEmpty ? m.kind.label : m.name
            workoutLines.append("  - \(label): \(m.minutes) min (Manual log)")
            renderedWorkouts += 1
        }
        if renderedWorkouts == 0 {
            workoutLines.append("  - None recorded in recent window.")
        }
        sections.append(workoutLines.joined(separator: "\n"))

        // 5. HEALTH MONITOR VITALS
        if let hm = healthMonitor, hm.freshness == .current {
            func status(_ vital: HealthVital) -> String {
                hm.readings.first { $0.vital == vital }?.statusText ?? "UNAVAILABLE"
            }
            let vLines = [
                "• HEALTH MONITOR CORRIDORS:",
                "  - Resting HR: \(status(.rhr))",
                "  - Heart Rate Variability: \(status(.hrv))",
                "  - Respiratory Rate: \(status(.respiration))",
                "  - Skin Temperature: \(status(.temperature))",
                "  - Blood Oxygen: \(status(.oxygen))"
            ]
            sections.append(vLines.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n")
    }
}
