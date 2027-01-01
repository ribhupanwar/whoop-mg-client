import Foundation

/// A deterministic, local-only presentation of already-qualified STRAP data.
/// This is not a scoring engine, training prescription or chat context builder.
/// Nothing in this model writes history, calculates physiology or uses a network.
enum DailyCoach {
    struct Source: Equatable {
        let deviceID: String?
        let archiveRevision: Int
        let sleepGeneration: Int
    }

    /// The adapter supplies existing runtime publication/association proof.
    /// The shared historical store has no per-row band identity; even a current
    /// authenticated publication cannot authenticate the origin of older rows.
    /// A publication may supply descriptive archive estimates, never sensor-
    /// driven training advice. No raw-ownership proof is available here.
    struct ArchiveEvidence {
        let runtimeReceiptCurrent: Bool
        let verifiedAssociationID: String?
        let current: Source
        let published: Source?
        let publishedDay: String?
        let syncedAt: Date?
        let publishedSyncAt: Date?
        let archivedThroughUnix: Int?
        let pending: Bool
    }

    struct NightEvidence {
        let session: SleepSession?
        let publicationReady: Bool
        let vitals: DailyMetricPresentation?
        let latest: LatestNightDisplay?
    }

    /// Future optional adapter: only totals from the existing local food diary
    /// after user confirmation. Never food-photo predictions or inferred intake.
    struct NutritionTotal: Equatable {
        let known: Double?
        let knownEntries: Int
    }

    struct NutritionEvidence: Equatable {
        let dateKey: String
        let observedAt: Date
        let entries: Int
        let energyKcal: NutritionTotal
        let proteinGrams: NutritionTotal
    }

    enum NutritionInput: Equatable {
        case notConnected
        case unavailable
        case userConfirmedDiary(NutritionEvidence)
    }

    struct Item: Equatable, Identifiable {
        enum Topic: String { case sleep, recovery, activity, journal, nutrition }
        let topic: Topic
        let source: String
        let detail: String
        var id: Topic { topic }
    }

    struct Brief: Equatable {
        let headline: String
        let items: [Item]
        let isPreview: Bool
        var savedArchiveWindow: String? = nil
    }

    static let preview = Brief(headline: "Design preview — no personal daily guidance.",
                               items: [], isPreview: true)

    static func validUnix(_ unix: Int) -> Bool { unix > 0 && unix <= Int(UInt32.max) }
    static func isValidDate(_ date: Date) -> Bool {
        let seconds = date.timeIntervalSince1970
        return seconds.isFinite && seconds > 0 && seconds <= Double(UInt32.max)
    }

    static func validActivity(_ activity: ActivitySession, now: Date, calendar: Calendar,
                              archivedThrough: Int?, dateKey: String) -> Bool {
        guard let archivedThrough, validUnix(archivedThrough), isValidDate(now),
              validUnix(activity.startUnix), validUnix(activity.endUnix),
              activity.startUnix <= activity.endUnix, activity.endUnix <= archivedThrough,
              Double(activity.endUnix) <= now.timeIntervalSince1970 else { return false }
        return JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(activity.startUnix)),
                                   calendar: calendar) == dateKey
    }

    /// Current, same-day, association-bound *saved* aggregate evaluation,
    /// not a live reading or per-row owner authentication. Keep the archive
    /// tail so future or unsaved rows cannot be interpreted as observed.
    static func qualifiesArchive(_ evidence: ArchiveEvidence, now: Date, calendar: Calendar) -> Bool {
        guard isValidDate(now), evidence.runtimeReceiptCurrent, !evidence.pending,
              let source = evidence.verifiedAssociationID, !source.isEmpty,
              evidence.current.deviceID == source,
              evidence.current.archiveRevision > 0,
              evidence.current == evidence.published,
              let synced = evidence.syncedAt, let published = evidence.publishedSyncAt,
              isValidDate(synced), synced == published, synced <= now,
              let tail = evidence.archivedThroughUnix, validUnix(tail),
              Double(tail) <= synced.timeIntervalSince1970 else { return false }
        let today = JournalStore.dayKey(for: now, calendar: calendar)
        return evidence.publishedDay == today
            && JournalStore.dayKey(for: synced, calendar: calendar) == today
            && JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(tail)), calendar: calendar) == today
    }

    private struct DescriptiveNight {
        let hours: Double
        let score: Double?
        let userEdited: Bool
        let recordedZoneKnown: Bool
    }

    private static func descriptiveNight(_ night: NightEvidence, archive: ArchiveEvidence,
                                       today: String, now: Date, calendar: Calendar) -> DescriptiveNight? {
        guard night.publicationReady, let session = night.session,
              session.version == SleepSession.algorithmVersion, validUnix(session.startUnix),
              validUnix(session.sourceStartUnix),
              session.endUnix > session.startUnix, session.endUnix <= Int(UInt32.max) + 1,
              session.endUnix - session.startUnix <= 86_400,
              let tail = archive.archivedThroughUnix, session.endUnix - 1 <= tail,
              Double(session.endUnix - 1) <= now.timeIntervalSince1970,
              session.classification(in: calendar) == .overnight,
              [session.staging.deepMinutes, session.staging.lightMinutes,
               session.staging.remMinutes, session.staging.wakeMinutes].allSatisfy({ $0.isFinite && $0 >= 0 }),
              let hours = session.asleepHours, hours.isFinite, hours >= 0, hours <= session.timeInBedHours,
              let vitals = night.vitals, !vitals.pending, vitals.dateKey == today,
              vitals.archiveRevision == archive.current.archiveRevision,
              vitals.sleepSessionID == session.lifecycleID,
              let latest = night.latest, !latest.pending, latest.dateKey == today,
              let day = vitals.day, day == latest.day,
              day.state == "sleep", day.dateKey == today,
              day.sleepStartUnix == session.startUnix, day.sleepEndUnix == session.endUnix - 1,
              day.sleepDurationReliable == true, day.sleepHours.isFinite, day.sleepHours >= 0,
              day.sleepHours >= hours || hours - day.sleepHours <= 4 * max(hours.ulp, day.sleepHours.ulp) else { return nil }
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        var recorded = calendar
        if let identifier = session.timezoneIdentifier {
            guard let zone = TimeZone(identifier: identifier) else { return nil }
            recorded.timeZone = zone
        }
        guard vitals.measuredAt == wake,
              JournalStore.dayKey(for: wake, calendar: calendar) == today,
              JournalStore.dayKey(for: wake, calendar: recorded) == today else { return nil }
        // Use the existing qualified reading and tier; never estimate a new
        // Recovery score from an incomplete day or a comparison import.
        let score = hours > 0 && vitals.hrv != nil && vitals.rhr != nil ? latest.value(.recovery) : nil
        return DescriptiveNight(hours: hours, score: score,
                                userEdited: session.isEdited, recordedZoneKnown: session.timezoneIdentifier != nil)
    }

    /// Count the union of overlapping recorded intervals, not multiple
    /// classifier labels or combined manual/detected workout durations.
    static func observedIntervals(_ activities: [ActivitySession], now: Date, calendar: Calendar,
                                  archivedThrough: Int?, dateKey: String) -> Int {
        let ordered = activities.filter {
            validActivity($0, now: now, calendar: calendar, archivedThrough: archivedThrough, dateKey: dateKey)
        }.sorted { lhs, rhs in
            lhs.startUnix == rhs.startUnix ? lhs.endUnix < rhs.endUnix : lhs.startUnix < rhs.startUnix
        }
        var count = 0
        var end = 0
        for activity in ordered {
            if activity.startUnix > end { count += 1 }
            end = max(end, activity.endUnix)
        }
        return count
    }

    static func build(now: Date, calendar: Calendar, archive: ArchiveEvidence, night: NightEvidence,
                      activity: [ActivitySession], manual: [ManualActivity], journal: JournalEntry?,
                      sleepGoalHours: Double, nutrition: NutritionInput) -> Brief {
        guard isValidDate(now) else {
            return Brief(headline: "Today's data cannot be dated reliably.",
                         items: [Item(topic: .sleep, source: "Local date unavailable",
                                      detail: "Check the device date before using daily guidance.")], isPreview: false)
        }
        let today = JournalStore.dayKey(for: now, calendar: calendar)
        let current = qualifiesArchive(archive, now: now, calendar: calendar)
        let savedWindow: String? = current ? archive.archivedThroughUnix.map {
            let observed = Date(timeIntervalSince1970: Double($0))
            let local = CoachFormat.clock(CoachFormat.minutesSinceMidnight(observed, calendar: calendar))
            return "Saved archive through \(local) today (local time); not live. Raw band origin is not verified."
        } : nil
        let overnight = current ? descriptiveNight(night, archive: archive, today: today, now: now, calendar: calendar) : nil
        let discomfort = journal?.dateKey == today &&
            (journal?.answer(.illnessFeel) == true || journal?.soreness == .moderate || journal?.soreness == .high)
        let sleep: Item
        let origin = "The shared archive does not prove which band recorded each row."
        func nightSource(_ value: DescriptiveNight, metric: String) -> String {
            let kind = value.userEdited ? "User-edited sleep window" : "Saved STRAP archive"
            let zone = value.recordedZoneKnown ? "recorded zone matched" : "recorded zone unknown"
            return "\(kind) · \(metric) estimate · \(zone)"
        }
        if let overnight {
            let duration = CoachFormat.duration(overnight.hours)
            let hasGoal = sleepGoalHours.isFinite && (5...12).contains(sleepGoalHours)
            let goalComparison = hasGoal && overnight.recordedZoneKnown && overnight.hours < sleepGoalHours
                ? ", below your saved \(CoachFormat.duration(sleepGoalHours)) goal" : ""
            let zone = overnight.recordedZoneKnown ? "" : " Wake date uses the current local calendar, not a verified recorded zone."
            sleep = .init(topic: .sleep, source: nightSource(overnight, metric: "sleep duration"),
                          detail: "Estimated sleep \(duration)\(goalComparison). \(origin)\(zone)")
        } else {
            sleep = .init(topic: .sleep, source: "Current night unavailable",
                          detail: "No complete, current archive night is ready to describe. Wait for sync and analysis; older sleep is not used.")
        }

        // The current canonical publication is an owner-unscoped aggregate.
        // There is no per-row authoritative device identity in history_sample,
        // so neither a high nor a low score can change training advice. Only
        // the independently dated, explicit self-report below personalizes it.
        var headline = "Today's STRAP data is unavailable. Choose activity according to how you feel."
        if current {
            headline = "Review today's saved STRAP estimates (band origin unverified). Choose activity according to how you feel."
        }
        var recovery = Item(topic: .recovery, source: "Current Recovery unavailable",
                            detail: "No current qualified archive Recovery score. No sensor-driven activity recommendation.")
        if let overnight, let score = overnight.score {
            let level = RecoveryResult(score: score, reason: nil, hrvComponent: nil,
                                       rhrComponent: nil, sleepComponent: nil).level
            let context: String
            switch level {
            case .highRecovery: context = "Higher Recovery"
            case .mediumRecovery: context = "Middle Recovery"
            case .lowRecovery: context = "Lower Recovery"
            case .calibrating, .deadEnd: context = "Recovery unavailable"
            }
            let zone = overnight.recordedZoneKnown ? "" : " Wake date uses an unverified local-calendar fallback."
            recovery = .init(topic: .recovery, source: nightSource(overnight, metric: "Recovery"),
                             detail: "\(context). \(origin)\(zone) No sensor-driven activity recommendation.\(discomfort ? " Your journal takes priority." : "")")
        }
        if discomfort { headline = "Your journal suggests taking it easy today." }

        let intervals = current ? observedIntervals(activity, now: now, calendar: calendar,
                                                     archivedThrough: archive.archivedThroughUnix, dateKey: today) : nil
        let entries = Set(manual.filter { $0.dateKey == today && ($0.minutes > 0 || !$0.sets.isEmpty) }.map(\.id)).count
        var activityText: String
        if let intervals, intervals > 0 {
            activityText = "\(intervals) saved archive-detected activity interval\(intervals == 1 ? "" : "s") today (overlapping intervals counted once). \(origin)"
        } else if current {
            activityText = "No qualifying activity intervals in the saved archive. This does not mean no activity. \(origin)"
        } else {
            activityText = "Current archive activity estimates are unavailable."
        }
        activityText += " \(entries) manual entr\(entries == 1 ? "y" : "ies") logged today; these sources may overlap."
        if entries > 0 { activityText += " Review your self-reported activity before planning another session." }
        let activityItem = Item(topic: .activity, source: "Saved archive estimates · band origin unverified / manual log",
                                detail: activityText)

        let journalItem = Item(topic: .journal, source: "Today's self-reported journal",
                               detail: discomfort
                                   ? "You logged illness feel or moderate/high soreness. Consider rest or comfortable activity; do not use a Recovery score to override how you feel."
                                   : "No such concern was reported in today's available entries. Missing answers are not evidence that you feel well.")
        return Brief(headline: headline, items: [sleep, recovery, activityItem, journalItem,
                     nutritionItem(nutrition, today: today, now: now, calendar: calendar)], isPreview: false,
                     savedArchiveWindow: savedWindow)
    }

    private static func nutritionItem(_ input: NutritionInput, today: String, now: Date, calendar: Calendar) -> Item {
        func unavailable(_ detail: String) -> Item {
            .init(topic: .nutrition, source: "Local diary · unavailable", detail: detail)
        }
        switch input {
        case .notConnected:
            return unavailable("Food Diary is not connected to Daily Coach in this build. No calorie or protein target is inferred.")
        case .unavailable:
            return unavailable("Today's diary could not be read. Missing entries are not zero intake.")
        case .userConfirmedDiary(let value):
            func valid(_ total: NutritionTotal) -> Bool {
                guard total.knownEntries >= 0, total.knownEntries <= value.entries else { return false }
                if total.knownEntries == 0 { return total.known == nil }
                return total.known.map { $0.isFinite && $0 >= 0 } == true
            }
            guard value.entries >= 0, isValidDate(value.observedAt), value.observedAt <= now,
                  value.dateKey == today, JournalStore.dayKey(for: value.observedAt, calendar: calendar) == today,
                  valid(value.energyKcal), valid(value.proteinGrams) else {
                return unavailable("Diary day or nutrient coverage could not be verified. No intake is inferred.")
            }
            guard value.entries > 0 else {
                return unavailable("No diary entries recorded today. This does not mean zero intake.")
            }
            func text(_ total: NutritionTotal, unit: String) -> String {
                guard let known = total.known else { return "\(unit) unrecorded (0/\(value.entries) entries)" }
                let rendered = known > 0 && known < 0.01 ? "<0.01" : known.formatted(.number.precision(.fractionLength(0...2)))
                return "\(rendered) \(unit) (\(total.knownEntries)/\(value.entries) entries)"
            }
            return .init(topic: .nutrition, source: "User-confirmed local food diary · estimate",
                         detail: "Logged totals: \(text(value.energyKcal, unit: "kcal")); \(text(value.proteinGrams, unit: "g protein")). Review portions or missing nutrients. These are logged estimates, not full-day intake or targets.")
        }
    }
}
