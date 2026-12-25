import Foundation
import UserNotifications

/// Individual day wake alarm schedule entry (Sunday = 1 ... Saturday = 7).
public struct DayAlarmSchedule: Codable, Equatable, Identifiable {
    public var id: Int { weekday }
    public let weekday: Int // 1 = Sunday, 2 = Monday, ... 7 = Saturday
    public var isEnabled: Bool
    public var wakeMinutes: Int // Minutes from midnight (0..<1440)

    public init(weekday: Int, isEnabled: Bool, wakeMinutes: Int) {
        self.weekday = weekday
        self.isEnabled = isEnabled
        self.wakeMinutes = min(max(wakeMinutes, 0), 1439)
    }

    public var weekdayName: String {
        switch weekday {
        case 1: return "Sunday"
        case 2: return "Monday"
        case 3: return "Tuesday"
        case 4: return "Wednesday"
        case 5: return "Thursday"
        case 6: return "Friday"
        case 7: return "Saturday"
        default: return "Day \(weekday)"
        }
    }

    public var weekdayShort: String {
        switch weekday {
        case 1: return "Sun"
        case 2: return "Mon"
        case 3: return "Tue"
        case 4: return "Wed"
        case 5: return "Thu"
        case 6: return "Fri"
        case 7: return "Sat"
        default: return "\(weekday)"
        }
    }
}

/// Daily phone notification plus persisted desired next band wake time.
/// BandLink independently programs the next occurrence on the strap.
///
/// Enhanced with WHOOP 5.80.2 and OpenStrap-verified 7-day weekly scheduling
/// and band-latching confirmation tracking.
public enum WakeAlarm {
    public static let identifier = "strap.wake.alarm"
    private static let enabledKey = "strap.wake.alarm.enabled.v1"
    private static let minutesKey = "strap.wake.alarm.minutes.v1"
    private static let scheduleKey = "strap.wake.alarm.schedule.v1"
    private static let bandConfirmedEpochKey = "strap.wake.alarm.bandConfirmedEpoch.v1"
    private static let bandConfirmedDeviceKey = "strap.wake.alarm.bandConfirmedDevice.v1"
    private static let bandConfirmedGenerationKey = "strap.wake.alarm.bandConfirmedGen.v1"

    public struct BandConfirmationBinding: Equatable {
        public let deviceID: String
        public let generation: UInt64
        public let epoch: Int?
    }

    /// Master alarm toggle.
    public static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if !newValue {
                bandConfirmedEpoch = nil
            }
            rescheduleNotifications()
        }
    }

    public static var hasPreference: Bool {
        UserDefaults.standard.object(forKey: enabledKey) != nil || oneTimeAlarmDate != nil
    }

    /// Preserve the pre-haptics wake time when upgrading an existing install.
    public static func restoreWakeTimeIfNeeded(_ minutes: Int, defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: minutesKey) == nil, (0..<1440).contains(minutes) else { return }
        defaults.set(minutes, forKey: minutesKey)
    }

    /// Primary / default target wake minutes from midnight (0..<1440).
    public static var wakeMinutes: Int {
        get { UserDefaults.standard.object(forKey: minutesKey) as? Int ?? 7 * 60 }
        set {
            guard (0..<1440).contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: minutesKey)
            rescheduleNotifications()
        }
    }

    /// The exact Unix timestamp acknowledged by the physical WHOOP band.
    public static var bandConfirmedEpoch: Int? {
        get {
            let val = UserDefaults.standard.integer(forKey: bandConfirmedEpochKey)
            return val > 0 ? val : nil
        }
        set {
            if let val = newValue {
                UserDefaults.standard.set(val, forKey: bandConfirmedEpochKey)
            } else {
                UserDefaults.standard.removeObject(forKey: bandConfirmedEpochKey)
                UserDefaults.standard.removeObject(forKey: bandConfirmedDeviceKey)
                UserDefaults.standard.removeObject(forKey: bandConfirmedGenerationKey)
            }
        }
    }

    public static var bandConfirmedDeviceID: String? {
        UserDefaults.standard.string(forKey: bandConfirmedDeviceKey)
    }

    public static var bandConfirmedGeneration: UInt64 {
        let val = UserDefaults.standard.integer(forKey: bandConfirmedGenerationKey)
        return val > 0 ? UInt64(val) : 0
    }

    public static func confirmBandAlarm(deviceID: String?, generation: UInt64, epoch: Int?) {
        if let epoch, let deviceID, !deviceID.isEmpty {
            UserDefaults.standard.set(epoch, forKey: bandConfirmedEpochKey)
            UserDefaults.standard.set(deviceID, forKey: bandConfirmedDeviceKey)
            UserDefaults.standard.set(Int(truncatingIfNeeded: generation), forKey: bandConfirmedGenerationKey)
        } else {
            bandConfirmedEpoch = nil
        }
    }

    public static func clearBandConfirmationIfDeviceChanged(currentDeviceID: String?) {
        guard let confirmedDevice = bandConfirmedDeviceID,
              let currentDeviceID, !currentDeviceID.isEmpty,
              confirmedDevice != currentDeviceID else { return }
        bandConfirmedEpoch = nil
    }

    /// Whether the currently scheduled next wake alarm has been physically acknowledged by the band.
    public static func isBandConfirmed(for nextWake: Date?) -> Bool {
        guard let nextWake, let confirmed = bandConfirmedEpoch else { return false }
        let nextEpoch = Int(nextWake.timeIntervalSince1970)
        // Allow up to 60 seconds tolerance for subsecond/RTC drift
        return abs(confirmed - nextEpoch) <= 60
    }

    /// Whether the immediate upcoming alarm is confirmed on the band.
    public static var isNextWakeConfirmed: Bool {
        guard let next = nextWakeDate() else { return false }
        return isBandConfirmed(for: next)
    }

    /// Default 7-day schedule using current wakeMinutes.
    public static var defaultSchedule: [DayAlarmSchedule] {
        let mins = wakeMinutes
        return (1...7).map { DayAlarmSchedule(weekday: $0, isEnabled: true, wakeMinutes: mins) }
    }

    /// Persisted 7-day schedule (Sunday=1 through Saturday=7).
    public static var schedule: [DayAlarmSchedule] {
        get {
            guard let data = UserDefaults.standard.data(forKey: scheduleKey),
                  let decoded = try? JSONDecoder().decode([DayAlarmSchedule].self, from: data),
                  decoded.count == 7 else {
                return defaultSchedule
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: scheduleKey)
            }
            rescheduleNotifications()
        }
    }

    /// Update a specific weekday's schedule.
    public static func updateSchedule(weekday: Int, isEnabled: Bool, wakeMinutes: Int) {
        var current = schedule
        if let idx = current.firstIndex(where: { $0.weekday == weekday }) {
            current[idx].isEnabled = isEnabled
            current[idx].wakeMinutes = min(max(wakeMinutes, 0), 1439)
            schedule = current
        }
    }

    /// Calculates the next upcoming scheduled wake Date after `now`.
    public static func nextWakeDate(after now: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard isEnabled else { return nil }
        let currentSchedule = schedule

        var earliest: Date? = nil
        for dayOffset in 0...7 {
            guard let checkDate = calendar.date(byAdding: .day, value: dayOffset, to: now) else { continue }
            let weekday = calendar.component(.weekday, from: checkDate)
            guard let entry = currentSchedule.first(where: { $0.weekday == weekday }), entry.isEnabled else { continue }

            var components = calendar.dateComponents([.year, .month, .day], from: checkDate)
            components.hour = (entry.wakeMinutes / 60) % 24
            components.minute = entry.wakeMinutes % 60
            components.second = 0

            guard let candidate = calendar.date(from: components), candidate > now else { continue }

            if earliest == nil || candidate < earliest! {
                earliest = candidate
            }
        }
        return earliest
    }

    /// Persist choice and (re)schedule or cancel the daily notification.
    public static func setEnabled(_ on: Bool, wakeMinutes: Int) {
        guard (0..<1440).contains(wakeMinutes) else { return }
        UserDefaults.standard.set(wakeMinutes, forKey: minutesKey)
        isEnabled = on
    }

    /// Re-evaluates and schedules local notifications across weekly weekdays,
    /// one-time alarm overrides, Bedtime Guard, and habit reminders independently
    /// of whether weekly alarms are enabled.
    public static func rescheduleNotifications() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier, "\(identifier).bedtimeGuard"])
        for i in 1...7 {
            center.removePendingNotificationRequests(withIdentifiers: ["\(identifier).day\(i)"])
        }

        let hasWeekly = isEnabled && schedule.contains(where: \.isEnabled)
        let hasOneTime = oneTimeAlarmDate != nil
        let hasBedtimeGuard = SleepQuickModeStore.bedtimeGuardEnabled && SleepQuickModeStore.bedtimeGuardMinutes != nil
        let hasReminders = !HabitReminderStore.budgetedReminders(HabitReminderStore.load()).isEmpty

        scheduleOneTimeIfNeeded(center: center)
        HabitReminderStore.rescheduleAll(center: center)

        guard hasWeekly || hasOneTime || hasBedtimeGuard || hasReminders else { return }

        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }

            if isEnabled {
                let currentSchedule = schedule
                for entry in currentSchedule where entry.isEnabled {
                    var when = DateComponents()
                    when.weekday = entry.weekday
                    when.hour = (entry.wakeMinutes / 60) % 24
                    when.minute = entry.wakeMinutes % 60

                    let content = UNMutableNotificationContent()
                    content.title = "Time to wake"
                    content.body = "Your sleep coach target wake time — get up and start the day."
                    content.sound = .default

                    let trigger = UNCalendarNotificationTrigger(dateMatching: when, repeats: true)
                    let reqId = "\(identifier).day\(entry.weekday)"
                    center.add(UNNotificationRequest(identifier: reqId, content: content, trigger: trigger))
                }
            }
            if SleepQuickModeStore.bedtimeGuardEnabled,
               let bedtimeMins = SleepQuickModeStore.bedtimeGuardMinutes {
                let targetMins = (bedtimeMins - 30 + 1440) % 1440
                var comps = DateComponents()
                comps.hour = targetMins / 60
                comps.minute = targetMins % 60
                let content = UNMutableNotificationContent()
                content.title = "Bedtime Guard"
                content.body = "30 minutes to your target Sleep Coach bedtime — begin winding down."
                content.sound = .default
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
                center.add(UNNotificationRequest(identifier: "\(identifier).bedtimeGuard", content: content, trigger: trigger))
            }
        }
    }

    // MARK: - One-Time Alarm (OpenStrap/edge#1166)

    private static let oneTimeUnixKey = "strap.wake.alarm.oneTimeUnix.v1"

    public static func oneTimeAlarmDate(after now: Date = Date(), defaults: UserDefaults = .standard) -> Date? {
        let unix = defaults.integer(forKey: oneTimeUnixKey)
        guard unix > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(unix))
        if date <= now {
            defaults.removeObject(forKey: oneTimeUnixKey)
            return nil
        }
        return date
    }

    public static var oneTimeAlarmDate: Date? {
        oneTimeAlarmDate(after: Date(), defaults: .standard)
    }

    public static func setOneTimeAlarm(_ date: Date?, now: Date = Date(), defaults: UserDefaults = .standard) {
        if let date, date > now {
            defaults.set(Int(date.timeIntervalSince1970.rounded()), forKey: oneTimeUnixKey)
        } else {
            defaults.removeObject(forKey: oneTimeUnixKey)
        }
        if defaults === UserDefaults.standard {
            bandConfirmedEpoch = nil
            rescheduleNotifications()
        }
    }

    public static func nextEffectiveWakeDate(
        after now: Date = Date(),
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> Date? {
        let weekly = defaults === UserDefaults.standard ? nextWakeDate(after: now, calendar: calendar) : nil
        if let oneTime = oneTimeAlarmDate(after: now, defaults: defaults), oneTime > now {
            if let weekly { return min(weekly, oneTime) }
            return oneTime
        }
        return weekly
    }

    /// Pure deterministic physical-band sync planner used by `BandLink.syncWakeAlarm`
    /// so weekly + one-time arming, expiry, replacement, reconnect, and cancellation
    /// are unit-testable independently of CoreBluetooth.
    public struct BandSyncPlan: Equatable {
        public let isArmed: Bool
        public let targetDate: Date?
        public let targetEpoch: Int?
        public let shouldSendCommand: Bool
    }

    public static func bandSyncPlan(
        weeklyEnabled: Bool,
        weeklyNextDate: Date?,
        oneTimeDate: Date?,
        syncedEpoch: Int?,
        alarmWasDisabled: Bool,
        bandConfirmedEpoch: Int?,
        force: Bool,
        now: Date = Date()
    ) -> BandSyncPlan {
        let validWeekly = weeklyEnabled ? weeklyNextDate.flatMap { $0 > now ? $0 : nil } : nil
        let validOneTime = oneTimeDate.flatMap { $0 > now ? $0 : nil }
        let target: Date?
        if let validWeekly, let validOneTime {
            target = min(validWeekly, validOneTime)
        } else {
            target = validOneTime ?? validWeekly
        }
        let armed = target != nil
        let targetEpoch = target.map { Int($0.timeIntervalSince1970) }
        if !force {
            if armed, let targetEpoch, let syncedEpoch,
               abs(syncedEpoch - targetEpoch) <= 60,
               let confirmed = bandConfirmedEpoch,
               abs(confirmed - targetEpoch) <= 60 {
                return BandSyncPlan(isArmed: true, targetDate: target, targetEpoch: targetEpoch, shouldSendCommand: false)
            }
            if !armed && alarmWasDisabled {
                return BandSyncPlan(isArmed: false, targetDate: nil, targetEpoch: nil, shouldSendCommand: false)
            }
        }
        return BandSyncPlan(isArmed: armed, targetDate: target, targetEpoch: targetEpoch, shouldSendCommand: true)
    }

    private static func scheduleOneTimeIfNeeded(center: UNUserNotificationCenter) {
        let reqId = "\(identifier).oneTime"
        center.removePendingNotificationRequests(withIdentifiers: [reqId])
        guard let oneTime = oneTimeAlarmDate else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: oneTime)
            let content = UNMutableNotificationContent()
            content.title = "One-time wake alarm"
            content.body = "Your scheduled one-time alarm is ringing."
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: reqId, content: content, trigger: trigger))
        }
    }
}

// MARK: - Live Sleep Policy & Sleep Coach Quick Modes (Phase 13, OpenStrap live_sleep_policy.dart)

public enum LiveSleepVerdict: Equatable {
    case ok
    case tooShort
    case tooLong
}

public struct LiveSleepResolution: Equatable {
    public let verdict: LiveSleepVerdict
    public let startUnix: Int
    public let wakeUnix: Int
    public let dayKey: String
}

public enum LiveSleepPolicy {
    public static let minSeconds = 10 * 60
    public static let maxSeconds = 16 * 3600

    public static func resolve(startUnix: Int, wakeUnix: Int, calendar: Calendar = .current) -> LiveSleepResolution {
        let span = wakeUnix - startUnix
        let verdict: LiveSleepVerdict
        if span < minSeconds {
            verdict = .tooShort
        } else if span > maxSeconds {
            verdict = .tooLong
        } else {
            verdict = .ok
        }
        let dayKey = JournalStore.dayKey(
            for: Date(timeIntervalSince1970: TimeInterval(wakeUnix)),
            calendar: calendar
        )
        return LiveSleepResolution(verdict: verdict, startUnix: startUnix, wakeUnix: wakeUnix, dayKey: dayKey)
    }
}

public enum SleepQuickModeStore {
    private static let goingToBedUnixKey = "strap.sleep.goingToBedUnix.v1"
    private static let stayAwakeUntilUnixKey = "strap.sleep.stayAwakeUntilUnix.v1"
    private static let bedtimeGuardKey = "strap.sleep.bedtimeGuardEnabled.v1"
    private static let bedtimeGuardMinutesKey = "strap.sleep.bedtimeGuardMinutes.v1"

    public static func markGoingToBed(at date: Date = Date(), defaults: UserDefaults = .standard) {
        defaults.set(Int(date.timeIntervalSince1970), forKey: goingToBedUnixKey)
        defaults.removeObject(forKey: stayAwakeUntilUnixKey)
    }

    public static func goingToBedDate(defaults: UserDefaults = .standard) -> Date? {
        let unix = defaults.integer(forKey: goingToBedUnixKey)
        return unix > 0 ? Date(timeIntervalSince1970: TimeInterval(unix)) : nil
    }

    public static func markAwake(at date: Date = Date(), defaults: UserDefaults = .standard) -> LiveSleepResolution? {
        defer { defaults.removeObject(forKey: goingToBedUnixKey) }
        guard let start = goingToBedDate(defaults: defaults) else { return nil }
        return LiveSleepPolicy.resolve(startUnix: Int(start.timeIntervalSince1970), wakeUnix: Int(date.timeIntervalSince1970))
    }

    public static func setStayAwake(minutes: Int = 120, now: Date = Date(), defaults: UserDefaults = .standard) {
        let until = Int(now.timeIntervalSince1970) + max(15, minutes) * 60
        defaults.set(until, forKey: stayAwakeUntilUnixKey)
    }

    public static func isStayAwakeActive(at now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: stayAwakeUntilUnixKey) > Int(now.timeIntervalSince1970)
    }

    public static func clearStayAwake(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: stayAwakeUntilUnixKey)
    }

    public static var bedtimeGuardMinutes: Int? {
        get {
            let obj = UserDefaults.standard.object(forKey: bedtimeGuardMinutesKey) as? Int
            return obj.flatMap { (0..<1440).contains($0) ? $0 : nil }
        }
        set {
            if let newValue, (0..<1440).contains(newValue) {
                UserDefaults.standard.set(newValue, forKey: bedtimeGuardMinutesKey)
            } else {
                UserDefaults.standard.removeObject(forKey: bedtimeGuardMinutesKey)
            }
            WakeAlarm.rescheduleNotifications()
        }
    }

    public static var bedtimeGuardEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: bedtimeGuardKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: bedtimeGuardKey)
            WakeAlarm.rescheduleNotifications()
        }
    }

    /// Evaluates whether active automatic sleep confirmation alerts should be held
    /// because the user explicitly marked Stay Awake, without altering retrospective
    /// Sleep V1 historical staging or manual boundary edits.
    public static func shouldHoldAutomaticWakePrompt(at now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        isStayAwakeActive(at: now, defaults: defaults)
    }
}

// MARK: - Habit & Medication Reminders (Phase 16, OpenStrap/edge#1166 iOS 64-limit aware)

public struct HabitMedicationReminder: Codable, Equatable, Identifiable {
    public let id: String
    public var title: String
    public var category: Category
    public var hour: Int
    public var minute: Int
    public var isEnabled: Bool

    public enum Category: String, Codable, CaseIterable {
        case habit
        case medication
    }

    public init(id: String = UUID().uuidString, title: String, category: Category, hour: Int, minute: Int, isEnabled: Bool = true) {
        self.id = id
        self.title = title
        self.category = category
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
        self.isEnabled = isEnabled
    }
}

public enum HabitReminderStore {
    private static let key = "strap.reminders.habitMedication.v1"
    private static let prefix = "strap.habit.reminder."
    /// Leave room below iOS's 64-notification ceiling for weekly + one-time alarms (PR #1166).
    public static let maxScheduledReminders = 40

    public static func load(defaults: UserDefaults = .standard) -> [HabitMedicationReminder] {
        guard let data = defaults.data(forKey: key),
              let items = try? JSONDecoder().decode([HabitMedicationReminder].self, from: data) else {
            return []
        }
        return items
    }

    public static func save(_ reminders: [HabitMedicationReminder], defaults: UserDefaults = .standard) {
        let capped = Array(reminders.prefix(maxScheduledReminders))
        if let data = try? JSONEncoder().encode(capped) {
            defaults.set(data, forKey: key)
        }
        rescheduleAll(center: UNUserNotificationCenter.current(), defaults: defaults)
    }

    public static func budgetedReminders(_ reminders: [HabitMedicationReminder]) -> [HabitMedicationReminder] {
        Array(reminders.filter { $0.isEnabled && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(maxScheduledReminders))
    }

    public static func rescheduleAll(center: UNUserNotificationCenter = .current(), defaults: UserDefaults = .standard) {
        center.getPendingNotificationRequests { requests in
            let oldIDs = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            if !oldIDs.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: oldIDs)
            }
            let enabled = budgetedReminders(load(defaults: defaults))
            guard !enabled.isEmpty else { return }
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                guard granted else { return }
                for item in enabled {
                    var comps = DateComponents()
                    comps.hour = item.hour
                    comps.minute = item.minute
                    let content = UNMutableNotificationContent()
                    content.title = item.category == .medication ? "Medication Reminder" : "Habit Reminder"
                    content.body = item.title
                    content.sound = .default
                    let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
                    center.add(UNNotificationRequest(identifier: prefix + item.id, content: content, trigger: trigger))
                }
            }
        }
    }
}
