import XCTest

@MainActor
final class LiveMicSmoke: XCTestCase {
    private var bundle: String { ProcessInfo.processInfo.environment["DUO_UI_APP_BUNDLE"] ?? "" }

    private func launch(_ arguments: [String] = []) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Use a disposable simulator for these fixture-only UI checks.")
        #endif
        guard !bundle.isEmpty else { throw XCTSkip("Set DUO_UI_APP_BUNDLE to the app under test.") }
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        return app
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testAHomeDemoAndVoiceKeyboardEntry() throws {
        let app = try launch()
        let demo = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'demo'")).firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists)
        demo.tap()
        let voice = app.buttons["deckMode.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 15))
        XCTAssertTrue(voice.isHittable)
        XCTAssertGreaterThanOrEqual(voice.frame.width, 44)
        XCTAssertGreaterThanOrEqual(voice.frame.height, 44)
        voice.tap()
        XCTAssertTrue(app.staticTexts["voiceTransportStatus"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["liveMicControl"].exists)
        XCTAssertFalse(app.buttons["skydiveLiveMicControl"].exists)
        XCTAssertFalse(app.buttons["dictateTextControl"].exists)
        snapshot("app-entry-voice", app)
        app.buttons["deckMode.keyboard"].tap()
        let dictate = app.buttons["dictateTextControl"]
        XCTAssertTrue(dictate.waitForExistence(timeout: 10))
        XCTAssertTrue(dictate.isHittable)
        XCTAssertGreaterThanOrEqual(dictate.frame.height, 44)
        snapshot("keyboard-dictate-separate", app)
        app.terminate()
    }

    func testBOfflinePairingFieldsSurviveAppSwitch() throws {
        let app = try launch()
        let add = app.buttons["Add Mac"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        add.tap()
        let hostname = app.textFields["my-mac or 100.x.x.x"]
        XCTAssertTrue(hostname.waitForExistence(timeout: 10))
        hostname.tap()
        hostname.typeText("fixture.invalid")
        let name = app.textFields.element(boundBy: 2)
        name.tap()
        name.typeText("Voice fixture")
        app.navigationBars.buttons["Save"].tap()
        let actions = app.buttons["Actions for Voice fixture"]
        XCTAssertTrue(actions.waitForExistence(timeout: 10))
        actions.tap()
        app.buttons["Set up Live Mic"].tap()
        let address = app.textFields["liveMicReceiverAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        let endpoint = "wss://mini.example-tailnet.ts.net:9451/v1/live-mic"
        address.tap()
        address.typeText(endpoint)
        let token = app.secureTextFields["liveMicPairingToken"]
        token.tap()
        token.typeText("synthetic-ui-pairing-token-ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let save = app.buttons["liveMicSaveReceiver"]
        XCTAssertTrue(save.isEnabled)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.navigationBars["Live Mic"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["liveMicReceiverAddress"].value as? String, endpoint)
        XCTAssertTrue(app.buttons["liveMicSaveReceiver"].isEnabled)
        XCTAssertFalse(app.buttons["Start Live Mic"].exists)
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists)
        snapshot("offline-pairing-after-app-switch", app)
        app.terminate()
    }

    func testCForcedLaptopVoiceHasLabeledModes() throws {
        let app = try launch(["-demoState", "controlling", "-laptopDemo", "-voiceDemo"])
        let voice = app.buttons["deckMode.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 15))
        XCTAssertTrue(voice.isHittable)
        XCTAssertTrue(app.buttons["deckMode.trackpad"].isHittable)
        XCTAssertTrue(app.buttons["deckMode.keyboard"].isHittable)
        XCTAssertTrue(app.staticTexts["voiceTransportStatus"].exists)
        XCTAssertFalse(app.buttons["liveMicControl"].exists)
        snapshot("forced-laptop-voice", app)
        app.terminate()
    }
}
