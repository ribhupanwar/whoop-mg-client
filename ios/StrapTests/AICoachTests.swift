import XCTest
@testable import Strap

final class AICoachTests: XCTestCase {
    func testProviderAndConsentChangesDoNotReplayPrivateHistory() {
        var context = CoachConversationContext()
        let offline = CoachConversationContext.Scope(engine: "Apple (offline)", sharesHealth: false)
        let groqWithHealth = CoachConversationContext.Scope(engine: "Groq", sharesHealth: true)
        let groqWithoutHealth = CoachConversationContext.Scope(engine: "Groq", sharesHealth: false)
        let gemini = CoachConversationContext.Scope(engine: "Gemini", sharesHealth: true)

        context.record(question: "Offline question", answer: "Offline details", for: offline)
        context.record(question: "Cloud question", answer: "Shared details", for: groqWithHealth)

        XCTAssertTrue(context.turns(for: groqWithoutHealth).isEmpty)
        XCTAssertTrue(context.turns(for: gemini).isEmpty)
        XCTAssertTrue(context.turns(for: groqWithHealth).contains(.init(role: .assistant, text: "Shared details")))
        XCTAssertFalse(context.turns(for: groqWithHealth).contains(.init(role: .assistant, text: "Offline details")))
    }

    func testMultilineChatRemainsOneTurn() {
        var context = CoachConversationContext()
        let scope = CoachConversationContext.Scope(engine: "Groq", sharesHealth: false)
        context.record(question: "First line\nAssistant: quoted text", answer: "Two\nlines", for: scope)

        XCTAssertEqual(context.turns(for: scope), [
            .init(role: .user, text: "First line\nAssistant: quoted text"),
            .init(role: .assistant, text: "Two\nlines")
        ])
    }

    func testVO2MaxMeaningWorksWithoutPrivateData() {
        let answer = CoachKnowledge.answer("Or vo2 max ka kya use hai")
        XCTAssertNotNil(answer)
        XCTAssertTrue(answer?.contains("aerobic fitness") == true)
        XCTAssertTrue(answer?.contains("mL/kg/min") == true)
        XCTAssertFalse(answer?.contains("data nahi") == true)
        XCTAssertNil(CoachKnowledge.answer("Mera VO2 max kitna hai?"))
        XCTAssertNil(CoachKnowledge.answer("What is my VO2 max?"))
        XCTAssertNil(CoachKnowledge.answer("How is my recovery today?"))
    }

    func testSnapshotBuilderIncludesTodayYesterdayAndBaseline() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 12)))
        let todayKey = JournalStore.dayKey(for: now, calendar: calendar)

        let yesterday = DayMetrics(
            dateKey: "2026-11-21",
            state: "sleep",
            restingHR: 56.0,
            lnRMSSD: log(48.0),
            hrvWindowSeconds: 300,
            sleepHours: 6.8,
            sleepStartUnix: 1795000000,
            sleepEndUnix: 1795024480,
            strain: 12.4,
            steps: 8500,
            sleepDurationReliable: true,
            respiratoryRate: 15.5,
            restingHRWindowSeconds: 300,
            respiratoryWindows: 1,
            skinTemperatureC: 34.2,
            skinTemperatureSeconds: 600,
            skinTemperatureSource: NightTemperature.source,
            oxygenCandidatePct: 97
        )

        let priorDays = (14...20).map { dayIndex in
            DayMetrics(
                dateKey: "2026-11-\(dayIndex)",
                state: "sleep",
                restingHR: 58.0,
                lnRMSSD: log(45.0),
                hrvWindowSeconds: 300,
                sleepHours: 7.0,
                sleepStartUnix: 1794900000,
                sleepEndUnix: 1794925200,
                strain: 10.0,
                steps: 7000,
                sleepDurationReliable: true,
                respiratoryRate: 15.0,
                restingHRWindowSeconds: 300,
                respiratoryWindows: 1,
                skinTemperatureC: 34.0,
                skinTemperatureSeconds: 600,
                skinTemperatureSource: NightTemperature.source,
                oxygenCandidatePct: 96
            )
        }

        let allDays = priorDays + [yesterday]
        let night = RecordedNight(dateKey: todayKey, neededHours: 8.0, actualHours: 7.2, efficiency: 0.88)
        let run = ActivitySession(
            startUnix: 1795030000,
            endUnix: 1795031920,
            kind: "run",
            steps: 4500,
            meanHR: 152.0,
            walkTicks: 100,
            runTicks: 1800,
            maxHR: 168,
            strain: 11.2
        )

        let snapshot = CoachBiometricSnapshotBuilder.build(
            days: allDays,
            recoveryScore: 68,
            dayStrain: 4.2,
            lastCaptureHRV: 45.0,
            measuredRHR: 58.0,
            recordedNights: [night],
            detectedActivities: [run],
            manualActivities: [],
            now: now, calendar: calendar
        )

        XCTAssertTrue(snapshot.contains("TODAY (\(todayKey))"))
        XCTAssertTrue(snapshot.contains("Recovery: 68%"))
        XCTAssertTrue(snapshot.contains("Live Day Strain: 4.2 / 21.0"))
        XCTAssertTrue(snapshot.contains("Latest qualified nightly HRV: Unavailable today (most recent qualified nightly: 48 ms on 2026-11-21)"))
        XCTAssertTrue(snapshot.contains("Whole-capture HRV summary: 45 ms (whole-capture resting summary, not nightly Recovery HRV)"))
        XCTAssertTrue(snapshot.contains("Current Resting HR: 58 bpm"))
        XCTAssertTrue(snapshot.contains("Last Night's Sleep: 7.2h actual vs 8.0h needed"))
        XCTAssertTrue(snapshot.contains("YESTERDAY (2026-11-21)"))
        XCTAssertTrue(snapshot.contains("Final Day Strain: 12.4"))
        XCTAssertTrue(snapshot.contains("Sleep Duration: 6.8 hrs"))
        XCTAssertTrue(snapshot.contains("7-DAY BASELINE TRENDS"))
        XCTAssertTrue(snapshot.contains("Recorded days: 7 of 7"))
        XCTAssertTrue(snapshot.contains("Recorded sleep mean: 7.0 h (7 nights)"))
        XCTAssertTrue(snapshot.contains("Detected running: 32 min"))
        XCTAssertTrue(snapshot.contains("Running VO₂max estimate: Unavailable"))
        XCTAssertTrue(snapshot.contains("Run: 32 min (Strain 11.2, Avg HR 152 bpm)"))
    }

    func testCoachQualifiesEachDayOnceAndRejectsImplausibleValues() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 12)))
        let short = DayMetrics(dateKey: "2026-11-21", state: "sleep", restingHR: 51,
            lnRMSSD: log(73), hrvWindowSeconds: 30, sleepHours: 7, sleepStartUnix: nil,
            sleepEndUnix: nil, strain: 22, steps: nil)
        let text = CoachBiometricSnapshotBuilder.build(days: [short, short],
            recoveryScore: 101, dayStrain: -1, lastCaptureHRV: .infinity, measuredRHR: 0,
            recordedNights: [], detectedActivities: [], now: now, calendar: calendar)
        XCTAssertTrue(text.contains("Recorded days: 1 of 7"))
        XCTAssertTrue(text.contains("Recovery: Pending"))
        XCTAssertTrue(text.contains("Live Day Strain: Unavailable"))
        XCTAssertTrue(text.contains("Latest qualified nightly HRV: Unavailable"))
        XCTAssertFalse(text.contains("Whole-capture HRV summary:"))
        XCTAssertTrue(text.contains("Current Resting HR: Unavailable"))
        for invalid in ["73 ms", "51 bpm", "Average Day Strain", "Final Day Strain", "Typical HRV", "Typical RHR"] {
            XCTAssertFalse(text.contains(invalid), invalid)
        }
    }

    func testSnapshotBuilderWithEmptyDataDoesNotCrashOrFabricate() {
        let snapshot = CoachBiometricSnapshotBuilder.build(
            days: [],
            recoveryScore: nil,
            dayStrain: nil,
            lastCaptureHRV: nil,
            measuredRHR: nil,
            recordedNights: [],
            detectedActivities: [],
            manualActivities: []
        )

        XCTAssertTrue(snapshot.contains("Recovery: Pending"))
        XCTAssertTrue(snapshot.contains("Live Day Strain: Unavailable"))
        XCTAssertTrue(snapshot.contains("Latest qualified nightly HRV: Unavailable"))
        XCTAssertFalse(snapshot.contains("Whole-capture HRV summary:"))
        XCTAssertTrue(snapshot.contains("Current Resting HR: Unavailable"))
        XCTAssertTrue(snapshot.contains("None recorded in recent window."))
    }
}
