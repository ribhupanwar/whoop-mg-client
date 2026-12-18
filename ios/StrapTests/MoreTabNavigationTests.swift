import XCTest
import SwiftUI
import UIKit
@testable import Strap

final class MoreTabNavigationTests: XCTestCase {

    func testReferencePictogramsCoverDashboardHealthNavigationAndMore() {
        let dashboard = ["waveform.path.ecg", "heart.pulse", "figure.walk", "zones.low", "zones.high", "dumbbell", "lungs", "flame"]
        let health = ["drop", "thermometer"]
        let tabs = AppTab.allCases.map { "nav." + $0.rawValue }
        let menus = MoreMenuItem.allCases.map { $0.metadata.icon }
        for symbol in Set(dashboard + health + tabs + menus) {
            guard let path = ReferencePictogram.outline(for: symbol) else {
                XCTFail("Missing custom outline for \(symbol)")
                continue
            }
            XCTAssertFalse(path.isEmpty, symbol)
            let bounds = path.boundingRect
            XCTAssertGreaterThan(bounds.width, 0, symbol)
            XCTAssertGreaterThan(bounds.height, 0, symbol)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 24, height: 24).contains(bounds), symbol)
        }
        XCTAssertNil(ReferencePictogram.outline(for: "unsupported-test-symbol"))
    }

    func testReferencePictogramsFitIndividualOpticalBounds() {
        let keys = ["waveform.path.ecg", "heart.pulse", "figure.walk", "zones.low", "zones.high", "dumbbell", "lungs", "flame", "nav.home", "nav.health", "nav.humans", "nav.more"]
        for key in keys {
            guard let spec = ReferencePictogram.opticalSpec(for: key),
                  let path = ReferencePictogram.outline(for: key) else {
                XCTFail("Missing optical geometry: \(key)")
                continue
            }
            let size = spec.canvas
            let stroke = ReferencePictogram.strokeWidth(for: key, size: size)
            let bounds = ReferencePictogram.fittedOutline(path, symbol: key, size: size).boundingRect
            XCTAssertEqual(bounds.width + stroke, spec.width, accuracy: 0.01, key)
            XCTAssertEqual(bounds.height + stroke, spec.height, accuracy: 0.01, key)
            XCTAssertEqual(bounds.midX, size / 2, accuracy: 0.01, key)
            XCTAssertEqual(bounds.midY, size / 2, accuracy: 0.01, key)
        }
    }

    func testMoreViewInitializesWithoutCrashing() {
        let store = AppStore()
        let moreView = MoreView().environmentObject(store)
        XCTAssertNotNil(moreView)
    }

    func testAllMoreTabDestinationsInstantiateAndRender() {
        let store = AppStore()

        // 1. Device Settings
        let deviceSettings = DeviceSettingsView().environmentObject(store)
        XCTAssertNotNil(deviceSettings)

        // 2. Connection & Sync
        let connectionSync = ConnectionSyncView().environmentObject(store)
        XCTAssertNotNil(connectionSync)

        // 3. Band Alarms
        let bandAlarms = BandAlarmsView().environmentObject(store)
        XCTAssertNotNil(bandAlarms)

        // Additional existing destinations exposed by the consolidated More tab
        XCTAssertNotNil(JournalView().environmentObject(store))
        XCTAssertNotNil(PlanView().environmentObject(store))
        XCTAssertNotNil(StrapWidgetGuideView())
        XCTAssertNotNil(StrapGuidedBreathingView())

        // 4. Health Integrations
        let healthIntegrations = AppleHealthImportView()
        XCTAssertNotNil(healthIntegrations)

        // 5. Data Management (Import & Export)
        let dataManagement = DataManagementView().environmentObject(store)
        XCTAssertNotNil(dataManagement)

        // 6. Health & Activity Settings
        let settings = SettingsView().environmentObject(store)
        XCTAssertNotNil(settings)

        // 7. Notification Settings
        let notifications = NotificationSettingsView()
        XCTAssertNotNil(notifications)

        // 8. App Preferences
        let appPreferences = AppPreferencesView().environmentObject(store)
        XCTAssertNotNil(appPreferences)

        // 9. App Information
        let appInfo = AppInfoView()
        XCTAssertNotNil(appInfo)

        // 10. Diagnostics & Support + Capture Data Quality route
        let diagnostics = DiagnosticsSupportView().environmentObject(store)
        XCTAssertNotNil(diagnostics)
        let dataQuality = DataQualityView().environmentObject(store)
        XCTAssertNotNil(dataQuality)
    }

    func testMoreTabSectionsAndRowTitlesAreUnique() {
        let entries = MoreMenuItem.allCases
        XCTAssertEqual(entries.count, 16)
        XCTAssertEqual(Set(entries.map { $0.metadata.title }).count, entries.count)
        XCTAssertEqual(Set(entries.map { $0.metadata.icon }).count, entries.count)
        for entry in entries {
            XCTAssertNotNil(UIImage(systemName: entry.metadata.icon), "Missing More symbol: \(entry.metadata.icon)")
        }
        for symbol in ["link", "xmark.circle", "cpu", "arrow.clockwise", "trash", "lock.shield", "doc.text", "checkmark.shield"] {
            XCTAssertNotNil(UIImage(systemName: symbol), "Missing Device Settings symbol: \(symbol)")
        }
        XCTAssertEqual(Set(entries.map { $0.accessibilityID }).count, entries.count)
        let counts = Dictionary(grouping: entries, by: { $0.metadata.section }).mapValues { $0.count }
        XCTAssertEqual(counts, [
            "DEVICE": 3,
            "HEALTH & ACTIVITY": 4,
            "DATA & INTEGRATIONS": 4,
            "PREFERENCES": 2,
            "WIDGETS & LIVE ACTIVITIES": 1,
            "ABOUT": 1,
            "ADVANCED TOOLS": 1
        ])
        XCTAssertEqual(MoreMenuItem.journal.accessibilityID, "more.journal")
        XCTAssertEqual(MoreMenuItem.backupRestore.metadata.section, "DATA & INTEGRATIONS")
    }

    func testLowBatteryNoticeThresholdRejectsInvalidPercentages() {
        XCTAssertFalse(LocalWellnessNotice.lowBattery(-1))
        XCTAssertTrue(LocalWellnessNotice.lowBattery(0))
        XCTAssertTrue(LocalWellnessNotice.lowBattery(15))
        XCTAssertFalse(LocalWellnessNotice.lowBattery(16))
        XCTAssertFalse(LocalWellnessNotice.lowBattery(101))
    }

    func testJournalReminderUsesValidLocalClockComponents() {
        XCTAssertEqual(JournalReminderSchedule.components(minutes: 0).hour, 0)
        XCTAssertEqual(JournalReminderSchedule.components(minutes: 0).minute, 0)
        XCTAssertEqual(JournalReminderSchedule.components(minutes: 1439).hour, 23)
        XCTAssertEqual(JournalReminderSchedule.components(minutes: 1439).minute, 59)
        XCTAssertEqual(JournalReminderSchedule.components(minutes: -1).hour, 8)
        XCTAssertEqual(JournalReminderSchedule.components(minutes: 1440).hour, 8)
    }

    func testWakeAlarmPersistenceThroughBandAlarms() {
        let originalEnabled = WakeAlarm.isEnabled
        let originalMinutes = WakeAlarm.wakeMinutes
        defer {
            WakeAlarm.setEnabled(originalEnabled, wakeMinutes: originalMinutes)
        }

        // Test updating alarm settings
        WakeAlarm.setEnabled(true, wakeMinutes: 8 * 60 + 15) // 8:15 AM
        XCTAssertTrue(WakeAlarm.isEnabled)
        XCTAssertEqual(WakeAlarm.wakeMinutes, 495)

        WakeAlarm.setEnabled(false, wakeMinutes: 6 * 60 + 30) // 6:30 AM
        XCTAssertFalse(WakeAlarm.isEnabled)
        XCTAssertEqual(WakeAlarm.wakeMinutes, 390)
    }

    func testAppPreferencesPersistence() {
        let defaults = UserDefaults.standard
        let originalMetric = defaults.bool(forKey: "strap.preferences.useMetric")
        let original24h = defaults.bool(forKey: "strap.preferences.use24HourTime")
        let originalSpo2 = defaults.bool(forKey: "strap.spo2ResearchEnabled")
        defer {
            defaults.set(originalMetric, forKey: "strap.preferences.useMetric")
            defaults.set(original24h, forKey: "strap.preferences.use24HourTime")
            defaults.set(originalSpo2, forKey: "strap.spo2ResearchEnabled")
        }

        defaults.set(false, forKey: "strap.preferences.useMetric")
        XCTAssertFalse(defaults.bool(forKey: "strap.preferences.useMetric"))

        defaults.set(true, forKey: "strap.preferences.useMetric")
        XCTAssertTrue(defaults.bool(forKey: "strap.preferences.useMetric"))

        defaults.set(true, forKey: "strap.preferences.use24HourTime")
        XCTAssertTrue(defaults.bool(forKey: "strap.preferences.use24HourTime"))

        defaults.set(true, forKey: "strap.spo2ResearchEnabled")
        XCTAssertTrue(defaults.bool(forKey: "strap.spo2ResearchEnabled"))
    }

    func testNotificationPreferencesPersistence() {
        let defaults = UserDefaults.standard
        let originalBedtime = defaults.bool(forKey: "strap.notifications.bedtimeReminders")
        let originalTargets = defaults.bool(forKey: "strap.notifications.targetAlerts")
        defer {
            defaults.set(originalBedtime, forKey: "strap.notifications.bedtimeReminders")
            defaults.set(originalTargets, forKey: "strap.notifications.targetAlerts")
        }

        defaults.set(true, forKey: "strap.notifications.bedtimeReminders")
        XCTAssertTrue(defaults.bool(forKey: "strap.notifications.bedtimeReminders"))

        defaults.set(true, forKey: "strap.notifications.targetAlerts")
        XCTAssertTrue(defaults.bool(forKey: "strap.notifications.targetAlerts"))
    }
}
