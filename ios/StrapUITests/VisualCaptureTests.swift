import CoreGraphics
import CoreText
import UIKit
import XCTest

/// iOS simulator captures for the STRAP-owned visual regression baseline.
/// All routes use the app's normal navigation. The device screens use the
/// simulator's real empty connection state, with no invented band telemetry.
final class VisualCaptureTests: XCTestCase {
    private struct Geometry: Encodable {
        let viewportPoints: [CGFloat]
        let anchors: [String: [CGFloat]]
    }

    /// A visible AX row is not sufficient if its intended tap is covered by
    /// another control. The existing trailing-switch tap geometry is shared
    /// by the actual consent test and its pure characterization below.
    private enum FilesOptInTapGeometry {
        static func point(in switchFrame: CGRect) -> CGPoint? {
            guard !switchFrame.isNull, !switchFrame.isInfinite, !switchFrame.isEmpty else { return nil }
            let x = switchFrame.maxX - min(switchFrame.width / 2, 50)
            let y = switchFrame.midY
            guard x.isFinite, y.isFinite else { return nil }
            return CGPoint(x: x, y: y)
        }

        static func isClear(switchFrame: CGRect, viewport: CGRect, coachFrame: CGRect?) -> Bool {
            guard let tap = point(in: switchFrame),
                  !viewport.isNull, !viewport.isInfinite, !viewport.isEmpty,
                  viewport.contains(switchFrame), viewport.contains(tap) else { return false }
            guard let coachFrame else { return true }
            guard !coachFrame.isNull, !coachFrame.isInfinite, !coachFrame.isEmpty else { return false }
            // Small clearance also avoids a tap on the edge of the fixed
            // control while its presentation settles.
            return !coachFrame.insetBy(dx: -4, dy: -4).contains(tap)
        }
    }

    override func setUpWithError() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Screenshot fixtures require a fresh iOS simulator")
        #endif
        continueAfterFailure = false
        executionTimeAllowance = 180
    }

    func testFirstLaunchAndEmptyHome() throws {
        // Seed the prior state explicitly so this regression is independent
        // of XCTest method order and catches a preview flag surviving launch.
        let previewApp = launch()
        XCTAssertTrue(previewApp.staticTexts["Design preview — sample data"].exists)
        previewApp.terminate()
        let app = launch(preview: false, arguments: ["--preview-welcome"])
        let continueButton = app.buttons["welcome.continue"]
        let pairButton = app.buttons["welcome.pair"]
        XCTAssertTrue(continueButton.waitForExistence(timeout: 15))
        try capture("first-launch", in: app, anchors: ["continue": continueButton, "pair": pairButton])
        continueButton.tap()
        XCTAssertTrue(continueButton.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Design preview — sample data"].exists)
        for metric in ["sleep", "recovery", "strain"] {
            XCTAssertTrue(app.buttons["home.score." + metric].label.contains("unavailable"),
                          "Empty Home must not display a sample \(metric) score")
        }
        try capture("home-empty", in: app, anchors: homeAnchors(in: app))
    }

    func testHomeScoreRoutesAndSleepTimelineSelection() throws {
        let app = launch(arguments: ["--preview-home-connected-battery"])
        let anchors = homeAnchors(in: app)
        let date = app.staticTexts["home.today"]
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        XCTAssertEqual(date.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertTrue(try XCTUnwrap(anchors["device"]).label.contains("Battery 65 percent"))
        try capture("home-scores", in: app, anchors: anchors.merging([
            "date": date, "coach": app.buttons["nav.aiCoach"], "last-tab": app.buttons["tab.more"]
        ]) { _, new in new })

        let coach = app.buttons["nav.aiCoach"]
        XCTAssertGreaterThanOrEqual(coach.frame.width, 44)
        XCTAssertGreaterThanOrEqual(coach.frame.height, 44)
        XCTAssertLessThanOrEqual(app.buttons["tab.more"].frame.maxX, coach.frame.minX,
                                 "Floating tabs must not overlap Coach")
        let compact = element("home.compact.sleep", in: app)
        for _ in 0..<3 where !compact.exists { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(compact.waitForExistence(timeout: 5))
        let persistentDate = app.staticTexts["home.today"]
        let persistentDevice = app.buttons["home.deviceSettings"]
        XCTAssertTrue(persistentDate.isHittable)
        XCTAssertTrue(persistentDevice.isHittable)
        XCTAssertLessThanOrEqual(persistentDate.frame.maxY, compact.frame.minY + 1)
        XCTAssertLessThanOrEqual(persistentDevice.frame.maxY, compact.frame.minY + 1)
        try capture("home-collapsed", in: app, anchors: ["sleep": compact, "coach": coach,
                    "date": persistentDate, "device": persistentDevice])
        for _ in 0..<5 where compact.exists { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertTrue(compact.waitForNonExistence(timeout: 5))

        try XCTUnwrap(anchors["sleep"]).tap()
        let summary = element("sleep.summary", in: app)
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        assertReferenceDetailRing(summary, in: app)
        XCTAssertTrue(app.buttons["tab.home"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["nav.aiCoach"].isHittable)
        try capture("sleep-analysis", in: app, anchors: ["score": summary, "coach": coach])

        let heartRate = element("sleep.heartRate", in: app)
        reveal(heartRate, in: app)
        try capture("sleep-hours", in: app, anchors: ["heart-rate": heartRate])
        let restorative = element("sleep.restorative", in: app)
        reveal(restorative, in: app)
        try capture("sleep-distribution", in: app, anchors: ["restorative": restorative])

        let timeline = element("sleep.timeline", in: app)
        reveal(timeline, in: app, fullyVisible: true)
        let previousValue = timeline.value as? String
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.50)).tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = timeline.value as? String else { return false }
            return value != previousValue && !value.isEmpty
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
        try capture("sleep-timeline", in: app, anchors: ["hypnogram": timeline])
        goBack(in: app)
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 5))

        for name in ["recovery", "strain"] {
            let link = try XCTUnwrap(anchors[name])
            XCTAssertTrue(link.waitForExistence(timeout: 8))
            link.tap()
            let score = element("metricDetail.score", in: app)
            XCTAssertTrue(score.waitForExistence(timeout: 8))
            assertReferenceDetailRing(score, in: app)
            let row = name == "strain" ? "strength" : "respiration"
            let title = app.staticTexts["metricDetail.summary." + row + ".title"]
            let value = app.staticTexts["metricDetail.summary." + row + ".value"]
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            XCTAssertTrue(value.exists)
            XCTAssertLessThanOrEqual(title.frame.maxX, value.frame.minX,
                                     "The \(row) heading must not overlap its number")
            try capture(name, in: app, anchors: ["score": score, "row-title": title, "row-value": value])
            let previous = app.buttons["metricDetail.previousDay"]
            let next = app.buttons["metricDetail.nextDay"]
            XCTAssertTrue(previous.exists)
            XCTAssertFalse(next.isEnabled)
            previous.tap()
            XCTAssertTrue(next.isEnabled)
            next.tap()
            XCTAssertFalse(next.isEnabled)
            goBack(in: app)
        }
    }

    func testHomeMonitorCardsAndDashboardPresentation() throws {
        let app = launch()
        let health = app.buttons["home.monitor.health"]
        let stress = app.buttons["home.monitor.stress"]
        XCTAssertTrue(health.waitForExistence(timeout: 8))
        XCTAssertTrue(stress.exists)
        XCTAssertEqual(health.frame.height, stress.frame.height, accuracy: 1)
        XCTAssertEqual(health.frame.minY, stress.frame.minY, accuracy: 1)

        let outlook = app.buttons["home.dailyOutlook"]
        reveal(outlook, in: app)
        XCTAssertTrue(outlook.label.contains("Day In Review"))
        let activities = element("home.activitiesHeading", in: app)
        let tonight = app.staticTexts["home.tonightHeading"]
        XCTAssertTrue(activities.exists)
        XCTAssertTrue(tonight.exists)
        XCTAssertEqual(activities.label, "ACTIVITIES")
        XCTAssertLessThan(outlook.frame.maxY, tonight.frame.minY)
        XCTAssertLessThan(tonight.frame.maxY, activities.frame.minY)

        let alarm = app.buttons["home.sleepPlanner"]
        reveal(alarm, in: app)
        let bedtime = app.staticTexts["home.bedtime"]
        let wakeTime = app.staticTexts["home.wakeTime"]
        XCTAssertTrue(bedtime.isHittable)
        XCTAssertTrue(wakeTime.isHittable)
        XCTAssertEqual(bedtime.frame.midY, wakeTime.frame.midY, accuracy: 1)
        XCTAssertEqual(bedtime.frame.height, wakeTime.frame.height, accuracy: 1)
        try capture("home-tonight-sleep", in: app, anchors: [
            "bedtime": bedtime, "wake-time": wakeTime, "edit-alarm": alarm
        ])

        let hrv = app.buttons["dashboard.metric.hrv"]
        let heading = app.staticTexts["home.dashboard.heading"]
        let rhr = app.buttons["dashboard.metric.rhr"]
        reveal(hrv, in: app)
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(rhr.waitForExistence(timeout: 5))
        // HRV alone can be hittable at the bottom of the narrower viewport
        // while RHR is still below it. Capture the complete group, not just
        // the first visible row, without changing the production dimensions.
        revealDashboardGroup(heading: heading, hrv: hrv, rhr: rhr, in: app)
        XCTAssertEqual(hrv.frame.height, rhr.frame.height, accuracy: 1)
        XCTAssertEqual(hrv.frame.width, rhr.frame.width, accuracy: 1)
        // The reference has 60pt rows and 12pt gaps across 408pt of content.
        let dashboardScale = min(1, max(0.9, hrv.frame.width / 408))
        XCTAssertEqual(hrv.frame.height, 60 * dashboardScale, accuracy: 1)
        XCTAssertEqual(rhr.frame.minY - hrv.frame.maxY, 12 * dashboardScale, accuracy: 1)
        try capture("home-dashboard", in: app, anchors: ["heading": heading, "hrv": hrv, "rhr": rhr])
    }

    func testHomeRefreshPlacementAndCapturesAcrossHeaderStates() throws {
        let app = launch(arguments: ["--preview-home-refresh"])
        let today = app.staticTexts["home.today"]
        let refresh = element("home.history.refresh", in: app)
        XCTAssertTrue(today.waitForExistence(timeout: 10))
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        XCTAssertEqual(refresh.label, "Syncing band history")
        XCTAssertGreaterThan(refresh.frame.minY, today.frame.maxY)
        XCTAssertGreaterThan(refresh.frame.width, 0)
        XCTAssertEqual(refresh.frame.width, refresh.frame.height, accuracy: 1)
        XCTAssertTrue(app.frame.contains(refresh.frame), "The whole refresh control must remain inside the viewport")
        try capture("home-refresh", in: app, anchors: ["today": today, "refresh": refresh])

        let compact = element("home.compact.sleep", in: app)
        for _ in 0..<3 where !compact.exists { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(compact.waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.exists)
        XCTAssertGreaterThan(refresh.frame.minY, compact.frame.maxY)
        XCTAssertTrue(app.frame.contains(refresh.frame))
        XCTAssertEqual(refresh.label, "Syncing band history")
        try capture("home-refresh-collapsed", in: app, anchors: ["sleep": compact, "refresh": refresh])
    }

    func testHomeHistoryKeepsSelectedDayAcrossRecoveryAndStrain() throws {
        let app = launch()
        let date = app.staticTexts["home.today"]
        let previous = app.buttons["home.previousDay"]
        let next = app.buttons["home.nextDay"]
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        XCTAssertEqual(date.label, "TODAY")
        XCTAssertFalse(next.isEnabled)
        XCTAssertGreaterThanOrEqual(previous.frame.width, 44)
        XCTAssertGreaterThanOrEqual(previous.frame.height, 44)
        previous.tap()
        let yesterday = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "MON 30"), object: date)
        XCTAssertEqual(XCTWaiter.wait(for: [yesterday], timeout: 5), .completed)
        XCTAssertTrue(next.isEnabled)
        let scope = app.staticTexts["home.history.scope"]
        XCTAssertTrue(scope.exists)
        XCTAssertTrue(scope.label.contains("Recorded scores and activities"))
        try capture("home-history", in: app, anchors: ["date": date, "scope": scope,
                    "recovery": app.buttons["home.score.recovery"], "strain": app.buttons["home.score.strain"]])

        var recoveryDate: String?
        for metric in ["recovery", "strain"] {
            app.buttons["home.score." + metric].tap()
            let detailDate = app.staticTexts["metricDetail.date"]
            XCTAssertTrue(detailDate.waitForExistence(timeout: 8))
            // The explicit visual fixture clock is 1 December 2026 UTC.
            // Check the selected date independently of punctuation/locale ordering.
            for part in ["MON", "NOV", "30"] { XCTAssertTrue(detailDate.label.contains(part)) }
            XCTAssertTrue(app.buttons["metricDetail.nextDay"].isEnabled)
            if let recoveryDate { XCTAssertEqual(detailDate.label, recoveryDate) }
            else { recoveryDate = detailDate.label }
            goBack(in: app)
            XCTAssertTrue(date.waitForExistence(timeout: 5))
            XCTAssertEqual(date.label, "MON 30", "Returning from a metric must retain Home's selected day")
        }

        next.tap()
        let today = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "TODAY"), object: date)
        XCTAssertEqual(XCTWaiter.wait(for: [today], timeout: 5), .completed)
        XCTAssertFalse(next.isEnabled)
        XCTAssertFalse(scope.exists)
    }

    func testSharedSleepStatusStatesPreserveActionAvailability() throws {
        let app = launch(arguments: ["--preview-sleep-states"])
        let title = app.staticTexts["sleepState.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "SAMPLE SLEEP PRESENTATION")
        let scenario = app.staticTexts["sleepState.scenario"]
        let next = app.buttons["sleepState.next"]
        let scenarios = [
            ("detected", "Ongoing sleep · sample"),
            ("wake-pending", "Wake confirmation pending · sample"),
            ("processing", "Processing · sample"),
            ("unavailable", "Duration unavailable · sample"),
            ("edited", "Manually edited session · sample")
        ]
        for (index, state) in scenarios.enumerated() {
            let (name, expected) = state
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected), object: scenario)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
            let pending = name == "wake-pending" || name == "processing"
            let duration = app.staticTexts[pending ? "home.sleep.pendingDuration" : "home.sleep.detectedDuration"]
            let start = app.staticTexts[pending ? "home.sleep.pendingStart" : "home.sleep.detectedStart"]
            XCTAssertTrue(duration.exists)
            var anchors = ["scenario": scenario, "duration": duration]
            if name == "unavailable" {
                XCTAssertEqual(duration.label, "—")
                XCTAssertFalse(start.exists)
            } else {
                XCTAssertEqual(duration.label, "6h 42m")
                XCTAssertEqual(start.label, "Started 11:18 PM")
                anchors["start"] = start
            }
            let endSleep = app.buttons[pending ? "home.sleep.pendingEndSleep" : "home.sleep.endSleep"]
            if name == "edited" || name == "unavailable" {
                XCTAssertFalse(app.buttons["home.sleep.endSleep"].exists)
                XCTAssertFalse(app.buttons["home.sleep.pendingEndSleep"].exists)
            } else {
                XCTAssertTrue(endSleep.exists)
                XCTAssertGreaterThanOrEqual(endSleep.frame.height, 44)
                XCTAssertEqual(endSleep.isEnabled, name != "processing")
                XCTAssertEqual(endSleep.label, name == "processing" ? "Processing sleep" : "End Sleep")
                anchors["end-sleep"] = endSleep
            }
            if name == "processing" {
                XCTAssertTrue(element("home.sleep.provisionalWake", in: app).label.contains("SLEEP PROCESSING"))
            }
            try capture("sleep-state-" + name, in: app, anchors: anchors)
            if name == "detected" || name == "wake-pending" {
                XCTAssertTrue(endSleep.isHittable)
                endSleep.tap()
                XCTAssertTrue(app.staticTexts["sleepState.actionRequested"].waitForExistence(timeout: 5))
            } else {
                XCTAssertFalse(app.staticTexts["sleepState.actionRequested"].exists)
            }
            if index < scenarios.count - 1 { next.tap() }
        }
        XCTAssertFalse(next.isEnabled)
    }

    func testHealthHubHealthspanAndStress() throws {
        let app = launch()
        selectTab("health", in: app)
        let tab = app.buttons["tab.health"]
        let hero = app.buttons["healthspan.open"]
        XCTAssertTrue(hero.waitForExistence(timeout: 8))
        XCTAssertTrue(hero.isHittable, "Healthspan must be visible without scrolling")
        XCTAssertLessThan(hero.frame.minY, app.frame.midY)
        try capture("health-hub", in: app, anchors: ["tab": tab, "healthspan-hero": hero])

        let healthMonitor = app.buttons["healthHub.monitor"]
        reveal(healthMonitor, in: app)
        healthMonitor.tap()
        XCTAssertTrue(app.staticTexts["health.live.bpm"].waitForExistence(timeout: 8))
        goBack(in: app)

        let stress = app.buttons["healthHub.stress"]
        reveal(stress, in: app)
        stress.tap()
        let stressTitle = app.navigationBars["STRESS MONITOR"]
        XCTAssertTrue(stressTitle.waitForExistence(timeout: 8))
        let gauge = element("stress.gauge", in: app)
        let readout = element("stress.readout", in: app)
        XCTAssertTrue(gauge.waitForExistence(timeout: 5))
        XCTAssertTrue(readout.exists)
        XCTAssertTrue(gauge.frame.contains(readout.frame), "The readout must fit inside the dial")
        XCTAssertEqual(readout.frame.midX, gauge.frame.midX, accuracy: 1)
        try capture("stress-monitor", in: app, anchors: ["navigation": stressTitle,
                                                       "gauge": gauge, "readout": readout])
        goBack(in: app)

        let healthspanLink = app.buttons["healthspan.open"]
        // The hero is above the previously opened Stress card. Preserve
        // the user's scroll position on Back and navigate back toward it.
        let healthScroll = app.scrollViews.firstMatch
        XCTAssertTrue(healthScroll.waitForExistence(timeout: 8))
        for _ in 0..<8 {
            if healthspanLink.isHittable, app.frame.contains(healthspanLink.frame) { break }
            healthScroll.swipeDown()
        }
        XCTAssertTrue(healthspanLink.isHittable, "Healthspan must be reachable after returning from Stress")
        XCTAssertTrue(app.frame.contains(healthspanLink.frame), "Restore the complete hero before tapping")
        healthspanLink.tap()
        XCTAssertTrue(app.navigationBars["HEALTHSPAN"].waitForExistence(timeout: 8),
                      "Tapping the hero must open the actual Healthspan destination")
        let previous = app.buttons["Previous week"]
        let next = app.buttons["Next week"]
        XCTAssertTrue(previous.waitForExistence(timeout: 8))
        try capture("healthspan", in: app, anchors: ["previous": previous, "next": next,
                    "week-range": app.staticTexts["healthspan.weekRange"],
                    "countdown": app.staticTexts["healthspan.countdown"]])
        XCTAssertFalse(next.isEnabled)
        previous.tap()
        XCTAssertTrue(next.isEnabled)
        next.tap()
        XCTAssertFalse(next.isEnabled)
    }

    func testLiveMonitorWithSyntheticTrace() throws {
        let app = launch(arguments: ["--preview-health-monitor", "--preview-live-bpm=150", "--preview-hr-trace"])
        let bpm = app.staticTexts["health.live.bpm"]
        let indicator = element("health.live.indicator", in: app)
        XCTAssertTrue(bpm.waitForExistence(timeout: 15))
        XCTAssertEqual(bpm.label, "150")
        XCTAssertEqual(indicator.value as? String, "live")
        XCTAssertFalse(element("health.connection.status", in: app).exists)
        var anchors = ["bpm": bpm, "indicator": indicator]
        let headings = [("respiration", "RESPIRATORY RATE"), ("oxygen", "BLOOD OXYGEN (SpO₂)")]
        for (metric, _) in headings {
            let title = app.staticTexts["health.metric." + metric + ".title"]
            let value = app.staticTexts["health.metric." + metric + ".value"]
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            XCTAssertTrue(value.exists)
            anchors[metric + "-title"] = title
            anchors[metric + "-value"] = value
        }
        // Preserve the rendered fixture even when a subsequent layout assertion fails.
        try capture("health-monitor", in: app, anchors: anchors)
        let fontURL = try XCTUnwrap(Bundle(for: VisualCaptureTests.self)
            .url(forResource: "ProximaNova-Bold", withExtension: "ttf"))
        CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)
        let headingFont = try XCTUnwrap(UIFont(name: "ProximaNova-Bold", size: 10))
        for (metric, expected) in headings {
            let title = try XCTUnwrap(anchors[metric + "-title"])
            let value = try XCTUnwrap(anchors[metric + "-value"])
            assertHealthHeadingFits(title, expected: expected, font: headingFont)
            XCTAssertLessThanOrEqual(title.frame.maxY, value.frame.minY,
                                     "The \(metric) heading must not overlap its value")
        }
        let respiration = app.buttons["health.metric.respiration.open"]
        XCTAssertTrue(respiration.waitForExistence(timeout: 5), "The metric card must expose a button, while preserving its heading/value children")
        XCTAssertTrue(respiration.isHittable)
        respiration.tap()
        let details = app.staticTexts["health.metric.respiration.detail"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        try capture("health-metric-detail", in: app, anchors: ["explanation": details])
        app.buttons["Done"].tap()

        let skin = app.staticTexts["health.metric.temperature.title"]
        let skinValue = app.staticTexts["health.skinTemperature.delta"]
        // The heading can enter the viewport before the value below it.
        // Scroll to the lower anchor so the entire measured card is captured.
        reveal(skinValue, in: app, fullyVisible: true)
        XCTAssertTrue(skin.isHittable)
        XCTAssertTrue(app.frame.contains(skin.frame))
        XCTAssertTrue(app.frame.contains(skinValue.frame))
        XCTAssertTrue(skin.label.contains("SKIN TEMP"))
        XCTAssertFalse(skin.label.contains("…"))
        assertHealthHeadingFits(skin, expected: skin.label, font: headingFont)
        XCTAssertLessThanOrEqual(skin.frame.maxY, skinValue.frame.minY)
        try capture("health-monitor-lower", in: app, anchors: ["skin-title": skin, "skin-value": skinValue])
    }

    func testEveryHealthMetricCardOpensAndDismissesDetails() throws {
        let app = launch(arguments: ["--preview-health-monitor"])
        for metric in ["respiration", "oxygen", "rhr", "hrv", "temperature"] {
            let card = app.buttons["health.metric." + metric + ".open"]
            reveal(card, in: app)
            XCTAssertEqual(app.buttons.matching(identifier: card.identifier).count, 1,
                           "A metric must expose one unambiguous button")
            XCTAssertGreaterThanOrEqual(card.frame.width, 44)
            XCTAssertGreaterThanOrEqual(card.frame.height, 44)
            card.tap()
            let details = app.staticTexts["health.metric." + metric + ".detail"]
            XCTAssertTrue(details.waitForExistence(timeout: 5), "Tapping \(metric) must open that metric's details")
            let done = app.buttons["Done"]
            XCTAssertTrue(done.isHittable)
            done.tap()
            XCTAssertTrue(details.waitForNonExistence(timeout: 5))
            assertHittable(card, "Dismissal must return to the same reachable card")
        }
    }

    func testRecoveryStatesAndDatedTrendControls() throws {
        for (name, score) in [("green", 87), ("red", 23)] {
            let app = launch(arguments: ["--preview-recovery", "--preview-recovery-score=\(score)"])
            let ring = element("metricDetail.score", in: app)
            XCTAssertTrue(ring.waitForExistence(timeout: 10))
            XCTAssertTrue(ring.label.contains(String(score)))
            try capture("recovery-" + name, in: app, anchors: ["score": ring])
            app.terminate()
        }
        let app = launch(arguments: ["--preview-recovery", "--preview-chart=hrv"])
        let header = element("metricHistory.header", in: app)
        let range = app.staticTexts["metricHistory.dateRange"]
        XCTAssertTrue(header.waitForExistence(timeout: 12))
        XCTAssertTrue(range.exists)
        let previous = app.buttons["metricHistory.previousPeriod"]
        let next = app.buttons["metricHistory.nextPeriod"]
        XCTAssertLessThanOrEqual(previous.frame.maxX, range.frame.minX)
        XCTAssertLessThanOrEqual(range.frame.maxX, next.frame.minX)
        try capture("metric-history", in: app, anchors: ["header": header, "date-range": range])
        XCTAssertFalse(next.isEnabled)
        previous.tap()
        XCTAssertTrue(next.isEnabled)
        next.tap()
        XCTAssertFalse(next.isEnabled)
    }

    func testActivityPrestartAndSavedHistoryRemainReachable() throws {
        let app = launch(arguments: ["--preview-activity", "--trace-activity-sheet"])
        let start = app.buttons["running.startActivity"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        let history = app.buttons["running.history"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        assertHittable(history, "Activity history must be reachable on prestart")
        XCTAssertGreaterThanOrEqual(history.frame.width, 44)
        XCTAssertGreaterThanOrEqual(history.frame.height, 44)
        XCTAssertEqual(app.buttons.matching(identifier: "running.history").count, 1)
        let map = element("running.prestartMap", in: app)
        let picker = app.buttons["running.activityPicker"]
        let close = app.buttons["running.closePicker"]
        let strainTarget = app.buttons["running.strainTarget"]
        XCTAssertTrue(map.waitForExistence(timeout: 5))
        XCTAssertTrue(app.frame.contains(map.frame))
        XCTAssertFalse(map.frame.isEmpty, "Prestart must retain an interactive map region")
        for control in [history, picker, close, strainTarget, start] {
            XCTAssertTrue(control.exists)
            XCTAssertFalse(control.frame.isEmpty)
            let overlap = map.frame.intersection(control.frame)
            XCTAssertTrue(overlap.isNull || overlap.isEmpty,
                          "Interactive Map must not overlap the \(control.identifier) touch region")
        }
        XCTAssertTrue(app.frame.contains(start.frame))
        assertHittable(start, "Start activity must be reachable before a workout begins")
        for identifier in ["tab.home", "tab.health", "tab.humans", "tab.more", "nav.aiCoach"] {
            let navigationButton = app.buttons[identifier]
            XCTAssertTrue(navigationButton.exists, "Pushed activity must retain \(identifier)")
            XCTAssertTrue(navigationButton.isHittable, "Pushed activity must keep \(identifier) reachable")
            let startFrame = start.frame
            let navigationFrame = navigationButton.frame
            let overlap = startFrame.intersection(navigationFrame)
            XCTAssertTrue(overlap.isNull || overlap.isEmpty,
                          "Start activity must not be covered by \(identifier): start=\(startFrame), navigation=\(navigationFrame)")
        }
        try capture("activity-prestart", in: app, anchors: ["start": start,
                    "picker": picker, "history": history])
        // Do not start a sensor/GPS workout merely to manufacture a live screen.
        history.tap()
        let saved = element("running.savedActivities", in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        try capture("activity-history-empty", in: app, anchors: ["history": saved])
        app.buttons["Done"].tap()
        XCTAssertTrue(saved.waitForNonExistence(timeout: 5))
        assertHittable(start, "History dismissal must return to prestart")

        picker.tap()
        let search = app.textFields["running.activityPicker.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(map.waitForNonExistence(timeout: 5),
                      "The activity picker must not retain a competing interactive map")
        XCTAssertTrue(search.isHittable)
        XCTAssertEqual(app.textFields.matching(identifier: "running.activityPicker.search").count, 1)
        XCTAssertTrue(history.isHittable, "Saved activities must remain reachable while choosing an activity")
        history.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(saved.waitForNonExistence(timeout: 5))
        assertHittable(search, "Returning from history must preserve the activity picker")
        app.buttons["running.closePicker"].tap()
        assertHittable(start, "Closing the picker must return to prestart")
        XCTAssertTrue(map.waitForExistence(timeout: 5),
                      "Closing the picker restores the interactive map")
        XCTAssertEqual(close.label, "Close activity")
        close.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["home.score.sleep"].waitForExistence(timeout: 5),
                      "Closing idle prestart must return to Home without starting a workout")
    }

    func testWorkoutCountdownCaptureAndCancellation() throws {
        let app = launch(arguments: ["--preview-activity", "--activity-live-fixture", "--activity-countdown-fixture"])
        let start = app.buttons["running.startActivity"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        start.tap()
        let number = app.staticTexts["workout.countdown"]
        let cancel = app.buttons["workout.cancelCountdown"]
        XCTAssertTrue(number.waitForExistence(timeout: 5))
        XCTAssertEqual(number.label, "Starting in 3")
        XCTAssertFalse(app.buttons["workout.timerHeader"].exists)
        try capture("workout-countdown", in: app, anchors: ["countdown": number, "cancel": cancel])
        cancel.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["workout.timerHeader"].exists)
    }

    func testWorkoutLivePagesAndInlineControls() throws {
        let app = launch(arguments: ["--preview-activity", "--activity-live-fixture"])
        let start = app.buttons["running.startActivity"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        let target = app.buttons["running.strainTarget"]
        target.tap()
        let unavailable = app.staticTexts["workout.targetUnavailable"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        try capture("workout-strain-target", in: app, anchors: ["target": unavailable, "done": app.buttons["Done"]])
        app.buttons["Done"].tap()
        assertHittable(start, "Strain Target dismissal must return to the Start button")
        start.tap()

        let timer = app.buttons["workout.timerHeader"]
        let strain = app.staticTexts["workout.strain.value"]
        XCTAssertTrue(timer.waitForExistence(timeout: 10))
        XCTAssertTrue(strain.isHittable, "Workout must open on Activity Strain")
        XCTAssertTrue(timer.label.contains("00:07:32"))
        try capture("workout-live-strain", in: app, anchors: ["timer": timer, "strain": strain])

        // Swiping right from the middle page reaches Heart Rate.
        let viewport = app.windows.firstMatch
        viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.43))
            .press(forDuration: 0.03, thenDragTo: viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.43)))
        let heartRate = app.staticTexts["workout.heartRate.value"]
        assertHittable(heartRate, "Swiping from Strain must reach Heart Rate")
        try capture("workout-live-heart-rate", in: app, anchors: [
            "timer": timer, "heart-rate": heartRate, "graph": element("workout.heartRate.chart", in: app)
        ])

        app.buttons["workout.page.map"].tap()
        let recenter = app.buttons["running.recenterMap"]
        assertHittable(recenter, "Map must have a usable recenter control")
        try capture("workout-live-map", in: app, anchors: [
            "timer": timer, "recenter": recenter, "metrics": element("workout.mapMetrics", in: app)
        ])

        timer.tap()
        let discard = app.buttons["workout.discard"]
        let save = app.buttons["workout.save"]
        let resume = app.buttons["workout.resumeTimer"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(recenter.isHittable, "Pause must preserve the selected page")
        try capture("workout-paused", in: app, anchors: ["discard": discard, "save": save, "resume": resume])

        discard.tap()
        let alert = app.alerts["Discard Workout?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        try capture("workout-discard-confirmation", in: app, anchors: ["alert": alert])
        alert.buttons["Cancel"].tap()
        resume.tap()
        assertHittable(timer, "Resuming must restore the recording timer")
        XCTAssertTrue(recenter.isHittable, "Resume must preserve the selected page")
        timer.tap()
        discard.tap()
        alert.buttons["Discard"].tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
    }

    func testSavedActivityDetailsWithIsolatedSyntheticFixture() throws {
        let app = launch(arguments: ["--preview-activity-detail"])
        let duration = app.staticTexts["activityDetail.duration"]
        XCTAssertTrue(duration.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["SAMPLE RUN · UI FIXTURE"].exists)
        try capture("activity-detail", in: app, anchors: ["duration": duration])
        let trace = element("activityDetail.heartRate", in: app)
        reveal(trace, in: app)
        try capture("activity-heart-rate", in: app, anchors: ["heart-rate": trace])
        let export = app.buttons["activityDetail.prepareExport"]
        reveal(export, in: app)
        export.tap()
        XCTAssertTrue(app.buttons["activityDetail.shareExport"].waitForExistence(timeout: 12))
        // Prepare verifies the local writer; never invoke an external share destination.
    }

    func testSavedHistoryIndependentSourcesDetailsAndReopen() throws {
        let app = openSavedHistoryFixture()
        let sharedID = "00000000-0000-0000-0000-000000000301"
        let run = savedHistoryRow("running.savedWorkout." + sharedID,
            includes: ["SAMPLE RUN · UI FIXTURE", "Recorded in STRAP", "Dec 6, 2026"], in: app)
        assertSavedHistoryWeek("Nov 30, 2026", "Dec 6, 2026", in: app)
        run.tap()
        assertSavedHistoryDetail("SAMPLE RUN · UI FIXTURE", source: "Recorded in STRAP",
                                 duration: "25:00", in: app)
        returnFromSavedHistoryDetail(in: app)

        chooseSavedHistoryFilter("type", option: "Live heart-rate sessions", key: "live", in: app)
        let live = savedHistoryRow("running.savedLive." + sharedID,
            includes: ["Live heart-rate session", "Measured live session", "Dec 6, 2026"], in: app)
        XCTAssertTrue(run.waitForNonExistence(timeout: 5), "Live-only must not include the recorded workout")
        live.tap()
        assertSavedHistoryDetail("Live heart-rate session", source: "Measured live session",
                                 duration: "15:00", in: app)
        returnFromSavedHistoryDetail(in: app)
        chooseSavedHistoryFilter("period", option: "Last 30 days", key: "last30Days", in: app)
        _ = savedHistoryRow("running.savedLive." + sharedID,
                            includes: ["Measured live session"], in: app)

        let sheet = element("running.savedActivities", in: app)
        app.buttons["Done"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        assertHittable(app.buttons["running.history"], "History must be reachable again")
        app.buttons["running.history"].tap()
        XCTAssertTrue(sheet.waitForExistence(timeout: 8))
        let reopened = app.collectionViews["running.savedActivities"]
        XCTAssertEqual(reopened.buttons["running.history.period"].label, "Period, All time")
        XCTAssertEqual(reopened.buttons["running.history.type"].label, "Activity, All activities")
        // Reopen the same recorder: defaults are all time and all activities,
        // and the earlier source selection did not hide or rewrite old rows.
        _ = savedHistoryRow("running.savedWorkout." + sharedID,
                            includes: ["Recorded in STRAP"], in: app)
        _ = savedHistoryRow("running.savedLive." + sharedID,
                            includes: ["Measured live session"], in: app)
        _ = savedHistoryRow("running.savedWorkout.00000000-0000-0000-0000-000000000302",
                            includes: ["Boundary ride fixture", "Nov 30, 2026"], in: app)
        _ = savedHistoryRow("running.savedWorkout.00000000-0000-0000-0000-000000000303",
                            includes: ["Legacy saved sport", "Oct 1, 2026"], in: app)
        _ = savedHistoryRow("running.savedWorkout.00000000-0000-0000-0000-000000000304",
                            includes: ["Archived walk fixture", "Dec 1, 2024"], in: app)
    }

    // Back is a no-mutation interaction: its own fixture keeps this check
    // independent of later period/type choices and their timing.
    func testSavedHistoryBackKeepsPeriodUTC() throws {
        let app = openSavedHistoryFixture()
        assertSavedHistoryBackKeepsPeriod(in: app)
    }

    func testSavedHistoryPeriodTypeEmptyAndResetUTC() throws {
        let app = openSavedHistoryFixture()
        assertSavedHistoryDefaultFilters(in: app)
        chooseSavedHistoryFilter("type", option: "Cycling", key: "workout.cycling", in: app)
        let boundaryID = "running.savedWorkout.00000000-0000-0000-0000-000000000302"
        _ = savedHistoryRow(boundaryID, includes: ["Boundary ride fixture", "Nov 30, 2026"], in: app)

        chooseSavedHistoryFilter("period", option: "Last 30 days", key: "last30Days", in: app)
        let empty = element("running.history.noMatches", in: app)
        XCTAssertTrue(empty.waitForExistence(timeout: 5), "UTC November 30 is outside the 30-day period")
        XCTAssertTrue(element(boundaryID, in: app).waitForNonExistence(timeout: 5))
        chooseSavedHistoryFilter("period", option: "Last 12 months", key: "last12Months", in: app)
        _ = savedHistoryRow(boundaryID, includes: ["Boundary ride fixture"], in: app)
        XCTAssertTrue(empty.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("running.savedLive.00000000-0000-0000-0000-000000000301",
                              in: app).waitForNonExistence(timeout: 5),
                      "Changing period must retain the selected recorded type")

        chooseSavedHistoryFilter("type", option: "Legacy saved sport", key: "workout.fixture_legacy_sport", in: app)
        _ = savedHistoryRow("running.savedWorkout.00000000-0000-0000-0000-000000000303",
                            includes: ["Legacy saved sport"], in: app)
        chooseSavedHistoryFilter("period", option: "Last 30 days", key: "last30Days", in: app)
        XCTAssertTrue(empty.waitForExistence(timeout: 5), "Legacy type remains selected when its only row is older")
        app.buttons["Show all saved activities"].tap()
        XCTAssertTrue(empty.waitForNonExistence(timeout: 5))
        assertSavedHistoryDefaultFilters(in: app)
        _ = savedHistoryRow("running.savedLive.00000000-0000-0000-0000-000000000301",
                            includes: ["Measured live session"], in: app)
        // Verify that the reset also retained the old archive before the
        // independent archive-exclusion test opens the exact same fixture.
        _ = savedHistoryRow("running.savedWorkout.00000000-0000-0000-0000-000000000304",
                            includes: ["Archived walk fixture"], in: app)
    }

    // This scenario starts from the same verified default filter state as
    // the first reset. A fresh synthetic history prevents test-order coupling.
    func testSavedHistoryOlderArchivePeriodExclusionAndResetUTC() throws {
        let app = openSavedHistoryFixture()
        assertSavedHistoryDefaultFilters(in: app)
        let empty = element("running.history.noMatches", in: app)
        chooseSavedHistoryFilter("type", option: "Walk", key: "workout.walk", in: app)
        _ = savedHistoryRow("running.savedWorkout.00000000-0000-0000-0000-000000000304",
                            includes: ["Archived walk fixture"], in: app)
        chooseSavedHistoryFilter("period", option: "Last 12 months", key: "last12Months", in: app)
        XCTAssertTrue(empty.waitForExistence(timeout: 5), "Older archive must be excluded by the period, not deleted")
        app.buttons["Show all saved activities"].tap()
        XCTAssertTrue(empty.waitForNonExistence(timeout: 5))
        assertSavedHistoryDefaultFilters(in: app)
        _ = savedHistoryRow("running.savedWorkout.00000000-0000-0000-0000-000000000304",
                            includes: ["Archived walk fixture"], in: app)
    }

    private func assertSavedHistoryDefaultFilters(in app: XCUIApplication) {
        let list = app.collectionViews["running.savedActivities"]
        XCTAssertEqual(list.buttons["running.history.period"].label, "Period, All time")
        XCTAssertEqual(list.buttons["running.history.type"].label, "Activity, All activities")
    }

    func testSavedHistoryKolkataLocalDayAndWeekBoundary() throws {
        let app = openSavedHistoryFixture(timeZone: "Asia/Kolkata")
        let sharedID = "00000000-0000-0000-0000-000000000301"
        _ = savedHistoryRow("running.savedWorkout." + sharedID,
                            includes: ["Recorded in STRAP", "Dec 7, 2026"], in: app)
        assertSavedHistoryWeek("Dec 7, 2026", "Dec 13, 2026", in: app)
        _ = savedHistoryRow("running.savedLive." + sharedID,
                            includes: ["Measured live session", "Dec 7, 2026"], in: app)

        chooseSavedHistoryFilter("type", option: "Cycling", key: "workout.cycling", in: app)
        chooseSavedHistoryFilter("period", option: "Last 30 days", key: "last30Days", in: app)
        _ = savedHistoryRow("running.savedWorkout.00000000-0000-0000-0000-000000000302",
                            includes: ["Boundary ride fixture", "Dec 1, 2026"], in: app)
        assertSavedHistoryWeek("Nov 30, 2026", "Dec 6, 2026", in: app)
        XCTAssertFalse(element("running.history.noMatches", in: app).exists,
                       "December 1 local midnight belongs to the Kolkata 30-day period")
    }

    private func openSavedHistoryFixture(timeZone: String = "UTC") -> XCUIApplication {
        let app = launch(arguments: ["--preview-activity", "--activity-history-fixture", "--trace-activity-sheet"],
                         timeZone: timeZone)
        let button = app.buttons["running.history"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        assertHittable(button, "Saved activities must be reachable")
        button.tap()
        XCTAssertTrue(element("running.savedActivities", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("running.history.period", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(element("running.history.type", in: app).waitForExistence(timeout: 5))
        return app
    }

    private func openSavedHistoryOptions(_ filter: String, in app: XCUIApplication) -> XCUIElement {
        let list = app.collectionViews["running.savedActivities"]
        XCTAssertTrue(list.exists, "The saved-history collection must be present")
        let row = list.buttons["running.history." + filter]
        let pages = app.collectionViews.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                            "running.history.options."))
        let navBar = app.navigationBars["SAVED ACTIVITIES"]
        // A scrolled row can report isHittable while hidden under the translucent
        // navigation bar. Require its complete frame in the unobscured list.
        func filterIsFullyVisible() -> Bool {
            guard row.exists, row.isHittable, list.exists, navBar.exists else { return false }
            let rowFrame = row.frame
            let listFrame = list.frame
            let appFrame = app.frame
            let navBarFrame = navBar.frame
            let frames = [rowFrame, listFrame, appFrame, navBarFrame]
            guard frames.allSatisfy({ frame in
                !frame.isNull && !frame.isInfinite && !frame.isEmpty
                    && frame.minX.isFinite && frame.minY.isFinite
                    && frame.maxX.isFinite && frame.maxY.isFinite
            }) else { return false }
            let viewport = listFrame.intersection(appFrame)
            return !viewport.isNull && !viewport.isEmpty
                && viewport.contains(rowFrame) && rowFrame.minY >= navBarFrame.maxY
        }
        XCTAssertEqual(pages.count, 0, "No filter option page may be open before scrolling history")
        for _ in 0..<4 {
            if filterIsFullyVisible() { break }
            XCTAssertEqual(pages.count, 0, "No filter option page may be open while scrolling")
            list.swipeDown()
        }
        assertHittable(row, "History " + filter + " filter must be reachable")
        XCTAssertTrue(filterIsFullyVisible(),
                      "History " + filter + " filter must be fully visible below the navigation bar")
        row.tap()
        return app.collectionViews["running.history.options." + filter]
    }

    /// Captures only values already evaluated by the readiness predicate.
    /// No extra AX queries are made on the passing path or inside recording.
    private final class SavedHistoryOptionProbe: @unchecked Sendable {
        enum Stage: String {
            case notEvaluated = "not evaluated"
            case checkingPageExistence = "checking page existence"
            case checkingOptionCount = "checking option count"
            case optionNotUnique = "option not unique"
            case checkingItemExistence = "checking item existence"
            case itemAbsent = "item absent"
            case checkingItemHittability = "checking item hittability"
            case itemNotHittable = "item not hittable"
            case readingItemFrame = "reading item frame"
            case invalidItemFrame = "invalid item frame"
            case readingAppFrame = "reading app frame"
            case ready = "ready"
            case appContainmentFailed = "app containment failed"
            case pageAbsent = "page absent"
        }

        private struct Observation {
            var attempt: Int = 0
            var stage: Stage = .notEvaluated
            var optionCount: Int? = nil
            var itemFrame: CGRect? = nil
            var appFrame: CGRect? = nil
        }

        private let lock = NSLock()
        private var latest = Observation()

        func begin() -> Int {
            lock.lock()
            defer { lock.unlock() }
            let attempt = latest.attempt + 1
            latest = Observation(attempt: attempt, stage: .checkingPageExistence)
            return attempt
        }

        func record(_ stage: Stage, attempt: Int, count: Int? = nil,
                    itemFrame: CGRect? = nil, appFrame: CGRect? = nil) {
            lock.lock()
            defer { lock.unlock() }
            guard latest.attempt == attempt else { return }
            latest.stage = stage
            if let count { latest.optionCount = count }
            if let itemFrame { latest.itemFrame = itemFrame }
            if let appFrame { latest.appFrame = appFrame }
        }

        func diagnosticText() -> String {
            lock.lock()
            let observation = latest
            lock.unlock()
            let count = observation.optionCount.map { String($0) } ?? "not read"
            func frameText(_ frame: CGRect?) -> String {
                guard let frame else { return "not read" }
                return "(x: \(frame.origin.x), y: \(frame.origin.y), width: \(frame.size.width), height: \(frame.size.height))"
            }
            let itemFrame = frameText(observation.itemFrame)
            let appFrame = frameText(observation.appFrame)
            let report = """
            Last observed predicate stage (not a cause attribution)
            attempt: \(observation.attempt)
            stage: \(observation.stage.rawValue)
            option count: \(count)
            item frame: \(itemFrame)
            app frame: \(appFrame)
            """
            // All fields are fixed ASCII stages or numeric values; bound even
            // this redacted diagnostic independently of any UI content.
            return String(report.prefix(1024))
        }
    }

    private func savedHistoryOptionFailurePermitted(in app: XCUIApplication) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        // Gate using the local launch configuration only, never a new AX query.
        let arguments = Set(app.launchArguments)
        let required: Set<String> = ["--visual-capture", "--design-preview", "--preview-activity",
                                     "--activity-history-fixture", "--trace-activity-sheet"]
        let incompatible: Set<String> = ["--no-design-preview", "--activity-live-fixture", "--activity-countdown-fixture"]
        return required.isSubset(of: arguments) && arguments.isDisjoint(with: incompatible)
            && ["UTC", "Asia/Kolkata"].contains(app.launchEnvironment["TZ"] ?? "")
        #else
        return false
        #endif
    }

    private func attachSavedHistoryOptionFailure(_ report: String) {
        #if DEBUG && targetEnvironment(simulator)
        // Frozen redacted text only; the teardown does not query the app.
        print("STRAP_SAVED_HISTORY_OPTION_FAILURE " + report.replacingOccurrences(of: "\n", with: " "))
        let stage = XCTAttachment(string: report)
        stage.name = "Saved-history option readiness - evaluated stage"
        stage.lifetime = .keepAlways
        add(stage)
        #endif
    }

    private func savedHistoryOption(_ filter: String, option: String, key: String,
                                    page: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        let options = page.buttons.matching(identifier: "running.history.option." + filter + "." + key)
        let item = options.firstMatch
        let probe = SavedHistoryOptionProbe()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let attempt = probe.begin()
            guard page.exists else {
                probe.record(.pageAbsent, attempt: attempt)
                return false
            }
            probe.record(.checkingOptionCount, attempt: attempt)
            let count = options.count
            guard count == 1 else {
                probe.record(.optionNotUnique, attempt: attempt, count: count)
                return false
            }
            probe.record(.checkingItemExistence, attempt: attempt, count: count)
            guard item.exists else {
                probe.record(.itemAbsent, attempt: attempt)
                return false
            }
            probe.record(.checkingItemHittability, attempt: attempt)
            guard item.isHittable else {
                probe.record(.itemNotHittable, attempt: attempt)
                return false
            }
            probe.record(.readingItemFrame, attempt: attempt)
            let frame = item.frame
            guard !frame.isNull && !frame.isInfinite && !frame.isEmpty
                && frame.minX.isFinite && frame.minY.isFinite
                && frame.maxX.isFinite && frame.maxY.isFinite else {
                probe.record(.invalidItemFrame, attempt: attempt, itemFrame: frame)
                return false
            }
            probe.record(.readingAppFrame, attempt: attempt, itemFrame: frame)
            let appFrame = app.frame
            let contained = appFrame.contains(frame)
            probe.record(contained ? .ready : .appContainmentFailed, attempt: attempt, appFrame: appFrame)
            return contained
        }, object: item)
        let outcome = XCTWaiter.wait(for: [ready], timeout: 5)
        if outcome != .completed, savedHistoryOptionFailurePermitted(in: app) {
            // Freeze the last already evaluated stage at the failed wait.
            // XCTest runs teardown after recording the original assertion.
            let report = probe.diagnosticText()
            addTeardownBlock { self.attachSavedHistoryOptionFailure(report) }
        }
        XCTAssertEqual(outcome, .completed,
                       "Saved-history option must be unique and hittable: " + option)
        XCTAssertEqual(item.label, option)
        XCTAssertGreaterThanOrEqual(item.frame.height, 44, "A choice must have a full touch target")
        return item
    }

    private func assertSavedHistoryOptionsClosed(_ filter: String, expected: String,
                                                 page: XCUIElement, in app: XCUIApplication) {
        let list = app.collectionViews["running.savedActivities"]
        let row = list.buttons["running.history." + filter]
        let pages = app.collectionViews.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                            "running.history.options."))
        let committed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !page.exists && pages.count == 0 && list.exists
                && app.navigationBars["SAVED ACTIVITIES"].exists && row.exists && row.label == expected
        }, object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [committed], timeout: 5), .completed,
                       "History must remain open with the option page closed and filter committed: " + expected)
    }

    private func chooseSavedHistoryFilter(_ filter: String, option: String, key: String, in app: XCUIApplication) {
        let page = openSavedHistoryOptions(filter, in: app)
        let item = savedHistoryOption(filter, option: option, key: key, page: page, in: app)
        item.tap()
        let expected = (filter == "type" ? "Activity, " : "Period, ") + option
        assertSavedHistoryOptionsClosed(filter, expected: expected, page: page, in: app)
    }

    private func assertSavedHistoryBackKeepsPeriod(in app: XCUIApplication) {
        let archiveID = "running.savedWorkout.00000000-0000-0000-0000-000000000304"
        let before = savedHistoryRow(archiveID, includes: ["Archived walk fixture", "Dec 1, 2024"], in: app)
        let previousLabel = before.label
        let page = openSavedHistoryOptions("period", in: app)
        let current = savedHistoryOption("period", option: "All time", key: "all", page: page, in: app)
        XCTAssertTrue(current.isSelected, "The current choice must have the selected accessibility trait")
        let other = savedHistoryOption("period", option: "Last 30 days", key: "last30Days", page: page, in: app)
        XCTAssertFalse(other.isSelected, "An unselected choice must not claim selection")
        let back = app.navigationBars["PERIOD"].buttons.firstMatch
        assertHittable(back, "Back must return from filter options without applying a choice")
        back.tap()
        assertSavedHistoryOptionsClosed("period", expected: "Period, All time", page: page, in: app)
        XCTAssertEqual(app.collectionViews["running.savedActivities"].buttons["running.history.type"].label,
                       "Activity, All activities", "Back must not change the other filter")
        let after = savedHistoryRow(archiveID, includes: ["Archived walk fixture", "Dec 1, 2024"], in: app)
        XCTAssertEqual(after.label, previousLabel, "Backing out must leave the retained row unchanged")
    }

    @discardableResult
    private func savedHistoryRow(_ identifier: String, includes fragments: [String],
                                 in app: XCUIApplication) -> XCUIElement {
        let row = element(identifier, in: app)
        reveal(row, in: app)
        XCTAssertTrue(row.exists)
        for fragment in fragments {
            let child = row.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS[c] %@", fragment)).firstMatch
            XCTAssertTrue(row.label.localizedCaseInsensitiveContains(fragment) || child.exists,
                          identifier + " must include " + fragment)
        }
        return row
    }

    private func assertSavedHistoryWeek(_ start: String, _ end: String, in app: XCUIApplication) {
        let header = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@",
                                                          start, end)).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 5), "Incorrect local Monday-start week")
    }

    private func assertSavedHistoryDetail(_ title: String, source: String, duration: String,
                                          in app: XCUIApplication) {
        let elapsed = app.staticTexts["activityDetail.duration"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 12))
        XCTAssertEqual(elapsed.label, duration)
        XCTAssertTrue(app.staticTexts[title].exists)
        XCTAssertTrue(app.staticTexts[source].exists)
    }

    private func returnFromSavedHistoryDetail(in app: XCUIApplication) {
        let back = app.navigationBars["ACTIVITY DETAILS"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        XCTAssertTrue(app.staticTexts["activityDetail.duration"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("running.savedActivities", in: app).waitForExistence(timeout: 8))
    }

    func testActivitySheetClosesWithoutStartingWorkout() throws {
        let app = launch()
        let open = app.buttons["home.startActivity"]
        reveal(open, in: app)
        open.tap()
        let start = app.buttons["running.startActivity"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        let close = app.buttons["running.closePicker"]
        XCTAssertTrue(close.isHittable)
        XCTAssertEqual(close.label, "Close activity")
        close.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 8))
        assertHittable(open, "Closing prestart must dismiss the sheet and return to its Home action")
    }

    func testDeviceStatusPairingAndConnectionSync() throws {
        let app = launch(arguments: ["--trace-tab-navigation-pair-first"])
        let device = app.buttons["home.deviceSettings"]
        XCTAssertTrue(device.waitForExistence(timeout: 12))
        device.tap()
        let status = element("deviceSettings.connectionStatus", in: app)
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        try capture("device-status", in: app, anchors: ["connection-status": status])
        let pair = app.buttons["deviceSettings.pair"]
        reveal(pair, in: app)
        pair.tap()
        let pairingTitle = app.navigationBars["Connect a band"]
        XCTAssertTrue(pairingTitle.waitForExistence(timeout: 8))
        try capture("pair-band", in: app, anchors: ["navigation": pairingTitle])

        app.terminate()
        app.launchArguments.removeAll { $0 == "--trace-tab-navigation-pair-first" }
        app.launchArguments.append("--trace-tab-navigation-pair-relaunch")
        app.launch()
        selectTab("more", in: app)
        let sync = app.buttons["more.connectionSync"]
        reveal(sync, in: app)
        sync.tap()
        let syncTitle = app.navigationBars["Connection & Sync"]
        XCTAssertTrue(syncTitle.waitForExistence(timeout: 8))
        try capture("connection-sync", in: app, anchors: ["navigation": syncTitle])
    }

    func testTabNavigationTraceFreshLaunchSingleTap() {
        let app = launch(arguments: ["--trace-tab-navigation-fresh"])
        selectTab("more", in: app)
        XCTAssertTrue(app.buttons["more.connectionSync"].waitForExistence(timeout: 8),
                      "Single tap must open the actual More screen, not only its selected trait")
    }

    func testIsolatedDevicePresentationStates() throws {
        let app = launch(arguments: ["--preview-device-glyphs"])
        let title = app.staticTexts["deviceGlyphs.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "SAMPLE DEVICE PRESENTATION")

        let batteries = [("full", "100%"), ("normal", "65%"), ("low", "15%"),
                         ("critical", "6%"), ("zero", "0%"), ("charging", "37%"),
                         ("stale", "15% last"), ("missing", "—")]
        var batteryAnchors: [String: XCUIElement] = [:]
        for (name, expected) in batteries {
            let value = app.staticTexts["deviceGlyphs.battery." + name + ".value"]
            XCTAssertTrue(value.waitForExistence(timeout: 5))
            XCTAssertEqual(value.label, expected)
            XCTAssertTrue(app.frame.contains(value.frame), "Every battery state must be visible in its fixture")
            batteryAnchors[name] = value
        }
        try capture("device-battery-states", in: app, anchors: batteryAnchors)

        let connections = [("searching", "Searching nearby"), ("connecting", "Connecting"),
                           ("authenticating", "Authenticating"), ("ready", "Connected"),
                           ("syncing", "Synchronizing"), ("reconnecting", "Reconnecting"),
                           ("disconnected", "Disconnected"), ("permission", "Bluetooth permission denied")]
        reveal(element("deviceGlyphs.connection.permission", in: app), in: app, fullyVisible: true)
        var connectionAnchors: [String: XCUIElement] = [:]
        for (name, expected) in connections {
            let status = element("deviceGlyphs.connection." + name, in: app)
            XCTAssertTrue(status.exists)
            XCTAssertTrue(status.label.contains(expected), "Connection presentation must name its actual state")
            XCTAssertTrue(app.frame.contains(status.frame), "\(expected) must fit fully in the viewport")
            connectionAnchors[name] = status
        }
        try capture("device-connection-states", in: app, anchors: connectionAnchors)

        reveal(app.staticTexts["deviceGlyphs.refresh.sync"], in: app)
        var refreshAnchors: [String: XCUIElement] = [:]
        for (name, expected) in [("letter", "Letter"), ("pull", "Pull"), ("sync", "Syncing")] {
            let label = app.staticTexts["deviceGlyphs.refresh." + name]
            XCTAssertTrue(label.exists)
            XCTAssertEqual(label.label, expected)
            refreshAnchors[name] = label
        }
        try capture("refresh-sequence", in: app, anchors: refreshAnchors)
    }

    func testSettingsAndAppPreferencesShareAppearanceWithoutChangingPreferences() throws {
        let app = launch()
        selectTab("more", in: app)
        XCTAssertTrue(app.buttons["more.profile"].waitForExistence(timeout: 8),
                      "The More screen must actually open, not only report a selected tab")

        let settingsLink = app.buttons["more.healthActivitySettings"]
        reveal(settingsLink, in: app)
        XCTAssertGreaterThanOrEqual(settingsLink.frame.height, 44)
        settingsLink.tap()
        let settingsTitle = app.navigationBars["Settings"]
        XCTAssertTrue(settingsTitle.waitForExistence(timeout: 8))
        let settingsAppearance = element("settings.appearanceMode", in: app)
        XCTAssertTrue(settingsAppearance.waitForExistence(timeout: 8))
        for choice in ["System", "Dark", "Light"] {
            XCTAssertTrue(settingsAppearance.buttons[choice].exists)
        }
        let selectedSettingsTheme = settingsAppearance.buttons.matching(
            NSPredicate(format: "isSelected == true"))
        XCTAssertEqual(selectedSettingsTheme.count, 1)
        let initialTheme = selectedSettingsTheme.firstMatch.label
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        try capture("settings", in: app, anchors: ["navigation": settingsTitle,
                    "appearance": settingsAppearance])
        goBack(in: app)

        let preferencesLink = app.buttons["more.appPreferences"]
        reveal(preferencesLink, in: app)
        XCTAssertGreaterThanOrEqual(preferencesLink.frame.height, 44)
        preferencesLink.tap()
        let preferencesTitle = app.navigationBars["App Preferences"]
        XCTAssertTrue(preferencesTitle.waitForExistence(timeout: 8))
        let preferencesAppearance = app.segmentedControls.firstMatch
        XCTAssertTrue(preferencesAppearance.waitForExistence(timeout: 8))
        for choice in ["System", "Light", "Dark"] {
            XCTAssertTrue(preferencesAppearance.buttons[choice].exists)
        }
        let selectedPreferencesTheme = preferencesAppearance.buttons.matching(
            NSPredicate(format: "isSelected == true"))
        XCTAssertEqual(selectedPreferencesTheme.count, 1)
        XCTAssertEqual(selectedPreferencesTheme.firstMatch.label, initialTheme,
                       "Both settings routes must show the same stored appearance")
        let keepAwake = app.switches["Keep workout screen awake"]
        XCTAssertTrue(keepAwake.waitForExistence(timeout: 8))
        let initialKeepAwake = try XCTUnwrap(keepAwake.value as? String)
        try capture("app-preferences", in: app, anchors: ["navigation": preferencesTitle,
                    "appearance": preferencesAppearance, "keep-awake": keepAwake])

        // Navigation is read-only: do not toggle appearance, widget sharing,
        // research capture or a workout setting merely to take screenshots.
        goBack(in: app)
        // Do not begin scrolling the outgoing destination during the pop.
        guard preferencesTitle.waitForNonExistence(timeout: 8) else {
            XCTFail("App Preferences dismissal must return to More")
            return
        }
        assertHittable(app.buttons["tab.more"], "App Preferences dismissal must restore the More tab")
        // The restored scroll offset may be below the target. The generic
        // reveal helper only scrolls upward when the target has no AX frame.
        // Recover from a known top anchor before performing the same real tap.
        if !preferencesLink.isHittable {
            let scroll = app.scrollViews.firstMatch
            XCTAssertTrue(scroll.waitForExistence(timeout: 5))
            let profile = app.buttons["more.profile"]
            for _ in 0..<8 where !profile.isHittable && !preferencesLink.isHittable {
                scroll.swipeDown()
            }
            XCTAssertTrue(profile.isHittable || preferencesLink.isHittable,
                          "More root or App Preferences must be reachable after dismissal")
        }
        reveal(preferencesLink, in: app)
        preferencesLink.tap()
        XCTAssertTrue(preferencesTitle.waitForExistence(timeout: 8))
        XCTAssertTrue(keepAwake.waitForExistence(timeout: 8))
        XCTAssertEqual(keepAwake.value as? String, initialKeepAwake)
        XCTAssertEqual(selectedPreferencesTheme.firstMatch.label, initialTheme)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    func testFilesOptInTapGeometryRespectsCoachAndViewport() throws {
        let viewport = CGRect(x: 0, y: 0, width: 420, height: 912)
        // Exact synthetic Air failure attachment: the row was fully inside
        // the app viewport but the computed tap opened the Coach sheet.
        let failedRow = CGRect(x: 20, y: 824.7, width: 380, height: 60)
        let coach = CGRect(x: 348, y: 815, width: 61, height: 61)
        let tap = try XCTUnwrap(FilesOptInTapGeometry.point(in: failedRow))
        XCTAssertEqual(tap.x, 350, accuracy: 0.001)
        XCTAssertEqual(tap.y, 854.7, accuracy: 0.001)
        XCTAssertTrue(viewport.contains(failedRow))
        XCTAssertTrue(coach.contains(tap))
        XCTAssertFalse(FilesOptInTapGeometry.isClear(switchFrame: failedRow, viewport: viewport, coachFrame: coach))
        XCTAssertTrue(FilesOptInTapGeometry.isClear(switchFrame: failedRow.offsetBy(dx: 0, dy: -120),
                                                     viewport: viewport, coachFrame: coach))
        let leftCoach = CGRect(x: 20, y: 815, width: 61, height: 61)
        XCTAssertTrue(FilesOptInTapGeometry.isClear(switchFrame: failedRow, viewport: viewport, coachFrame: leftCoach))
        let nearEdgeCoach = CGRect(x: 353, y: 815, width: 61, height: 61)
        XCTAssertFalse(FilesOptInTapGeometry.isClear(switchFrame: failedRow, viewport: viewport, coachFrame: nearEdgeCoach))
        // A different viewport, no Coach, a non-intersecting Coach, clipped
        // row, empty frame, and narrow switch-only AX bounds stay distinct.
        let compactViewport = CGRect(x: 0, y: 0, width: 360, height: 780)
        let visibleRow = CGRect(x: 12, y: 400, width: 336, height: 48)
        let remoteCoach = CGRect(x: 285, y: 696, width: 60, height: 60)
        XCTAssertTrue(FilesOptInTapGeometry.isClear(switchFrame: visibleRow, viewport: compactViewport, coachFrame: nil))
        XCTAssertTrue(FilesOptInTapGeometry.isClear(switchFrame: visibleRow, viewport: compactViewport, coachFrame: remoteCoach))
        XCTAssertFalse(FilesOptInTapGeometry.isClear(switchFrame: visibleRow.offsetBy(dx: 0, dy: 350),
                                                     viewport: compactViewport, coachFrame: nil))
        XCTAssertFalse(FilesOptInTapGeometry.isClear(switchFrame: CGRect.zero, viewport: compactViewport, coachFrame: nil))
        XCTAssertFalse(FilesOptInTapGeometry.isClear(switchFrame: visibleRow, viewport: compactViewport, coachFrame: CGRect.zero))
        let narrow = CGRect(x: 270, y: 500, width: 51, height: 31)
        XCTAssertEqual(try XCTUnwrap(FilesOptInTapGeometry.point(in: narrow)).x, narrow.midX, accuracy: 0.001)
        XCTAssertTrue(FilesOptInTapGeometry.isClear(switchFrame: narrow, viewport: compactViewport, coachFrame: remoteCoach))
    }

    func testLocalFirstPrivacyDisclosureAndFilesConsentCancellation() {
        let app = launch()
        selectTab("more", in: app)

        let backupLink = app.buttons["more.backupRestore"]
        reveal(backupLink, in: app)
        backupLink.tap()
        let backupTitle = app.navigationBars["Backup & Restore"]
        XCTAssertTrue(backupTitle.waitForExistence(timeout: 8))

        let filesOption = app.switches["Open Save to Files after the next manual backup"]
        reveal(filesOption, in: app, fullyVisible: true)
        let coachButton = app.buttons["nav.aiCoach"]
        func switchTapIsClear(_ frame: CGRect) -> Bool {
            FilesOptInTapGeometry.isClear(switchFrame: frame, viewport: app.frame,
                                         coachFrame: coachButton.exists ? coachButton.frame : nil)
        }
        // The root Coach can cover the trailing point of an otherwise
        // hittable AX row. Move the row clear with bounded gutter drags
        // before making the single opt-in tap below.
        for _ in 0..<4 {
            let frame = filesOption.frame
            if filesOption.isHittable && switchTapIsClear(frame) { break }
            if !filesOption.isHittable || !app.frame.contains(frame) {
                reveal(filesOption, in: app, fullyVisible: true)
                continue
            }
            let scroll = app.scrollViews.firstMatch
            let container = scroll.exists ? scroll : app
            let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.78))
            let end = container.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.40))
            start.press(forDuration: 0.02, thenDragTo: end)
        }
        XCTAssertEqual(filesOption.value as? String, "0", "Files handoff must be off by default")
        XCTAssertTrue(filesOption.isEnabled, "Files opt-in must be enabled before a manual backup")
        // Air's native AX row was 380pt wide; its recorded computed tap
        // hit the label at x=210, not the trailing switch at x=350.
        // Tap the visible switch once. In the English LTR fixture its centre
        // is about 50pt from the row edge; a switch-only frame uses its centre.
        let switchFrame = filesOption.frame
        XCTAssertGreaterThan(switchFrame.width, 0)
        let trailingInset = min(switchFrame.width / 2, 50)
        XCTAssertTrue(filesOption.isHittable, "Files opt-in switch must be hittable")
        XCTAssertTrue(app.frame.contains(switchFrame), "Files opt-in switch must fit in the viewport")
        let clearTap = switchTapIsClear(switchFrame)
        XCTAssertTrue(clearTap, "Files opt-in tap must be clear of the Coach button")
        guard clearTap, filesOption.isHittable else { return }
        filesOption.coordinate(withNormalizedOffset: CGVector(
            dx: 1 - trailingInset / switchFrame.width, dy: 0.5)).tap()
        let optedIn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: filesOption)
        let optInResult = XCTWaiter.wait(for: [optedIn], timeout: 5)
        if optInResult != .completed {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Files opt-in failure - accessibility hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Files opt-in failure - synthetic screenshot"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        XCTAssertEqual(optInResult, .completed)

        let filesBackup = app.buttons["Create backup & open Files"]
        reveal(filesBackup, in: app)
        filesBackup.tap()
        let consentAlert = app.alerts["Export a private backup using Files?"]
        let consentTitle = consentAlert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@",
            "Export a private backup using Files?")).firstMatch
        XCTAssertTrue(consentTitle.waitForExistence(timeout: 8))
        XCTAssertTrue(consentAlert.exists, "Files consent must be an explicit modal alert")
        let disclosure = consentAlert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@",
            "The provider may upload this unencrypted health-data ZIP")).firstMatch
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertTrue(disclosure.label.contains("You choose the destination in the system picker"))
        XCTAssertTrue(disclosure.label.contains("STRAP will retain your local backup and cannot confirm remote upload"))
        XCTAssertTrue(consentAlert.buttons["Create backup & open Files"].exists)
        // Never confirm the export, create a backup, choose a provider or upload data.
        let cancel = consentAlert.buttons["Cancel"]
        assertHittable(cancel, "Files consent must be cancellable")
        cancel.tap()
        XCTAssertTrue(consentTitle.waitForNonExistence(timeout: 8))
        XCTAssertFalse(consentAlert.exists)
        let localBackup = app.buttons["Create backup ZIP"]
        reveal(localBackup, in: app)
        XCTAssertTrue(localBackup.isEnabled, "Cancelling must return to the local-only choice without starting a backup")
        // The preceding consent button is below the toggle in the form.
        for _ in 0..<5 where !filesOption.isHittable { app.swipeDown() }
        assertHittable(filesOption, "Files opt-in must be reachable after cancellation")
        XCTAssertEqual(filesOption.value as? String, "0", "Cancelling must reset Files opt-in")

        goBack(in: app)
        XCTAssertTrue(backupTitle.waitForNonExistence(timeout: 8))
        let aboutLink = app.buttons["more.appInformation"]
        reveal(aboutLink, in: app)
        aboutLink.tap()
        XCTAssertTrue(app.navigationBars["App Information"].waitForExistence(timeout: 8))
        let privacy = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@",
            "STRAP is an offline-capable")).firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 8))
        for statement in ["do not require a cloud service", "Data may leave your device",
                          "integrations you enable", "exports you choose", "manual and off by default",
                          "not app-encrypted", "cannot verify that upload"] {
            XCTAssertTrue(privacy.label.contains(statement), "Missing privacy disclosure: \(statement)")
        }
        XCTAssertFalse(privacy.label.contains("never sent"))
    }

    func testMoreAndDailyPlanningRoutes() throws {
        let app = launch()
        selectTab("humans", in: app)
        let streak = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "App-open streak:")).firstMatch
        XCTAssertTrue(streak.waitForExistence(timeout: 8))
        try capture("humans", in: app, anchors: ["tab": app.buttons["tab.humans"], "app-open-streak": streak])

        selectTab("more", in: app)
        let profileLink = app.buttons["more.profile"]
        XCTAssertTrue(profileLink.waitForExistence(timeout: 8))
        try capture("more", in: app, anchors: ["profile": profileLink, "tab": app.buttons["tab.more"]])
        profileLink.tap()
        let edit = app.buttons["profile.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        try capture("profile", in: app, anchors: ["edit": edit])
        goBack(in: app)

        let sleepPlanner = app.buttons["more.sleepPlanner"]
        reveal(sleepPlanner, in: app)
        sleepPlanner.tap()
        let bedtime = app.staticTexts["planner.bedtime"]
        XCTAssertTrue(bedtime.waitForExistence(timeout: 8))
        try capture("sleep-planner", in: app, anchors: ["bedtime": bedtime])
        goBack(in: app)

        let journal = app.buttons["more.journal"]
        reveal(journal, in: app)
        journal.tap()
        let date = app.staticTexts["journal.date"]
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        try capture("journal", in: app, anchors: ["check-in": app.buttons["Customize"], "journal-heading": date])
        goBack(in: app)

        let plan = app.buttons["more.trainingPlan"]
        reveal(plan, in: app)
        plan.tap()
        let outlook = app.staticTexts["Green — go hard if you planned it"]
        XCTAssertTrue(outlook.waitForExistence(timeout: 8))
        try capture("training-plan", in: app, anchors: ["outlook": outlook])
    }


    // The ordinary visual suite explicitly excludes this single method.
    // It is invoked once on a separate newly created simulator whose identity
    // the host verified before xcodebuild installed either app.
    func testManualStrengthRepeatOnDisposableSimulator() throws {
        #if DEBUG && targetEnvironment(simulator)
        try requireDisposableStrengthSimulator()
        executionTimeAllowance = 360
        let name = "Fixture Lift A"
        let sourceLabel = name + ", 2 sets · 16 reps · 960 kg"
        let repeatedLabel = name + ", 3 sets · 24 reps · 1440 kg"

        var app = launch()
        try openStrengthHistory(in: app)
        XCTAssertEqual(strengthRows(in: app).count, 0,
                       "The disposable archive must be genuinely empty before any save")
        try openStrengthDraft(in: app)
        try chooseStrengthKind("Weightlifting", in: app)
        let nameField = strengthNameField(kind: "Weightlifting", in: app)
        try strengthTap(nameField, in: app, scroll: app.scrollViews.firstMatch,
                        message: "The source name field must be reachable")
        nameField.firstMatch.typeText(name + "\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5),
                      "The name entry must finish before interacting with sets")
        try strengthTap(app.buttons.matching(identifier: "+ ADD SET"), in: app,
                        scroll: app.scrollViews.firstMatch, message: "Add the second source set")
        try assertStrengthDraft(kind: "Weightlifting", name: name, sets: 2, in: app)
        try closeStrengthDraft(save: true, in: app)
        let sourceID = try strengthRowID(label: sourceLabel, in: app)
        XCTAssertEqual(strengthRows(in: app).count, 1, "Only explicit Save creates the source row")

        // Cancel the confirmation: default type, name and sets remain intact.
        try openStrengthDraft(in: app)
        try assertStrengthDraft(kind: "Lift", name: nil, sets: 1, in: app)
        try chooseStrengthTemplate(sourceID, expand: true, confirm: false, in: app)
        try assertStrengthDraft(kind: "Lift", name: nil, sets: 1, in: app)

        // Confirming only fills a draft. Cancel the form and independently
        // relaunch: no second activity may have reached the durable archive.
        try chooseStrengthTemplate(sourceID, expand: false, confirm: true, in: app)
        try assertStrengthDraft(kind: "Weightlifting", name: name, sets: 2, in: app)
        try closeStrengthDraft(save: false, in: app)
        XCTAssertEqual(try strengthRowID(label: sourceLabel, in: app), sourceID)
        XCTAssertEqual(strengthRows(in: app).count, 1)
        app.terminate()
        app = launch()
        try openStrengthHistory(in: app)
        XCTAssertEqual(try strengthRowID(label: sourceLabel, in: app), sourceID)
        XCTAssertEqual(strengthRows(in: app).count, 1, "Cancelled draft must not appear after relaunch")

        // A new confirmed draft is editable. A third set changes its summary
        // while the previously persisted activity retains its own identity.
        try openStrengthDraft(in: app)
        try chooseStrengthTemplate(sourceID, expand: true, confirm: true, in: app)
        try assertStrengthDraft(kind: "Weightlifting", name: name, sets: 2, in: app)
        try strengthTap(app.buttons.matching(identifier: "+ ADD SET"), in: app,
                        scroll: app.scrollViews.firstMatch, message: "Edit the repeated draft")
        try assertStrengthDraft(kind: "Weightlifting", name: name, sets: 3, in: app)
        try closeStrengthDraft(save: true, in: app)
        let repeatID = try strengthRowID(label: repeatedLabel, in: app)
        XCTAssertNotEqual(repeatID, sourceID, "Repeat must save a new manual activity identity")
        XCTAssertEqual(try strengthRowID(label: sourceLabel, in: app), sourceID)
        XCTAssertEqual(strengthRows(in: app).count, 2)

        app.terminate()
        app = launch()
        try openStrengthHistory(in: app)
        XCTAssertEqual(try strengthRowID(label: sourceLabel, in: app), sourceID)
        XCTAssertEqual(try strengthRowID(label: repeatedLabel, in: app), repeatID)
        XCTAssertEqual(strengthRows(in: app).count, 2, "Both manual entries must survive relaunch, without duplication")
        #else
        XCTFail("Manual-strength acceptance is a DEBUG disposable-simulator test only")
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private enum StrengthAcceptanceFailure: Error { case admission, unreachable }

    private func requireDisposableStrengthSimulator() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let requested = environment["STRAP_STRENGTH_DISPOSABLE_UUID"],
              let expected = UUID(uuidString: requested),
              requested.caseInsensitiveCompare(expected.uuidString) == .orderedSame else {
            XCTFail("Missing or invalid host-verified disposable simulator identity")
            throw StrengthAcceptanceFailure.admission
        }

        // The marker is not self-authenticating. Independently qualify the
        // simulator runtime's actual device UUID and/or the runner's real
        // CoreSimulator sandbox path; contradictory observations fail closed.
        var observations = [UUID]()
        if let raw = environment["SIMULATOR_UDID"] {
            guard let actual = UUID(uuidString: raw),
                  raw.caseInsensitiveCompare(actual.uuidString) == .orderedSame else {
                XCTFail("Malformed simulator runtime identity")
                throw StrengthAcceptanceFailure.admission
            }
            observations.append(actual)
        }
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.pathComponents
        let candidates = home.indices.filter { i in
            i + 6 < home.count && home[i] == "CoreSimulator" && home[i + 1] == "Devices"
                && home[i + 3] == "data" && home[i + 4] == "Containers"
                && home[i + 5] == "Data" && home[i + 6] == "Application"
        }
        if !candidates.isEmpty {
            guard candidates.count == 1, let i = candidates.first, i + 7 == home.count - 1,
                  let actual = UUID(uuidString: home[i + 2]), UUID(uuidString: home[i + 7]) != nil else {
                XCTFail("Malformed simulator runner sandbox identity")
                throw StrengthAcceptanceFailure.admission
            }
            observations.append(actual)
        }
        guard !observations.isEmpty, observations.allSatisfy({ $0 == expected }) else {
            XCTFail("Disposable host marker did not match the actual simulator; no app was launched")
            throw StrengthAcceptanceFailure.admission
        }
    }

    private func strengthRows(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "manual.row."))
    }

    private func strengthHistoryScroll(in app: XCUIApplication) -> XCUIElement {
        // SwiftUI List can expose its scrolling container as a collection or
        // a table depending on the simulator's accessibility implementation.
        if app.collectionViews.firstMatch.exists { return app.collectionViews.firstMatch }
        return app.tables.firstMatch
    }

    private func strengthTap(_ query: XCUIElementQuery, in app: XCUIApplication,
                             scroll: XCUIElement? = nil, message: String) throws {
        let target = query.firstMatch
        if let scroll {
            guard scroll.exists else {
                XCTFail("Missing scrolling container: " + message)
                throw StrengthAcceptanceFailure.unreachable
            }
            func visible() -> Bool {
                guard query.count == 1, target.exists, target.isHittable else { return false }
                let r = target.frame
                let viewport = scroll.frame.intersection(app.frame)
                let bars = app.navigationBars
                let navBottom = bars.count == 1 && bars.firstMatch.exists
                    ? bars.firstMatch.frame.maxY : viewport.minY
                return !r.isNull && !r.isEmpty && !r.isInfinite &&
                    r.minX.isFinite && r.minY.isFinite && r.maxX.isFinite && r.maxY.isFinite &&
                    !viewport.isNull && !viewport.isEmpty && viewport.contains(r) && r.minY >= navBottom
            }
            // If a lazy view does not yet expose the target, first move
            // toward the top a bounded number of times; then reveal forward.
            // No repeated tap or coordinate-based action is permitted.
            for _ in 0..<3 {
                if visible() || target.exists { break }
                scroll.swipeDown()
            }
            for _ in 0..<12 {
                if visible() { break }
                let top = app.navigationBars.firstMatch.exists
                    ? app.navigationBars.firstMatch.frame.maxY : scroll.frame.minY
                if target.exists, target.frame.minY < max(top, scroll.frame.minY) {
                    scroll.swipeDown()
                } else {
                    scroll.swipeUp()
                }
            }
            guard visible() else {
                XCTFail("The unique control must be fully visible before tapping: " + message)
                throw StrengthAcceptanceFailure.unreachable
            }
        } else {
            guard target.waitForExistence(timeout: 8), query.count == 1 else {
                XCTFail("Missing or ambiguous control: " + message)
                throw StrengthAcceptanceFailure.unreachable
            }
            assertHittable(target, message)
            guard target.isHittable, app.frame.contains(target.frame) else {
                XCTFail("Control is not fully reachable: " + message)
                throw StrengthAcceptanceFailure.unreachable
            }
        }
        target.tap() // One semantic tap, never a coordinate or retry.
    }

    private func openStrengthHistory(in app: XCUIApplication) throws {
        selectTab("more", in: app)
        try strengthTap(app.buttons.matching(identifier: "more.dataImportExport"), in: app,
                        scroll: app.scrollViews.firstMatch, message: "Open Data Import & Export")
        XCTAssertTrue(app.navigationBars["Data Import & Export"].waitForExistence(timeout: 8))
        let history = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Manual Activity History & Merges"))
        try strengthTap(history, in: app, scroll: app.scrollViews.firstMatch,
                        message: "Open actual Manual Activity History & Merges")
        XCTAssertTrue(app.navigationBars["Manual activity history"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["manual.history.add"].waitForExistence(timeout: 5))
    }

    private func openStrengthDraft(in app: XCUIApplication) throws {
        try strengthTap(app.buttons.matching(identifier: "manual.history.add"), in: app,
                        message: "Open actual Add entry form")
        XCTAssertTrue(app.navigationBars["ADD ACTIVITY"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["manual.activityPicker"].waitForExistence(timeout: 5))
    }

    private func closeStrengthDraft(save: Bool, in app: XCUIApplication) throws {
        let title = app.navigationBars["ADD ACTIVITY"]
        try strengthTap(title.buttons.matching(identifier: save ? "Save" : "Cancel"), in: app,
                        message: save ? "Explicitly save a new manual entry" : "Cancel only the unsaved draft")
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["manual.history.add"].waitForExistence(timeout: 8))
    }

    private func chooseStrengthKind(_ name: String, in app: XCUIApplication) throws {
        try strengthTap(app.buttons.matching(identifier: "manual.activityPicker"), in: app,
                        scroll: app.scrollViews.firstMatch, message: "Choose a nondefault strength type")
        let search = app.textFields.matching(identifier: "manual.activitySearch")
        try strengthTap(search, in: app, scroll: app.scrollViews.firstMatch,
                        message: "Search actual activity choices")
        search.firstMatch.typeText(name)
        let option = app.buttons.matching(NSPredicate(format: "label == %@", name))
        try strengthTap(option, in: app, message: "Select the unique " + name + " choice")
        XCTAssertTrue(app.navigationBars["SELECT ACTIVITY"].waitForNonExistence(timeout: 8))
    }

    private func strengthNameField(kind: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.textFields.matching(NSPredicate(format: "placeholderValue == %@ OR label == %@", kind, kind))
    }

    private func assertStrengthDraft(kind: String, name: String?, sets: Int, in app: XCUIApplication) throws {
        let picker = app.buttons["manual.activityPicker"]
        XCTAssertTrue(picker.exists)
        XCTAssertTrue(picker.label.contains(kind), "The exact selected strength type must be preserved")
        let names = strengthNameField(kind: kind, in: app)
        XCTAssertEqual(names.count, 1)
        let actualName = names.firstMatch.value as? String
        if let name { XCTAssertEqual(actualName, name) }
        else { XCTAssertTrue(actualName == "" || actualName == kind, "The default draft name remains empty") }

        let volume = "\(sets) sets · \(8 * sets) reps · \((8 * 60) * sets) kg total volume"
        let total = app.staticTexts[volume]
        let scroll = app.scrollViews.firstMatch
        guard scroll.exists else { throw StrengthAcceptanceFailure.unreachable }
        // Scroll without tapping any set or changing a value. Require the
        // actual total label below the sheet bar, not merely an AX match.
        for _ in 0..<12 {
            let viewport = scroll.frame.intersection(app.frame)
            let top = app.navigationBars["ADD ACTIVITY"].frame.maxY
            if total.exists, viewport.contains(total.frame), total.frame.minY >= top { break }
            if total.exists, total.frame.minY < top { scroll.swipeDown() }
            else { scroll.swipeUp() }
        }
        XCTAssertTrue(total.exists, "Exact set count, repetitions and volume must match")
        XCTAssertTrue(scroll.frame.intersection(app.frame).contains(total.frame))
        XCTAssertGreaterThanOrEqual(total.frame.minY, app.navigationBars["ADD ACTIVITY"].frame.maxY)
        let fields = app.textFields.matching(NSPredicate(format: "placeholderValue == %@ OR label == %@", "kg", "kg"))
        XCTAssertEqual(fields.count, sets, "Each set retains its own explicit load field")
        for field in fields.allElementsBoundByIndex {
            XCTAssertEqual(field.value as? String, "60", "The copied source load is 60 kg, not a measurement")
        }
        XCTAssertTrue(app.navigationBars["ADD ACTIVITY"].buttons["Save"].isEnabled)
    }

    private func chooseStrengthTemplate(_ sourceID: String, expand: Bool, confirm: Bool, in app: XCUIApplication) throws {
        let template = app.buttons.matching(identifier: "manual.strengthRepeat.template." + sourceID)
        // The actual form starts collapsed; cancelling the confirmation does
        // not close it. Do not toggle based on an offscreen AX observation.
        if expand {
            let group = app.buttons.matching(NSPredicate(format: "label == %@", "Repeat a previous strength log"))
            try strengthTap(group, in: app, scroll: app.scrollViews.firstMatch,
                            message: "Expand the actual repeat-strength disclosure")
        }
        try strengthTap(template, in: app, scroll: app.scrollViews.firstMatch,
                        message: "Select the template bound to the original saved activity")
        let action = app.buttons["Use as starting point"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        // Match only the modal container that actually exposes this action,
        // never the underlying form's separately named Cancel button.
        let sheets = app.sheets.containing(.button, identifier: "Use as starting point")
        let alerts = app.alerts.containing(.button, identifier: "Use as starting point")
        guard sheets.count + alerts.count == 1 else {
            XCTFail("Confirmation must expose one identifiable modal container")
            throw StrengthAcceptanceFailure.unreachable
        }
        let dialog = sheets.count == 1 ? sheets.firstMatch : alerts.firstMatch
        let apply = dialog.buttons.matching(identifier: "Use as starting point")
        XCTAssertEqual(apply.count, 1, "No activity may be copied without the real confirmation")
        try strengthTap(confirm ? apply : dialog.buttons.matching(identifier: "Cancel"),
                        in: app, message: confirm ? "Confirm editable starting values" : "Cancel confirmation")
        XCTAssertTrue(action.waitForNonExistence(timeout: 5))
    }

    private func strengthRowID(label: String, in app: XCUIApplication) throws -> String {
        let matches = strengthRows(in: app).matching(NSPredicate(format: "label == %@", label))
        let row = matches.firstMatch
        let list = strengthHistoryScroll(in: app)
        guard list.exists else { throw StrengthAcceptanceFailure.unreachable }
        // This is a read-only reveal, not a selection toggle.
        for _ in 0..<6 {
            if matches.count == 1, row.exists, row.isHittable { break }
            if row.exists, row.frame.minY < app.navigationBars["Manual activity history"].frame.maxY {
                list.swipeDown()
            } else {
                list.swipeUp()
            }
        }
        XCTAssertEqual(matches.count, 1, "Exactly one saved row must have the expected label")
        XCTAssertTrue(row.exists)
        let prefix = "manual.row."
        XCTAssertTrue(row.identifier.hasPrefix(prefix))
        let value = String(row.identifier.dropFirst(prefix.count))
        _ = try XCTUnwrap(UUID(uuidString: value))
        return value
    }
    #endif

    private func launch(preview: Bool = true, arguments: [String] = [], timeZone: String = "UTC") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--visual-capture", "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US"]
        app.launchArguments.append(preview ? "--design-preview" : "--no-design-preview")
        app.launchArguments += arguments
        app.launchEnvironment["TZ"] = timeZone
        app.launch()
        if preview { XCTAssertTrue(app.buttons["nav.aiCoach"].waitForExistence(timeout: 15)) }
        return app
    }

    private func assertReferenceDetailRing(_ ring: XCUIElement, in app: XCUIApplication,
                                           file: StaticString = #filePath, line: UInt = #line) {
        let expected = 260 * min(1, max(0, (app.frame.width - 32) / 408))
        XCTAssertEqual(ring.frame.width, expected, accuracy: 2, file: file, line: line)
        XCTAssertEqual(ring.frame.height, expected, accuracy: 2, file: file, line: line)
        XCTAssertTrue(app.frame.contains(ring.frame), file: file, line: line)
    }

    private func homeAnchors(in app: XCUIApplication) -> [String: XCUIElement] {
        ["device": app.buttons["home.deviceSettings"],
         "sleep": app.buttons["home.score.sleep"], "recovery": app.buttons["home.score.recovery"],
         "strain": app.buttons["home.score.strain"]]
    }

    private func assertHealthHeadingFits(_ title: XCUIElement, expected: String, font: UIFont,
                                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(title.label, expected, file: file, line: line)
        // Measure with the app's 10-point Proxima Nova Bold and 0.6-point tracking.
        // One point covers fractional glyph bounds and trailing-kern differences
        // between UIKit measurement and SwiftUI accessibility frames.
        let tolerance: CGFloat = 1
        let text = NSAttributedString(string: expected, attributes: [
            .font: font, .kern: 0.6
        ])
        let required = text.boundingRect(
            with: CGSize(width: title.frame.width + tolerance, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        XCTAssertLessThanOrEqual(required.width, title.frame.width + tolerance,
                                "The complete heading must fit horizontally", file: file, line: line)
        XCTAssertLessThanOrEqual(required.height, title.frame.height + tolerance,
                                "The complete heading must fit vertically", file: file, line: line)
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.buttons["tab." + name]
        // Existence alone can precede safe-area layout or launch transitions.
        // Use the original readiness budget; do not retry a failed user tap.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard tab.exists, tab.isHittable else { return false }
            let frame = tab.frame
            return !frame.isEmpty && app.frame.contains(frame)
        }, object: tab)
        let readiness = XCTWaiter.wait(for: [ready], timeout: 12)
        guard readiness == .completed else {
            attachTabFailureEvidence(name, stage: "not hittable", in: app)
            XCTFail("Tab \(name) must be visible and hittable before navigation: \(readiness)")
            return
        }

        tab.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: tab)
        let selection = XCTWaiter.wait(for: [selected], timeout: 8)
        if selection != .completed {
            attachTabFailureEvidence(name, stage: "selection did not change after tap", in: app)
        }
        XCTAssertEqual(selection, .completed, "Tab \(name) must become selected after a single tap")
    }

    private func attachTabFailureEvidence(_ name: String, stage: String, in app: XCUIApplication) {
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Tab \(name) - \(stage) - accessibility hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Tab \(name) - \(stage) - screenshot"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    /// Position the heading and both measured rows together inside the actual
    /// scrollable viewport, excluding the sticky Home header and floating tabs.
    /// All geometry assertions and the capture's required anchors remain intact.
    private func revealDashboardGroup(heading: XCUIElement, hrv: XCUIElement,
                                      rhr: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let anchors = [heading, hrv, rhr]
        let header = [app.staticTexts["home.today"], app.buttons["home.deviceSettings"],
                      element("home.compact.sleep", in: app)]
        let navigation = [app.buttons["tab.more"], app.buttons["nav.aiCoach"]]

        for _ in 0..<10 {
            let scrollFrame = scroll.frame
            let viewport = app.frame.intersection(scrollFrame)
            guard !viewport.isNull, !viewport.isEmpty else {
                XCTFail("Dashboard scroll viewport is unavailable")
                return
            }

            let headerBottom = header.filter { $0.exists && !$0.frame.isEmpty }
                .map { $0.frame.maxY }.max() ?? viewport.minY
            let navigationTop = navigation.filter { $0.exists && !$0.frame.isEmpty }
                .map { $0.frame.minY }.min() ?? viewport.maxY
            let top = max(viewport.minY, headerBottom) + 8
            let bottom = min(viewport.maxY, navigationTop) - 8
            guard bottom > top else {
                XCTFail("Dashboard has no unobstructed viewport")
                return
            }
            let visible = CGRect(x: viewport.minX, y: top, width: viewport.width, height: bottom - top)
            let frames = anchors.map { $0.frame }
            guard anchors.allSatisfy({ $0.exists }),
                  frames.allSatisfy({ !$0.isEmpty && !$0.isNull }) else {
                XCTFail("Dashboard heading and both metric rows must exist")
                return
            }
            let group = frames.reduce(CGRect.null) { $0.union($1) }
            guard group.height <= visible.height, group.width <= visible.width else {
                XCTFail("Dashboard heading, HRV and RHR must fit together above the floating navigation")
                return
            }
            if visible.contains(group), hrv.isHittable, rhr.isHittable { return }

            // Drag toward the center of the available area, using the same
            // noninteractive left gutter as the ordinary reveal helper.
            let limit = visible.height * 0.42
            let desired = visible.midY - group.midY
            let shift = max(-limit, min(limit, desired))
            guard abs(shift) >= 1 else { break }
            let delta = abs(shift) < 20 ? (shift < 0 ? CGFloat(-20) : CGFloat(20)) : shift
            let startY = visible.midY - delta / 2
            let endY = visible.midY + delta / 2
            let start = scroll.coordinate(withNormalizedOffset: CGVector(
                dx: 0.08, dy: (startY - scrollFrame.minY) / scrollFrame.height))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(
                dx: 0.08, dy: (endY - scrollFrame.minY) / scrollFrame.height))
            start.press(forDuration: 0.02, thenDragTo: end)
        }

        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Dashboard group visibility failure - accessibility hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Dashboard group visibility failure - screenshot"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTFail("Dashboard heading, HRV and RHR must be fully visible together before capture")
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, fullyVisible: Bool = false) {
        let topSafeEdge = app.frame.minY + 110
        var lastMinY: CGFloat?
        var stalledCount = 0
        for _ in 0..<14 {
            let exists = element.exists
            let hittable = exists && element.isHittable
            let frame = exists ? element.frame : .zero
            let visible = hittable && (!fullyVisible || app.frame.contains(frame))
            if visible { break }

            let scroll = app.scrollViews.firstMatch
            let container = scroll.exists ? scroll : app
            if exists, !frame.isEmpty, frame.minY < topSafeEdge {
                let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.35))
                let end = container.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.73))
                start.press(forDuration: 0.02, thenDragTo: end)
                stalledCount = 0
                lastMinY = frame.minY
            } else {
                if let prev = lastMinY, exists, !frame.isEmpty, abs(frame.minY - prev) < 8 {
                    stalledCount += 1
                } else {
                    stalledCount = 0
                }
                lastMinY = (exists && !frame.isEmpty) ? frame.minY : nil

                if stalledCount >= 2 {
                    // Fallback to standard scroll swipe if an interactive subview intercepted gutter drag.
                    container.swipeUp()
                } else {
                    // Drag along the left margin gutter (`dx = 0.08`) so interactive chart plots
                    // (`SleepTimePlot`) and bottom-right floating controls are never intercepted.
                    let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.78))
                    let end = container.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.40))
                    start.press(forDuration: 0.02, thenDragTo: end)
                }
            }
        }
        XCTAssertTrue(element.isHittable, "\(element) must be reachable in the scroll view")
        if fullyVisible {
            XCTAssertTrue(app.frame.contains(element.frame), "\(element) must fit fully in the viewport")
        }
    }

    private func assertHittable(_ element: XCUIElement, _ message: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let reachable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [reachable], timeout: 5), .completed, message, file: file, line: line)
    }

    private func goBack(in app: XCUIApplication) {
        let button = app.navigationBars.firstMatch.buttons.firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
    }

    private func capture(_ id: String, in app: XCUIApplication, anchors: [String: XCUIElement]) throws {
        let viewport = app.frame
        var frames: [String: [CGFloat]] = [:]
        for (name, anchor) in anchors {
            XCTAssertTrue(anchor.waitForExistence(timeout: 5), "Missing \(id) geometry anchor \(name)")
            let frame = anchor.frame
            XCTAssertTrue(!frame.isEmpty && viewport.intersects(frame), "Offscreen \(id) geometry anchor \(name)")
            frames[name] = [frame.minX - viewport.minX, frame.minY - viewport.minY, frame.width, frame.height]
        }
        let geometry = Geometry(viewportPoints: [viewport.width, viewport.height], anchors: frames)
        let url = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
            .appendingPathComponent("STRAPVisualCapture", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let screenshot = app.screenshot()
        try screenshot.pngRepresentation.write(to: url.appendingPathComponent(id + ".png"), options: .atomic)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(geometry).write(to: url.appendingPathComponent(id + ".json"), options: .atomic)
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "STRAP fixture " + id
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
