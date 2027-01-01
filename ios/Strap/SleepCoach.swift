import Foundation

// MARK: - Inputs

enum SleepIntent: String, Codable, CaseIterable, Identifiable {
    case hard
    case easy
    case rest

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Planning labels have no validated effect on sleep duration.
    var extraHours: Double { 0 }
}

/// One recorded night. `dateKey` is the wake-up morning (yyyy-MM-dd) so
/// lexicographic sort == chronological sort. Built by `AppStore.recordedNights`
/// from the captured per-day metrics.
struct RecordedNight: Equatable {
    let dateKey: String
    let neededHours: Double
    let actualHours: Double
    var efficiency: Double? = nil
}

// MARK: - Output

struct SleepNeedBreakdown: Codable, Equatable {
    let baselineHours: Double
    let appliedDebtHours: Double
    let additionalHours: Double

    var totalHours: Double { baselineHours + appliedDebtHours + additionalHours }
}

struct SleepRecommendation: Encodable, Equatable {
    let baselineHours: Double
    let appliedDebtHours: Double
    let additionalHours: Double
    let measuredEfficiency: Double?
    let needHours: Double
    let timeInBedHours: Double
    /// Minutes since midnight, always 0..<1440 (wraps past midnight).
    let bedtimeMinutes: Int
    let wakeMinutes: Int
    /// nil == debt unknown (no recorded nights yet).
    let debtHours: Double?
}

// MARK: - Coach math (our own published-science coach, Kitamura 2016 debt model)

enum SleepCoach {
    static let defaultBaselineHours = 8.0
    static let minimumHistoryNights = 3
    /// At most 2 h of debt joins one night's need.
    static let debtCapHours = 2.0
    static let debtWindowNights = 14

    /// Running balance of (need − actual), floored at 0, over the last
    /// 14 nights. Three distinct nights are required before applying an estimate.
    static func sleepDebt(nights: [RecordedNight]) -> Double? {
        let valid = nights.filter {
            (5...12).contains($0.neededHours) && (0..<24).contains($0.actualHours)
        }
        let distinct = Dictionary(valid.map { ($0.dateKey, $0) }, uniquingKeysWith: { _, latest in latest })
        let recent = distinct.values.sorted { $0.dateKey < $1.dateKey }.suffix(debtWindowNights)
        guard recent.count >= minimumHistoryNights else { return nil }
        var balance = 0.0
        for night in recent {
            balance = max(0.0, balance + (night.neededHours - night.actualHours))
        }
        return balance
    }

    static func recentNights(_ nights: [RecordedNight], ending now: Date, calendar: Calendar = .current) -> [RecordedNight] {
        let today = calendar.startOfDay(for: now)
        let first = calendar.date(byAdding: .day, value: 1 - debtWindowNights, to: today) ?? today
        let lower = JournalStore.dayKey(for: first, calendar: calendar)
        let upper = JournalStore.dayKey(for: today, calendar: calendar)
        return nights.filter { (lower...upper).contains($0.dateKey) }
    }

    static func efficiency(nights: [RecordedNight]) -> Double? {
        let distinct = Dictionary(nights.map { ($0.dateKey, $0) }, uniquingKeysWith: { _, latest in latest })
        let values = distinct.values.compactMap(\.efficiency).filter { $0 > 0 && $0 <= 1 }
        guard values.count >= minimumHistoryNights else { return nil }
        return Stats.median(values)
    }

    static func matchesSavedCorrection(
        start: Int, end: Int, corrections: [String: [Int]]
    ) -> Bool {
        guard let times = SleepCorrectionStore.times(
            for: SleepPeriod(startUnix: start, endUnix: end, quietFraction: 0, meanHR: 0, wakeEvents: 0),
            overrides: corrections
        ) else { return true }
        return times[0] == start && times[1] == end + 1
    }

    static func recordedNights(
        days: [DayMetrics], sessions: [SleepSession], imported: [String: WhoopImportedDay],
        baselineHours: Double, corrections: [String: [Int]], calendar: Calendar = .current
    ) -> [RecordedNight] {
        var result: [String: RecordedNight] = [:]
        var acceptedBounds: [Range<Int>] = []
        let editedStarts = Set(sessions.filter(\.isEdited).map(\.startUnix))
        let local = days.compactMap { day -> (DayMetrics, Range<Int>, Double)? in
            guard day.state != "sleep_pending", let hours = day.reliableSleepHours, let start = day.sleepStartUnix,
                  let end = day.sleepEndUnix, start > 0, end >= start, end < Int.max,
                  matchesSavedCorrection(start: start, end: end, corrections: corrections)
            else { return nil }
            return (day, start..<(end + 1), hours)
        }.sorted { lhs, rhs in
            let lhsEdited = editedStarts.contains(lhs.1.lowerBound)
            let rhsEdited = editedStarts.contains(rhs.1.lowerBound)
            if lhsEdited != rhsEdited { return lhsEdited }
            return lhs.1.upperBound > rhs.1.upperBound
        }
        for (day, bounds, hours) in local {
            guard result[day.dateKey] == nil,
                  !acceptedBounds.contains(where: { $0.overlaps(bounds) }) else { continue }
            let session = sessions.first {
                $0.startUnix == bounds.lowerBound && $0.endUnix == bounds.upperBound
            }
            result[day.dateKey] = RecordedNight(dateKey: day.dateKey, neededHours: baselineHours,
                actualHours: hours, efficiency: session.flatMap(\.efficiencyPct).map { $0 / 100 })
            acceptedBounds.append(bounds)
        }
        var protected = Set(days.filter { $0.sleepStartUnix != nil || $0.state == "sleep_pending" }.map(\.dateKey))
        var protectedBounds: [Range<Int>] = days.compactMap { day in
            guard let start = day.sleepStartUnix, let end = day.sleepEndUnix,
                  end >= start, end < Int.max else { return nil }
            return start..<(end + 1)
        }
        for session in sessions {
            let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
            protected.insert(JournalStore.dayKey(for: wake, calendar: calendar))
            if session.endUnix > session.startUnix {
                protectedBounds.append(session.startUnix..<session.endUnix)
            }
        }
        for key in imported.keys.sorted(by: >) where result[key] == nil && !protected.contains(key) {
            guard let day = imported[key], let hours = day.sleepHours, let minutes = day.timeInBedMinutes,
                  hours > 0, minutes >= hours * 60, minutes <= 1440 else { continue }
            if let start = day.onsetUnix, let end = day.wakeUnix {
                guard end > start else { continue }
                let bounds = start..<end
                guard !protectedBounds.contains(where: { $0.overlaps(bounds) }) else { continue }
                protectedBounds.append(bounds)
            }
            // Imported targets may include adjustments. Only use the observed durations.
            result[key] = RecordedNight(dateKey: key, neededHours: baselineHours,
                actualHours: hours, efficiency: hours * 60 / minutes)
        }
        return result.values.sorted { $0.dateKey < $1.dateKey }
    }

    /// Additional sleep requirement from daytime strain, based on WHOOP patent and GenieMax models:
    /// High-strain daytime exertion increases cellular recovery and slow-wave sleep requirements (up to 45 min).
    static func strainAdditionalHours(dayStrain: Double) -> Double {
        guard dayStrain.isFinite, dayStrain > 0 else { return 0 }
        return (min(21.0, dayStrain) / 21.0) * 0.75
    }

    /// Sleep need incorporating daytime physical strain alongside baseline and accumulated debt.
    static func sleepNeed(baseNeedHours: Double, debtHours: Double?, additionalHours: Double = 0, dayStrain: Double? = nil) -> SleepNeedBreakdown {
        let baseline = (5...12).contains(baseNeedHours) ? baseNeedHours : defaultBaselineHours
        let debt = debtHours.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let strainExtra = dayStrain.map { strainAdditionalHours(dayStrain: $0) } ?? 0
        return SleepNeedBreakdown(baselineHours: baseline, appliedDebtHours: min(debt ?? 0, debtCapHours),
                                  additionalHours: additionalHours + strainExtra)
    }

    /// A completed night cannot contribute to the target it is evaluated against.
    /// Optional prior-day physiological strain adds restorative need (up to +0.75h at 21.0 strain)
    /// and verified daytime naps credit against accumulated sleep debt.
    static func scoredNightNeed(baseNeedHours: Double, priorNights: [RecordedNight],
                                wakeDate: Date,
                                priorDayStrain: Double? = nil,
                                priorDayNapHours: Double = 0,
                                calendar: Calendar = .current) -> SleepNeedBreakdown {
        let wakeDay = calendar.startOfDay(for: wakeDate)
        let priorDay = calendar.date(byAdding: .day, value: -1, to: wakeDay) ?? wakeDay
        let dateKey = JournalStore.dayKey(for: wakeDate, calendar: calendar)
        let eligible = recentNights(priorNights, ending: priorDay, calendar: calendar)
            .filter { $0.dateKey < dateKey }
        let rawDebt = sleepDebt(nights: eligible)
        let napCredit = priorDayNapHours.isFinite && priorDayNapHours > 0 ? min(3.0, priorDayNapHours) : 0
        let adjustedDebt = rawDebt.map { max(0.0, $0 - napCredit) }
        return sleepNeed(baseNeedHours: baseNeedHours, debtHours: adjustedDebt, dayStrain: priorDayStrain)
    }

    /// One target for canonical and bounded End Sleep paths. Daily sleepHours
    /// already includes complete naps. A represented day cannot get another
    /// nap credit; only complete, nonoverlapping, otherwise unrepresented naps can.
    static func scoredNightNeed(baseNeedHours: Double, days: [DayMetrics],
                                sessions: [SleepSession], imported: [String: WhoopImportedDay],
                                corrections: [String: [Int]], session: SleepSession,
                                calendar: Calendar = .current,
                                classificationCalendar: Calendar = .current) -> SleepNeedBreakdown {
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        let wakeCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let priorDay = wakeCalendar.date(byAdding: .day, value: -1,
            to: wakeCalendar.startOfDay(for: wake)) ?? wake
        let priorKey = JournalStore.dayKey(for: priorDay, calendar: wakeCalendar)
        let recorded = recordedNights(days: days, sessions: sessions, imported: imported,
            baselineHours: baseNeedHours, corrections: corrections, calendar: wakeCalendar)
        let strain = days.first { $0.dateKey == priorKey }?.strain
        var credited: [Range<Int>] = []
        var napHours = 0.0
        if !recorded.contains(where: { $0.dateKey == priorKey }) {
            let candidates = sessions.filter {
                $0.classification(in: classificationCalendar) == .nap && $0.endUnix <= session.startUnix &&
                $0.endUnix > $0.startUnix &&
                JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)),
                                    calendar: wakeCalendar) == priorKey
            }.sorted { ($0.asleepHours ?? 0) > ($1.asleepHours ?? 0) }
            for nap in candidates {
                guard let hours = nap.asleepHours, hours.isFinite, hours > 0 else { continue }
                let bounds = nap.startUnix..<nap.endUnix
                guard !credited.contains(where: { $0.overlaps(bounds) }) else { continue }
                credited.append(bounds)
                napHours += hours
            }
        }
        return scoredNightNeed(baseNeedHours: baseNeedHours, priorNights: recorded,
            wakeDate: wake, priorDayStrain: strain, priorDayNapHours: napHours,
            calendar: wakeCalendar)
    }

    static func recommendation(
        baseNeedHours: Double,
        intent: SleepIntent,
        debtHours: Double?,
        wakeMinutes: Int,
        measuredEfficiency: Double? = nil,
        scheduledWake: Date? = nil,
        dayStrain: Double? = nil,
        calendar: Calendar = .current
    ) -> SleepRecommendation {
        let debt = debtHours.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let target = sleepNeed(baseNeedHours: baseNeedHours, debtHours: debt, additionalHours: intent.extraHours, dayStrain: dayStrain)
        let need = target.totalHours
        let efficiency = measuredEfficiency.flatMap { $0 > 0 && $0 <= 1 ? $0 : nil }
        let timeInBed = need / (efficiency ?? 1)
        let wake = scheduledWake.map { CoachFormat.minutesSinceMidnight($0, calendar: calendar) }
            ?? ((wakeMinutes % 1440) + 1440) % 1440
        // An overnight plan cannot fit a time-in-bed estimate above 24 hours.
        let usableEfficiency = timeInBed <= 24 ? efficiency : nil
        let plannedHours = usableEfficiency == nil ? need : timeInBed
        let bedMinutes = Int((plannedHours * 60.0).rounded())
        let bedtime = scheduledWake.map { date in
            let start = date.addingTimeInterval(-Double(bedMinutes * 60))
            return CoachFormat.minutesSinceMidnight(start, calendar: calendar)
        } ?? ((wake - bedMinutes) % 1440 + 1440) % 1440
        return SleepRecommendation(
            baselineHours: target.baselineHours,
            appliedDebtHours: target.appliedDebtHours,
            additionalHours: target.additionalHours,
            measuredEfficiency: usableEfficiency,
            needHours: need,
            timeInBedHours: plannedHours,
            bedtimeMinutes: bedtime,
            wakeMinutes: wake,
            debtHours: debt
        )
    }

    /// Live nightly recommendation matching AppStore inputs, incorporating
    /// qualified current physiological-day strain and non-duplicated daytime naps
    /// without altering baseline debt windows or protected sleep scoring.
    static func livePlan(
        baseNeedHours: Double,
        intent: SleepIntent,
        days: [DayMetrics],
        sessions: [SleepSession],
        imported: [String: WhoopImportedDay] = [:],
        corrections: [String: [Int]] = [:],
        liveDayStrain: Double? = nil,
        liveDayStrainDateKey: String = "",
        wakeMinutes: Int,
        scheduledWake: Date? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> SleepRecommendation {
        let todayKey = JournalStore.dayKey(for: now, calendar: calendar)
        let recordedStrain = days.first { $0.dateKey == todayKey }?.strain
        let dayStrain = MetricTimeline.localStrain(
            recorded: recordedStrain,
            live: liveDayStrain,
            liveDateKey: liveDayStrainDateKey,
            dateKey: todayKey
        )
        let recorded = recordedNights(
            days: days, sessions: sessions, imported: imported,
            baselineHours: baseNeedHours, corrections: corrections, calendar: calendar
        )
        let recent = recentNights(recorded, ending: now, calendar: calendar)
        let rawDebt = sleepDebt(nights: recent)

        // When today already appears in `recordedNights`, `DayMetrics.sleepHours`
        // already includes completed naps for that day. Only credit a complete,
        // non-overlapping nap ending today at or before `now` when today is unrepresented.
        var credited: [Range<Int>] = []
        var napHours = 0.0
        if !recent.contains(where: { $0.dateKey == todayKey }) {
            let nowUnix = Int(now.timeIntervalSince1970)
            let existingBounds: [Range<Int>] = days.compactMap { day in
                guard let start = day.sleepStartUnix, let end = day.sleepEndUnix,
                      start > 0, end >= start, end < Int.max else { return nil }
                return start..<(end + 1)
            }
            let candidates = sessions.filter {
                $0.classification == .nap && $0.isComplete &&
                $0.endUnix > $0.startUnix && $0.endUnix <= nowUnix &&
                matchesSavedCorrection(start: $0.startUnix, end: $0.endUnix - 1, corrections: corrections) &&
                JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)),
                                    calendar: calendar) == todayKey
            }.sorted { ($0.asleepHours ?? 0) > ($1.asleepHours ?? 0) }
            for nap in candidates {
                guard let hours = nap.asleepHours, hours.isFinite, hours > 0 else { continue }
                let bounds = nap.startUnix..<nap.endUnix
                guard !existingBounds.contains(where: { $0.overlaps(bounds) }),
                      !credited.contains(where: { $0.overlaps(bounds) }) else { continue }
                credited.append(bounds)
                napHours += hours
            }
        }
        let napCredit = min(3.0, napHours)
        let adjustedDebt = rawDebt.map { max(0.0, $0 - napCredit) }

        return recommendation(
            baseNeedHours: baseNeedHours,
            intent: intent,
            debtHours: adjustedDebt,
            wakeMinutes: wakeMinutes,
            measuredEfficiency: efficiency(nights: recent),
            scheduledWake: scheduledWake,
            dayStrain: dayStrain,
            calendar: calendar
        )
    }
}

// MARK: - Formatting helpers

enum CoachFormat {
    static func minutesSinceMidnight(_ date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// Minutes since midnight → "HH:mm", wrapped.
    static func clock(_ minutes: Int) -> String {
        let m = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    static func localClock(_ minutes: Int) -> String {
        let wrapped = ((minutes % 1440) + 1440) % 1440
        let utc = TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = utc
        formatter.timeStyle = .short
        return formatter.string(from: Date(timeIntervalSince1970: Double(wrapped * 60)))
    }

    /// Hours → "h:mm" (rounded to the minute).
    static func duration(_ hours: Double) -> String {
        let m = Int((hours * 60.0).rounded())
        return String(format: "%d:%02d", m / 60, m % 60)
    }
}