import XCTest

/// A chat with a bot: writing to it, and recording a voice note by tapping and by holding. Runs against a private Perla agent
/// whose bot answers "Got it." to everything; skipped without one (PERLA_TEST_PAIR_URL).
final class BotChatTests: XCTestCase {
    private var pairURL = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let url = ProcessInfo.processInfo.environment["PERLA_TEST_PAIR_URL"] else {
            throw XCTSkip("Needs a private Perla agent with a bot")
        }
        pairURL = url
    }

    private func attachScreenshot(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Says yes to whatever the system asks: notifications, the microphone, speech recognition.
    private func allowIfAsked(timeout: TimeInterval = 3) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for title in ["Allow", "OK", "Allow While Using App"] {
            let button = springboard.buttons[title]
            if button.waitForExistence(timeout: timeout) { button.tap() }
        }
    }

    /// A bubble with these words. A bubble reads as one thing: who said it, then what.
    private func said(_ words: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    func testWritingAndRecordingAVoiceNote() {
        let app = XCUIApplication()
        app.launchArguments = ["-perla.didChooseAppLayout", "YES", "-perla.modernSessions", "NO", "-pairURL", pairURL]
        app.launch()
        allowIfAsked()

        // The Bots tab, then the first bot's chat.
        let tab = app.buttons["Bots"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 20), "There should be a Bots tab")
        tab.tap()
        let row = app.buttons["bot-row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "The bot should be listed")
        row.tap()

        // Writing: the field, the send arrow, and the bot's answer in a bubble.
        let field = app.descendants(matching: .any)["bot-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The chat should have its field")
        field.tap()
        field.typeText("Hello from the test")
        app.buttons["bot-send"].firstMatch.tap()
        XCTAssertTrue(said("Hello from the test", in: app).waitForExistence(timeout: 10), "What was written should be in the chat")
        XCTAssertTrue(said("Got it.", in: app).waitForExistence(timeout: 40), "The bot should answer")
        attachScreenshot(app, named: "written")

        // A voice note, as Messages takes one: the waveform starts recording at once and becomes Stop.
        let record = app.buttons["bot-record"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 10), "An empty field offers recording")
        record.tap()
        allowIfAsked(timeout: 2)
        let stop = app.buttons["bot-stop"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 8), "Recording should show its bar with Stop")
        sleep(3)
        attachScreenshot(app, named: "recording")

        // Stopped, it's there to listen to, add to, drop or send.
        stop.tap()
        XCTAssertTrue(app.buttons["bot-record-play"].firstMatch.waitForExistence(timeout: 8), "A stopped recording can be listened to")
        XCTAssertTrue(app.buttons["bot-record-add"].firstMatch.exists, "A stopped recording can be added to")
        XCTAssertTrue(app.buttons["bot-record-cancel"].firstMatch.exists, "A stopped recording can be dropped")
        attachScreenshot(app, named: "review")
        app.buttons["bot-send"].firstMatch.tap()
        allowIfAsked(timeout: 2)

        // It's sent as a voice note with a Play button, or the app says why it couldn't be.
        let plays = app.buttons.matching(NSPredicate(format: "label == 'Play'"))
        let alert = app.alerts.firstMatch
        var deadline = Date().addingTimeInterval(60)
        while Date() < deadline, plays.count == 0, !alert.exists { usleep(300_000) }
        attachScreenshot(app, named: "after-voice")
        if alert.exists {
            let said = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
            XCTFail("The voice note wasn't sent: \(said)")
        }
        XCTAssertGreaterThan(plays.count, 0, "The voice note should be in the chat")

        // With a bot that answers a voice note aloud: its voice message plays and pauses.
        if ProcessInfo.processInfo.environment["PERLA_TEST_BOT_SPEAKS"] != nil {
            deadline = Date().addingTimeInterval(60)
            while Date() < deadline, plays.count < 2 { usleep(300_000) }
            XCTAssertEqual(plays.count, 2, "The bot should answer with a voice message")
            sleep(3)
            attachScreenshot(app, named: "bot-voice")

            // Its words are hidden until asked for.
            let shows = app.buttons.matching(NSPredicate(format: "label == 'Show Transcript'"))
            XCTAssertEqual(shows.count, 2, "Each voice note offers its transcript, hidden at first")
            shows.element(boundBy: 1).tap()
            XCTAssertTrue(app.buttons["Hide Transcript"].firstMatch.waitForExistence(timeout: 5), "Asked for, the words are shown")
            attachScreenshot(app, named: "transcript")
            plays.element(boundBy: 1).tap()
            XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 5), "A playing note offers Pause")
            sleep(1)
            attachScreenshot(app, named: "bot-voice-playing")
            app.buttons["Pause"].firstMatch.tap()
            XCTAssertEqual(plays.count, 2, "Paused, it offers Play again")

            // Play held offers the speed, as an audio message's does.
            plays.element(boundBy: 1).press(forDuration: 1.2)
            let faster = app.buttons["1.5x"].firstMatch
            XCTAssertTrue(faster.waitForExistence(timeout: 5), "Holding Play should offer the speed")
            attachScreenshot(app, named: "speed")
            faster.tap()
        }

        // Held, the waveform records for as long as it's held, and sends when let go.
        let before = plays.count
        XCTAssertTrue(record.waitForExistence(timeout: 10), "The field is back after sending")
        record.press(forDuration: 2.5)
        deadline = Date().addingTimeInterval(60)
        while Date() < deadline, plays.count <= before, !alert.exists { usleep(300_000) }
        attachScreenshot(app, named: "after-hold")
        XCTAssertGreaterThan(plays.count, before, "Holding the waveform and letting go should send a voice note")
    }
}
