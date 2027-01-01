import SwiftUI

/// Journal — seven yes/no self-report rows, mood, soreness and notes.
/// One entry per day in UserDefaults; saving again updates it.
/// The journal NEVER alters any score — the band sends no journal data.
struct JournalView: View {
    @EnvironmentObject private var store: AppStore
    private let initialDayKey: String?

    init(initialDayKey: String? = nil) {
        self.initialDayKey = initialDayKey
    }

    @State private var entry = JournalEntry(dateKey: "")
    @State private var saved = false
    @State private var loaded = false
    @State private var originalEntry: JournalEntry?
    @State private var loadError: JournalStore.Failure?
    @State private var saveError: JournalStore.Failure?
    @State private var comparisonMetric: JournalComparisonMetric = .sleep
    @AppStorage("strap.journal.hiddenQuestions") private var hiddenQuestions = ""
    @State private var customizingQuestions = false

    private var visibleQuestions: [JournalQuestion] {
        JournalQuestionPreferences.visible(excluding: hiddenQuestions)
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 0) {
                Text(JournalDatePresentation.title(for: entry.dateKey) ?? "Date unavailable")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("journal.date")
                if loaded {
                    questionsPanel
                    moodPanel
                    saveButton
                    if let saveError {
                        Hint(saveError.localizedDescription)
                            .accessibilityIdentifier("journal.saveError")
                    }
                    behaviorPanel
                } else if let loadError {
                    Panel {
                        Hint(loadError.localizedDescription)
                            .accessibilityIdentifier("journal.loadError")
                        if loadError != .invalidEntry {
                            Button("Retry journal read") { loadIfNeeded() }
                                .accessibilityIdentifier("journal.retryRead")
                        }
                    }
                }
                Hint("Stays on this phone and never edits recovery, strain or any other score. This is self-report: the band sends no journal data. After enough matched days, each behaviour gets a yes-days vs no-days comparison — an association, not a cause proven.")
            }
        }
        .navigationTitle("My Journal")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadIfNeeded() }
        .onChange(of: entry) { saved = false }
        .sheet(isPresented: $customizingQuestions) {
            NavigationStack {
                Form {
                    Section("Show in daily check-in") {
                        ForEach(JournalQuestion.allCases, id: \.id) { question in
                            Toggle(question.label, isOn: Binding(
                                get: { visibleQuestions.contains(question) },
                                set: { show in
                                    hiddenQuestions = JournalQuestionPreferences.setting(question, visible: show, in: hiddenQuestions)
                                }
                            ))
                        }
                        Button("Show all") { hiddenQuestions = "" }
                    }
                    Text("Hidden questions retain their saved answers and historical insights.")
                        .font(.footnote)
                }
                .navigationTitle("Customize journal")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { customizingQuestions = false } } }
            }
        }
    }

    private var behaviorPanel: some View {
        Panel {
            SectionTitle("Behavior insights")
            Picker("Compare with", selection: $comparisonMetric) {
                ForEach(JournalComparisonMetric.allCases, id: \.self) { metric in
                    Text(metric.rawValue).tag(metric)
                }
            }
            .pickerStyle(.segmented)
            let rows = JournalQuestion.allCases.compactMap { question in
                JournalBehaviorComparison.make(
                    question: question,
                    entries: Array(store.journalEntries.values),
                    days: store.band.days,
                    metric: comparisonMetric,
                    sleepNeedHours: store.settings.sleepNeedHours,
                    windowDays: JournalBehaviorComparison.defaultWindowDays,
                    asOf: Date()
                )
            }
            if rows.isEmpty {
                Hint("Needs 14 matched recorded days within the rolling 90-day window, including at least 5 explicitly answered Yes and 5 No days for a behavior. Unanswered entries and days with missing next-day outcomes are excluded.")
            } else {
                ForEach(rows, id: \.question) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.question.label).font(StrapTypography.body(13, weight: .bold))
                        Text("Yes: \(comparisonMetric.format(row.yesMean)) (n=\(row.yesCount)) · No: \(comparisonMetric.format(row.noMean)) (n=\(row.noCount)) · Δ \(comparisonMetric.formatSignedDelta(row.delta))")
                            .font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                        if row.excludedMissingOutcomeCount > 0 {
                            Text("\(row.excludedMissingOutcomeCount) logged day(s) excluded due to missing next-day \(comparisonMetric.rawValue) evidence.")
                                .font(StrapTypography.body(11)).foregroundStyle(Color.appMuted)
                        }
                    }
                    .padding(.vertical, 5)
                }
                Hint("Rolling 90-day comparison pairing explicit Yes/No logs with the next calendar day’s qualified STRAP metrics. Observational association only (sleep, stress, illness, or training load may confound); not causal and never alters scores.")
            }
        }
    }

    // MARK: Questions

    private var questionsPanel: some View {
        Panel {
            HStack {
                SectionTitle("Daily check-in")
                Spacer()
                Button("Customize") { customizingQuestions = true }
                    .font(StrapTypography.body(12, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
            }
            if visibleQuestions.isEmpty {
                Hint("No questions selected. Customize to show them again; existing answers are preserved.")
            }
            ForEach(visibleQuestions, id: \.id) { question in
                HStack {
                    Text(question.label).font(StrapTypography.body(12.5))
                    Spacer()
                    Picker(question.label, selection: Binding<Int>(
                        get: { entry.answers[question.rawValue].map { $0 ? 1 : 0 } ?? -1 },
                        set: { choice in
                            if choice == -1 { entry.answers.removeValue(forKey: question.rawValue) }
                            else { entry.setAnswer(question, choice == 1) }
                        }
                    )) {
                        Text("—").tag(-1)
                        Text("Yes").tag(1)
                        Text("No").tag(0)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 165)
                }
                .padding(.vertical, 7)
            }
            Hint("Choose Yes or No explicitly. A dash is unanswered and will not be used in insights.")
        }
    }

    private func answerBinding(_ question: JournalQuestion) -> Binding<Bool> {
        Binding(
            get: { entry.answer(question) },
            set: { entry.setAnswer(question, $0) }
        )
    }

    // MARK: Mood / soreness / notes

    private var moodPanel: some View {
        Panel {
            SectionTitle("Mood on waking")
            ChipPicker(options: Mood.allCases, label: { $0.label }, selection: $entry.mood)
                .padding(.bottom, 12)
            SectionTitle("Muscle soreness")
            ChipPicker(options: Soreness.allCases, label: { $0.label }, selection: sorenessBinding)
                .padding(.bottom, 12)
            SectionTitle("Notes")
            TextEditor(text: $entry.notes)
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appFG)
                .scrollContentBackground(.hidden)
                .frame(height: 90)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.appRaised))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
        }
    }

    private var sorenessBinding: Binding<Soreness?> {
        Binding(
            get: { Optional(entry.soreness) },
            set: { if let value = $0 { entry.soreness = value } }
        )
    }

    // MARK: Save

    private var saveButton: some View {
        Button {
            guard loaded else { return }
            saved = false
            switch store.saveJournal(entry, expecting: .unchanged(originalEntry)) {
            case .success:
                originalEntry = entry
                saveError = nil
                saved = true
            case .failure(let error):
                // Keep the unsaved draft and never present a false Saved badge.
                saveError = error
            }
        } label: {
            Text(saved ? "Saved ✓" : "SAVE JOURNAL")
                .font(StrapTypography.body(12, weight: .medium))
                .tracking(0.6)
                .foregroundStyle(Color.appBG)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.appFG))
        }
        .buttonStyle(.plain)
        .padding(.bottom, 4)
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        // An explicit historical route is authoritative; never replace it with
        // today's key, even after a midnight/zone change or a failed read.
        let selected = entry.dateKey.isEmpty ? initialDayKey : entry.dateKey
        guard let key = JournalDatePresentation.editorDayKey(selectedDayKey: selected, openedAt: Date()) else {
            loadError = .invalidEntry
            saved = false
            return
        }
        entry = JournalEntry(dateKey: key)
        switch store.refreshJournal() {
        case .success(let entries):
            originalEntry = entries[key]
            entry = originalEntry ?? JournalEntry(dateKey: key)
            loadError = nil
            loaded = true
        case .failure(let error):
            loadError = error
            saved = false
        }
    }

}

/// A draft keeps the civil day it was opened for, including after midnight.
/// Invalid persisted keys must not acquire today's date through a fallback.
enum JournalDatePresentation {
    struct DayLink: Identifiable {
        let date: Date
        let key: String
        var id: String { key }
    }

    /// The same immutable day key identifies the weekly cell and its route.
    /// Calendar-day arithmetic (not fixed elapsed seconds) crosses DST.
    static func recentDays(through date: Date, calendar: Calendar = .current) -> [DayLink] {
        let anchor = calendar.startOfDay(for: date)
        var seen: Set<String> = []
        return (0..<7).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset - 6, to: anchor) else { return nil }
            let key = JournalStore.dayKey(for: day, calendar: calendar)
            guard seen.insert(key).inserted else { return nil }
            return DayLink(date: day, key: key)
        }
    }

    /// A nil route intentionally opens today's journal. An invalid explicit
    /// route must refuse instead of silently opening or writing today's entry.
    static func editorDayKey(selectedDayKey: String?, openedAt: Date,
                             calendar: Calendar = .current) -> String? {
        let key = selectedDayKey ?? JournalStore.dayKey(for: openedAt, calendar: calendar)
        guard title(for: key, calendar: calendar) != nil else { return nil }
        return key
    }

    static func title(for dayKey: String, calendar: Calendar = .current,
                      locale: Locale = .current) -> String? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = calendar
        parser.timeZone = calendar.timeZone
        parser.dateFormat = "yyyy-MM-dd"
        parser.isLenient = false
        guard let date = parser.date(from: dayKey), parser.string(from: date) == dayKey else {
            return nil
        }

        let display = DateFormatter()
        display.locale = locale
        display.calendar = calendar
        display.timeZone = calendar.timeZone
        display.dateFormat = "EEEE d MMMM"
        return display.string(from: date)
    }
}

enum JournalComparisonMetric: String, CaseIterable {
    case recovery = "Recovery", sleep = "Sleep", hrv = "HRV", rhr = "RHR"

    func format(_ value: Double) -> String {
        switch self {
        case .recovery, .sleep: return String(format: "%.0f%%", value)
        case .hrv: return String(format: "%.1f ms", value)
        case .rhr: return String(format: "%.1f bpm", value)
        }
    }

    func formatSignedDelta(_ delta: Double) -> String {
        switch self {
        case .recovery, .sleep: return String(format: "%+.0f%%", delta)
        case .hrv: return String(format: "%+.1f ms", delta)
        case .rhr: return String(format: "%+.1f bpm", delta)
        }
    }

    func value(_ day: DayMetrics) -> Double? {
        value(day, priorDays: [], date: nil, sleepNeedHours: SleepCoach.defaultBaselineHours, calendar: .current)
    }

    func value(
        _ day: DayMetrics,
        priorDays: [DayMetrics],
        date: Date?,
        sleepNeedHours: Double = SleepCoach.defaultBaselineHours,
        calendar: Calendar = .current
    ) -> Double? {
        guard day.state == "sleep", day.sleepDurationReliable == true else { return nil }
        switch self {
        case .recovery:
            guard let date else { return nil }
            let result = DatedRecovery.evaluate(
                day: day,
                priorDays: priorDays,
                date: date,
                sleepNeedHours: sleepNeedHours,
                calendar: calendar
            ).result
            return result.score.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
        case .sleep:
            return day.sleepPerformancePct.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
        case .hrv:
            return DailyMetricPresentation.qualifiedHRV(day)
        case .rhr:
            return DailyMetricPresentation.qualifiedRHR(day)
        }
    }
}

struct JournalBehaviorComparison {
    static let defaultWindowDays = 90

    let question: JournalQuestion
    let yesMean: Double
    let noMean: Double
    let yesCount: Int
    let noCount: Int
    var excludedMissingOutcomeCount: Int = 0
    var windowDays: Int? = defaultWindowDays
    var delta: Double { yesMean - noMean }

    static func make(
        question: JournalQuestion,
        entries: [JournalEntry],
        days: [DayMetrics],
        metric: JournalComparisonMetric = .sleep,
        sleepNeedHours: Double = SleepCoach.defaultBaselineHours,
        windowDays: Int? = defaultWindowDays,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) -> Self? {
        let dated = Dictionary(grouping: days, by: \.dateKey)
        let answers = Dictionary(grouping: entries, by: \.dateKey)
        var yes: [Double] = [], no: [Double] = []
        var excludedMissingOutcome = 0
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false

        let windowEnd = calendar.startOfDay(for: asOf)
        let windowStart = windowDays.flatMap { daysCount -> Date? in
            guard daysCount > 0 else { return nil }
            return calendar.date(byAdding: .day, value: -(daysCount - 1), to: windowEnd)
        }

        for (key, group) in answers {
            guard group.count == 1, let answer = group.first?.answers[question.rawValue],
                  let date = formatter.date(from: key), formatter.string(from: date) == key else { continue }
            if let windowStart, date < windowStart { continue }
            guard let next = calendar.date(byAdding: .day, value: 1, to: date),
                  next <= windowEnd else { continue }
            guard let matches = dated[formatter.string(from: next)], matches.count == 1,
                  let day = matches.first,
                  let value = metric.value(day, priorDays: days, date: next,
                                           sleepNeedHours: sleepNeedHours, calendar: calendar) else {
                excludedMissingOutcome += 1
                continue
            }
            if answer { yes.append(value) } else { no.append(value) }
        }
        guard yes.count >= 5, no.count >= 5, yes.count + no.count >= 14 else { return nil }
        return Self(
            question: question,
            yesMean: Stats.mean(yes),
            noMean: Stats.mean(no),
            yesCount: yes.count,
            noCount: no.count,
            excludedMissingOutcomeCount: excludedMissingOutcome,
            windowDays: windowDays
        )
    }
}

/// Hiding a built-in question changes presentation only, never journal data.
enum JournalQuestionPreferences {
    static func visible(excluding raw: String) -> [JournalQuestion] {
        let hidden = Set(raw.split(separator: ",").map(String.init))
        return JournalQuestion.allCases.filter { !hidden.contains($0.rawValue) }
    }

    static func setting(_ question: JournalQuestion, visible: Bool, in raw: String) -> String {
        var hidden = Set(raw.split(separator: ",").map(String.init))
        if visible { hidden.remove(question.rawValue) } else { hidden.insert(question.rawValue) }
        return hidden.sorted().joined(separator: ",")
    }
}
