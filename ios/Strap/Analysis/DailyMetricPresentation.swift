import Foundation

/// Publication of a saved or newly calculated overnight measurement for one wake date.
struct DailyMetricPresentation: Equatable {
    enum Status: Equatable { case pending, unavailable, qualified }

    let dateKey: String
    let sleepSessionID: String?
    let archiveRevision: Int
    let measuredAt: Date?
    let day: DayMetrics?
    let pending: Bool

    var hrv: Double? { pending ? nil : day.flatMap(Self.qualifiedHRV) }
    var rhr: Double? { pending ? nil : day.flatMap(Self.qualifiedRHR) }
    var respiration: Double? { pending ? nil : day?.qualifiedRespiratoryRate }
    var hrvStatus: Status { pending ? .pending : (hrv == nil ? .unavailable : .qualified) }
    var rhrStatus: Status { pending ? .pending : (rhr == nil ? .unavailable : .qualified) }
    var respirationStatus: Status { pending ? .pending : (respiration == nil ? .unavailable : .qualified) }

    static func qualifiedHRV(_ day: DayMetrics) -> Double? {
        guard day.state == "sleep", day.hrvWindowSeconds >= 300, let ln = day.lnRMSSD else { return nil }
        let value = exp(ln)
        return value.isFinite && value > 0 ? value : nil
    }

    static func qualifiedRHR(_ day: DayMetrics) -> Double? {
        // The legacy monitor used the overnight window when RHR had no separate duration.
        guard day.state == "sleep", (day.restingHRWindowSeconds ?? day.hrvWindowSeconds) >= 300,
              let value = day.restingHR, (35...220).contains(value) else { return nil }
        return value
    }
}

struct DailyMetricPublication {
    let todayKey: String
    let byDate: [String: DailyMetricPresentation]
    let latestNight: LatestNightDisplay?
    private let days: [DayMetrics]
    private let latestAssessment: DatedRecovery?

    static func make(days: [DayMetrics], summary: CaptureSummary?, immediateDay: DayMetrics?,
                     reconciling: Bool, archiveRevision: Int, recovery: Double?,
                     sleepPerformance: Double?, sleepNeedHours: Double = 8, now: Date = Date(), calendar: Calendar = .current) -> Self {
        let today = JournalStore.dayKey(for: now, calendar: calendar)
        let sessions = summary?.sleepSessions ?? []
        let pendingIDs = summary?.unscoredSleepSessionIDs ?? []
        let sessionsByBounds = Dictionary(sessions.map {
            (boundsKey(start: $0.startUnix, end: $0.endUnix), $0)
        }, uniquingKeysWith: { _, last in last })
        var byDate: [String: DailyMetricPresentation] = [:]

        // A cached row for today may describe a superseded sleep window.
        // Today's entry is supplied exclusively by the canonical lookup below.
        for day in days where day.dateKey < today && day.state == "sleep" {
            guard let start = day.sleepStartUnix, let end = day.sleepEndUnix, start <= end, end < Int.max else { continue }
            let key = boundsKey(start: start, end: end + 1)
            let session = sessionsByBounds[key]
            byDate[day.dateKey] = DailyMetricPresentation(dateKey: day.dateKey,
                sleepSessionID: session?.lifecycleID ?? key, archiveRevision: archiveRevision,
                measuredAt: Date(timeIntervalSince1970: Double(end)), day: day,
                pending: session.map { pendingIDs.contains($0.lifecycleID) } ?? false)
        }

        var latest: LatestNightDisplay?
        if let session = summary?.latestSleepSession, session.startUnix < session.endUnix {
            var day = DailyAnalysis.recoveryDay(for: session, in: days, calendar: calendar)
                ?? DailyAnalysis.recoveryDay(for: session, in: immediateDay.map { [$0] } ?? [], calendar: calendar)
            if var matched = day,
               matched.qualifiedRespiratoryRate == nil,
               let immediateDay,
               DailyAnalysis.recoveryDay(for: session, in: [immediateDay], calendar: calendar) != nil,
               let rate = immediateDay.qualifiedRespiratoryRate {
                matched.respiratoryRate = rate
                matched.respiratoryWindows = immediateDay.respiratoryWindows
                matched.respiratoryReason = immediateDay.respiratoryReason
                day = matched
            }
            let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
            let wakeCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
            let key = day?.dateKey ?? JournalStore.dayKey(for: wake, calendar: wakeCalendar)
            let pending = reconciling || pendingIDs.contains(session.lifecycleID)
            let aliases = byDate.values.filter { candidate in
                guard candidate.dateKey != key,
                      let start = candidate.day?.sleepStartUnix, let end = candidate.day?.sleepEndUnix else { return false }
                return max(start, session.startUnix) <= min(end, session.endUnix - 1)
            }
            for alias in aliases {
                byDate[alias.dateKey] = DailyMetricPresentation(dateKey: alias.dateKey,
                    sleepSessionID: session.lifecycleID, archiveRevision: archiveRevision,
                    measuredAt: nil, day: nil, pending: pending)
            }
            byDate[key] = DailyMetricPresentation(dateKey: key, sleepSessionID: session.lifecycleID,
                archiveRevision: archiveRevision, measuredAt: day == nil ? nil : wake, day: day, pending: pending)
            latest = LatestNightDisplay(dateKey: key, pending: pending,
                recoveryScore: recovery, sleepPerformance: sleepPerformance, day: day)
        }
        if byDate[today] == nil {
            byDate[today] = DailyMetricPresentation(dateKey: today, sleepSessionID: nil,
                archiveRevision: archiveRevision, measuredAt: nil, day: nil, pending: reconciling)
        }
        let assessment = summary?.latestSleepSession.map {
            DailyAnalysis.recoveryAssessment(for: $0, in: days, immediateDay: immediateDay,
                sleepNeedHours: sleepNeedHours, date: now, calendar: calendar)
        }
        return Self(todayKey: today, byDate: byDate, latestNight: latest, days: days, latestAssessment: assessment)
    }

    func comparison(for date: Date, calendar: Calendar = .current) -> (Baseline, days: Int)? {
        let key = JournalStore.dayKey(for: date, calendar: calendar)
        guard let snapshot = byDate[key], snapshot.hrv != nil || snapshot.rhr != nil else { return nil }
        let assessment: DatedRecovery
        if latestAssessment?.dateKey == key, let latestAssessment {
            assessment = latestAssessment
        } else {
            // Reuse the dated Recovery comparison, including its paired prior-day
            // window and log-space HRV mean.
            assessment = DatedRecovery.evaluate(day: snapshot.day, priorDays: days, date: date,
                sleepNeedHours: 8, calendar: calendar)
        }
        guard let baseline = assessment.baseline else { return nil }
        return (baseline, days: assessment.baselineDays.count)
    }

    func applying(to points: [MetricDay]) -> [MetricDay] {
        MetricTimeline.applyingLatestNight(points, latestNight: latestNight).map { point in
            var point = point
            if let snapshot = byDate[point.key] {
                point.dailyVitals = snapshot
            } else if point.recorded?.lnRMSSD != nil || point.recorded?.restingHR != nil || point.recorded?.respiratoryRate != nil {
                // Preserve the separately labelled import feature for historical gaps
                // without publishing unqualified local biometrics.
                point.dailyVitals = DailyMetricPresentation(dateKey: point.key, sleepSessionID: nil,
                    archiveRevision: 0, measuredAt: nil, day: nil, pending: false)
            }
            if point.key == todayKey, point.latestNight == nil {
                point.latestNight = LatestNightDisplay(dateKey: todayKey, pending: true,
                    recoveryScore: nil, sleepPerformance: nil, day: nil)
                point.recovery = nil
            }
            return point
        }
    }

    private static func boundsKey(start: Int, end: Int) -> String { "\(start)-\(end)" }
}
