import XCTest

final class DuoReaderUITests: XCTestCase {
    func testKeyEntryIsPrivateAndCannotStartFromAnEmptyField() {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoRealtimeReplay", "-DuoRequireKey", "-DuoBothDisplays",
                               "-settings.engine", "openai-realtime"]
        app.launch()
        XCTAssertTrue(app.secureTextFields["duo.key"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["duo.saveKey"].isEnabled)
        XCTAssertFalse(app.otherElements["duo.partner"].exists)
        XCTAssertFalse(app.buttons["duo.coverUnavailable"].exists)
    }

    func testSonioxReplayRefusesOpenAISetupBeforeSharing() {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoRealtimeReplay", "-DuoRequireKey", "-DuoBothDisplays",
                               "-settings.engine", "soniox"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Gerätetest · Konfiguration prüfen"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.secureTextFields["duo.key"].exists)
        XCTAssertFalse(app.otherElements["duo.partner"].exists)
        XCTAssertFalse(app.buttons["duo.coverUnavailable"].exists)
    }

    func testBothReadersSurviveRotationAndLargeType() {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoDemo", "-DuoStill", "11",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let home = app.otherElements["duo.home"]
        let partner = app.otherElements["duo.partner"]
        defer { XCUIDevice.shared.orientation = .portrait }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(home.waitForExistence(timeout: 5))
            XCTAssertTrue(partner.exists)
            for (panel, line) in [(home, "Natürlich. Möchten Sie einen Beleg?"),
                                  (partner, "Of course. Would you like a receipt?")] {
                XCTAssertTrue(panel.descendants(matching: .any)
                    .matching(NSPredicate(format: "label CONTAINS %@", line)).firstMatch.exists)
            }
            XCTAssertEqual(partner.buttons.count, 0)
        }
    }

    func testTabletopEntrySharesOnlyNewSpeechAndReturnsToOwner() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeed", "YES",
                               "-settings.homeLang", "de", "-settings.partnerLang", "en"]
        app.launch()
        let landingPartner = app.otherElements["duo.partner"]
        XCTAssertTrue(landingPartner.waitForExistence(timeout: 5))
        XCTAssertTrue(landingPartner.staticTexts["Waiting for conversation"].exists)
        XCTAssertTrue(app.otherElements["duo.home"].exists)
        app.buttons["Fertig"].tap()
        app.buttons["Einstellungen"].tap()
        app.buttons["Duo"].tap()
        app.buttons["Tischmodus"].tap()
        let partner = app.otherElements["duo.partner"]
        XCTAssertTrue(partner.waitForExistence(timeout: 5))
        XCTAssertTrue(partner.staticTexts["Waiting for conversation"].exists)
        XCTAssertEqual(partner.buttons.count, 0)
        XCTAssertFalse(partner.buttons["Einstellungen"].exists)
        app.buttons["Fertig"].tap()
        XCTAssertTrue(app.buttons["Einstellungen"].waitForExistence(timeout: 5))
    }

    func testAllDesignsSwitchAroundTheSameTurn() {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoDemo", "-DuoStill", "11"]
        app.launch()
        for style in ["Gespräch", "Minimal", "Untertitel"] {
            app.segmentedControls.buttons[style].tap()
            XCTAssertTrue(app.otherElements["duo.home"].exists)
            let partner = app.otherElements["duo.partner"]
            XCTAssertTrue(partner.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", "Would you like a receipt?")).firstMatch.exists)
        }
    }
}
