import XCTest

/// A Modern chat opens at its latest message, older messages arrive by themselves while reading
/// back, what's new waits while the reader is further up, and going back in shows the chat at once.
/// Runs against a private Perla agent with a long stand-in Claude session and a bot with a long
/// chat (`Scripts/test-modern-chat.sh`); skipped without one.
final class ChatScrollTests: XCTestCase {
    private var pairURL = ""

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard let url = ProcessInfo.processInfo.environment["PERLA_TEST_PAIR_URL"] else {
            throw XCTSkip("Needs a private Perla agent with a long session")
        }
        pairURL = url
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-perla.didChooseAppLayout", "YES", "-perla.modernSessions", "YES", "-pairURL", pairURL]
        app.launch()
        return app
    }

    /// Modern is laid out as Grok: the projects and chats are in the sidebar behind ≡.
    private func openSidebar(_ app: XCUIApplication) {
        let menu = app.buttons["grok-menu"]
        // Perla opens where it was left, which may be a chat pushed in Agents; Back leads to ≡.
        let back = app.buttons["BackButton"].firstMatch
        for _ in 0..<3 where !menu.waitForExistence(timeout: 10) && back.exists { back.tap() }
        XCTAssertTrue(menu.waitForExistence(timeout: 20), "A first screen should show ≡ for the sidebar")
        menu.tap()
    }

    private func openSession(_ app: XCUIApplication) {
        // The session's row, not the agent chip in the project's message box.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (label BEGINSWITH %@)", "Claude", "Agent,")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "The workspace should list the Claude session")
        row.tap()
    }

    func testSessionOpensAtItsEndReadsBackAndReturns() throws {
        let app = launch()
        openSidebar(app)
        let workspace = app.buttons["modern-project-chatlab"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 30))
        workspace.tap()
        openSession(app)
        shot("01-just-opened")
        let last = ProcessInfo.processInfo.environment["PERLA_TEST_LAST"] ?? "0400"
        let latestText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "That covers turn " + last)).firstMatch
        XCTAssertTrue(latestText.waitForExistence(timeout: 8), "The chat should open at its latest message")

        // Read back past the first page; older pages arrive by themselves.
        for index in 1...14 {
            app.swipeDown(velocity: .fast)
            if index == 4 || index == 14 { shot(String(format: "02-back-%02d", index)) }
        }
        XCTAssertFalse(app.buttons["Earlier messages"].exists)
        // The script says something new every few seconds from here on. The reader's place holds.
        if let flag = ProcessInfo.processInfo.environment["PERLA_TEST_FLAG"] {
            FileManager.default.createFile(atPath: flag, contents: Data())
        }
        Thread.sleep(forTimeInterval: 1)
        shot("03-reading-before-new")
        Thread.sleep(forTimeInterval: 7)
        shot("04-reading-after-new")
        let latest = app.buttons["Latest message"]
        XCTAssertTrue(latest.waitForExistence(timeout: 3))
        latest.tap()
        // Any of the turns added since: the first of them may already be off the top.
        let added = (1...14).map { String(format: "%04d", (Int(last) ?? 0) + $0) }.joined(separator: "|")
        let newer = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "(?s).*That covers turn (" + added + ").*")).firstMatch
        XCTAssertTrue(newer.waitForExistence(timeout: 8), "What was said meanwhile should show at the end")
        shot("05-back-at-latest")

        // Leaving and coming back shows the chat at once.
        app.navigationBars.buttons.firstMatch.tap()
        openSession(app)
        shot("06-reopened")
        XCTAssertTrue(newer.waitForExistence(timeout: 2))

        // With a software keyboard, dragging the conversation down into it puts it away.
        let field = app.textFields["Follow up"].firstMatch.exists ? app.textFields["Follow up"].firstMatch : app.textViews.firstMatch
        guard field.waitForExistence(timeout: 3) else { return }
        field.tap()
        guard app.keyboards.firstMatch.waitForExistence(timeout: 3), app.keyboards.keys.firstMatch.isHittable else { return }
        shot("07-keyboard")
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3))
        middle.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.95)), withVelocity: .slow, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 0.8)
        shot("08-after-drag")
        XCTAssertFalse(app.keyboards.keys.firstMatch.isHittable, "Dragging down should put the keyboard away")
    }

    func testBotChatOpensAtItsEndAndReadsBack() throws {
        let app = launch()
        openSidebar(app)
        // An agent's chat is under Agents, not among the sidebar's chats.
        app.buttons["grok-place-Agents"].tap()
        let row = app.buttons["modern-agent-row-luna"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "Agents should list the seeded bot")
        row.tap()
        let newest = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Reply 260")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 8), "The bot's chat should open at its latest message")
        shot("10-bot-opened")
        // Sixty messages come at a time; this reads back past the first sixty.
        for _ in 1...12 { app.swipeDown(velocity: .fast) }
        shot("11-bot-back")
        XCTAssertFalse(app.buttons["Earlier messages"].exists)
        let old = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", ".*(Note|Reply) 1[0-9][0-9]:.*")).firstMatch
        XCTAssertTrue(old.waitForExistence(timeout: 5), "Messages before the first sixty should have arrived")
        let latest = app.buttons["Latest message"]
        XCTAssertTrue(latest.waitForExistence(timeout: 3))
        latest.tap()
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        shot("12-bot-latest")
    }
}
