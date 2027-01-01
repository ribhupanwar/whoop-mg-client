import XCTest

final class MoreSettingsLayoutTests: XCTestCase {
    func testFirmwareLabNavigationFromMore() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--design-preview"]
        app.launch()

        let more = app.buttons["tab.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let device = app.buttons["more.deviceSettings"]
        XCTAssertTrue(device.waitForExistence(timeout: 10))
        for _ in 0..<3 where !device.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(device.isHittable)
        device.tap()

        let advanced = app.buttons["ADVANCED"]
        XCTAssertTrue(advanced.waitForExistence(timeout: 10))
        advanced.tap()

        let firmwareCheck = app.buttons["deviceSettings.firmwareCheck"]
        for _ in 0..<5 where !firmwareCheck.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(firmwareCheck.isHittable)
        XCTAssertGreaterThanOrEqual(firmwareCheck.frame.height, 44)
        firmwareCheck.tap()
        let firmwarePage = app.navigationBars["FIRMWARE CHECK"]
        XCTAssertTrue(firmwarePage.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["CURRENT FIRMWARE"].exists)
        XCTAssertTrue(app.staticTexts["LATEST PUBLIC RELEASE"].exists)
        XCTAssertTrue(app.buttons["deviceSettings.checkPublicFirmwareRelease"].exists)
        XCTAssertTrue(app.staticTexts["Not checked"].exists)
        XCTAssertTrue(app.staticTexts["deviceSettings.firmwareAvailability"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "INSTALL FIRMWARE")).firstMatch.exists)
        let check = XCTAttachment(screenshot: app.screenshot())
        check.name = "Firmware check — optional public lookup, never device eligibility"
        check.lifetime = .keepAlways
        add(check)

        let preview = app.buttons["firmwareUpdate.preview"]
        for _ in 0..<6 where !preview.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(preview.isHittable)
        preview.tap()
        let previewPage = app.navigationBars["UPDATE PREVIEW"]
        XCTAssertTrue(previewPage.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["firmwarePreview.disclaimer"].exists)
        let phase = app.staticTexts["firmwarePreview.phase"]
        XCTAssertEqual(phase.label, "PREPARE UPDATE")
        func tapPreview(_ identifier: String) {
            let button = app.buttons[identifier]
            for _ in 0..<4 where !button.isHittable { app.scrollViews.firstMatch.swipeUp() }
            XCTAssertTrue(button.isHittable, identifier)
            button.tap()
        }
        tapPreview("firmwarePreview.next")
        XCTAssertEqual(phase.label, "DOWNLOADING FIRMWARE")
        tapPreview("firmwarePreview.interruption")
        XCTAssertEqual(phase.label, "UPDATE INTERRUPTED")
        XCTAssertFalse(app.buttons["firmwarePreview.next"].exists)
        tapPreview("firmwarePreview.reset")
        for _ in 0..<3 { tapPreview("firmwarePreview.next") }
        XCTAssertEqual(phase.label, "UPDATING DEVICE")
        let transfer = XCTAttachment(screenshot: app.screenshot())
        transfer.name = "Firmware layout preview — transfer (not live)"
        transfer.lifetime = .keepAlways
        add(transfer)
        tapPreview("firmwarePreview.unknown")
        XCTAssertEqual(phase.label, "INSTALLATION OUTCOME UNKNOWN")
        XCTAssertFalse(app.buttons["firmwarePreview.next"].exists)
        tapPreview("firmwarePreview.reset")
        for _ in 0..<5 { tapPreview("firmwarePreview.next") }
        XCTAssertEqual(phase.label, "UPDATE COMPLETE")
        XCTAssertTrue(app.staticTexts["firmwarePreview.disclaimer"].exists)
        XCTAssertFalse(app.buttons["firmwarePreview.next"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "INSTALL FIRMWARE")).firstMatch.exists)
        let completion = XCTAttachment(screenshot: app.screenshot())
        completion.name = "Firmware layout preview — completion (not live)"
        completion.lifetime = .keepAlways
        add(completion)
        previewPage.buttons.firstMatch.tap()
        XCTAssertTrue(firmwarePage.waitForExistence(timeout: 10))
        firmwarePage.buttons.firstMatch.tap()
        XCTAssertTrue(advanced.waitForExistence(timeout: 10))

        let firmware = app.buttons["deviceSettings.firmwareLab"]
        for _ in 0..<9 where !firmware.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(firmware.exists)
        XCTAssertTrue(firmware.isHittable)
        XCTAssertGreaterThanOrEqual(firmware.frame.height, 44)
        let settings = XCTAttachment(screenshot: app.screenshot())
        settings.name = "Device advanced settings and Firmware Lab navigation"
        settings.lifetime = .keepAlways
        add(settings)
        firmware.tap()

        XCTAssertTrue(app.navigationBars["FIRMWARE LAB"].waitForExistence(timeout: 10))
        let choose = app.buttons["firmwareLab.chooseImage"]
        for _ in 0..<3 where !choose.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(choose.isHittable)
        XCTAssertGreaterThanOrEqual(choose.frame.height, 44)
        // No install action: the disabled hardware section is informational.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "INSTALL FIRMWARE")).firstMatch.exists)
        let lab = XCTAttachment(screenshot: app.screenshot())
        lab.name = "Firmware Lab read-only inspection layout"
        lab.lifetime = .keepAlways
        add(lab)
    }
}
