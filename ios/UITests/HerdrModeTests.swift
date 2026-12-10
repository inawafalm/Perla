import XCTest

/// Runs against a private Perla agent and Herdr engine started by
/// Scripts/test-herdr-mode.sh. Skipped without them.
final class HerdrModeTests: XCTestCase {
    private var pairURL = ""
    private var terminal = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["PERLA_TEST_PAIR_URL"], let address = environment["PERLA_TEST_TERMINAL"] else {
            throw XCTSkip("Run through Scripts/test-herdr-mode.sh")
        }
        pairURL = url
        terminal = address
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-perla.didChooseAppLayout", "YES", "-perla.modernSessions", "NO", "-pairURL", pairURL]
        app.launchEnvironment["PERLA_TEST_STEADY_CURSOR"] = "1"
        app.launch()
        allowNotificationsIfAsked()
        return app
    }

    private func allowNotificationsIfAsked() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    private func attachScreenshot(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 20) {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let found = expectation(for: predicate, evaluatedWith: element)
        XCTAssertEqual(XCTWaiter.wait(for: [found], timeout: timeout), .completed, "Label was: \(element.label)")
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Back from a terminal to the list of spaces and agents.
    private func goBack(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    /// The first part of the list by space or by folder, from the menu on its heading.
    private func group(by name: String, in app: XCUIApplication) {
        let grouping = app.buttons["grouping"].firstMatch
        XCTAssertTrue(grouping.waitForExistence(timeout: 10))
        grouping.tap()
        app.buttons[name].firstMatch.tap()
    }

    private var terminalView: XCUIElement {
        XCUIApplication().descendants(matching: .any)["herdr-terminal"].firstMatch
    }

    /// A terminal sized for another screen asks first.
    private func takeOver(_ app: XCUIApplication) {
        let here = app.buttons["switch-terminal-here"]
        if here.waitForExistence(timeout: 4) {
            here.tap()
            XCTAssertTrue(here.waitForNonExistence(timeout: 8))
        }
    }

    /// The demo space, which opens on its first tab: the plain shell, full screen.
    private func openShell(_ app: XCUIApplication) {
        let space = element("space-row", in: app)
        XCTAssertTrue(space.waitForExistence(timeout: 40), "The list should have the seeded space")
        waitForLabel(space, containing: "demo")
        space.tap()
    }

    func testModernLibraryOpensAWorkspaceChat() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-perla.didChooseAppLayout", "YES", "-perla.modernSessions", "YES", "-pairURL", pairURL]
        app.launch()
        allowNotificationsIfAsked()
        // It opens on a new chat, as Grok does; everything else is in the sidebar behind ≡.
        let menu = app.buttons["grok-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        XCTAssertTrue(app.textFields["grok-composer-field"].exists)
        menu.tap()
        // Home, Agents and More under the message box, as ChatGPT has them.
        XCTAssertTrue(app.buttons["grok-tab-more"].exists)
        // What needs you on top, then the places, then the projects and chats.
        XCTAssertTrue(app.buttons["needs-you"].waitForExistence(timeout: 15))
        app.buttons["grok-place-Agents"].tap()
        XCTAssertTrue(app.navigationBars["Agents"].waitForExistence(timeout: 5))
        menu.tap()
        // Macs is a card in More now, as ChatGPT keeps everything but chats there.
        app.buttons["grok-place-More"].tap()
        XCTAssertTrue(app.buttons["grok-more-macs"].waitForExistence(timeout: 5))
        app.buttons["grok-more-macs"].tap()
        // The Macs list, or the Mac's own page when one is already open, as the Macs tab did.
        let macPage = app.buttons["show-screen"]
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 5) || macPage.exists)
        if macPage.exists, !menu.exists { app.buttons["BackButton"].firstMatch.tap() }
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let workspace = app.buttons["modern-project-answers"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 15))
        workspace.tap()
        XCTAssertTrue(app.navigationBars["answers"].waitForExistence(timeout: 8))
        // The fixture's second workspace contains a blocked Claude agent and a plain shell.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Waiting for you")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let review = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Do you want to proceed")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 12))
        review.tap()
        XCTAssertTrue(app.navigationBars["Approval"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        app.buttons["workspace-chat-switcher"].tap()
        XCTAssertTrue(app.buttons["All workspaces"].waitForExistence(timeout: 5))
    }

    /// The Mac window's sidebar as the phone's first screen: the spaces, the waiting agent under
    /// Needs you, a space's tabs over its terminal, the Mac's own screens, and on a wide window the
    /// same list beside the terminal.
    func testSpacesAgentsAndMac() throws {
        let app = launch()

        // Agents: the waiting one, under Needs you.
        let agent = element("inbox-row", in: app)
        XCTAssertTrue(agent.waitForExistence(timeout: 40), "The waiting agent should be listed")
        waitForLabel(agent, containing: "Needs you")
        waitForLabel(element("agents-group", in: app), containing: "Needs you")
        attachScreenshot(app, named: "home")
        agent.tap()
        XCTAssertTrue(agent.waitForNonExistence(timeout: 8), "Opening it should push its terminal")
        sleep(1)
        attachScreenshot(app, named: "agent")

        // Jump search finds any terminal on any Mac.
        goBack(app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("demo")
        XCTAssertTrue(element("jump-row", in: app).waitForExistence(timeout: 8), "Search should find the demo space's terminals")
        attachScreenshot(app, named: "jump")
        // iOS 26 closes search with an X; older ones say Cancel.
        let close = app.buttons["Close"].firstMatch
        (close.exists ? close : app.buttons["Cancel"].firstMatch).tap()

        // A space opens on its terminal, with both of its tabs along the top to switch between.
        let space = element("space-row", in: app)
        XCTAssertTrue(space.waitForExistence(timeout: 20))
        waitForLabel(space, containing: "demo")
        space.tap()
        let tabs = app.buttons.matching(identifier: "herdr-tab")
        let both = expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: tabs)
        XCTAssertEqual(XCTWaiter.wait(for: [both], timeout: 10), .completed, "The terminal should show its space's two tabs")
        XCTAssertTrue(terminalView.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["new-tab"].exists)
        sleep(1)
        attachScreenshot(app, named: "space")
        tabs.element(boundBy: 1).tap()
        sleep(1)
        attachScreenshot(app, named: "space-agent-tab")
        goBack(app)

        // Mac: its tab, then that Mac's own screens, by way of the Macs list when several are paired.
        app.tabBars.buttons["Mac"].firstMatch.tap()
        // Pairing opens the new Mac, so its screens may already be showing; All Macs goes to the list.
        let allMacs = app.buttons["leave-mac"].firstMatch
        if allMacs.waitForExistence(timeout: 4) {
            attachScreenshot(app, named: "mac-first")
            allMacs.tap()
        }
        // The Mac this test paired: its row counts its terminals. With one Mac paired there's no list.
        let mac = app.buttons.matching(identifier: "mac-row").matching(NSPredicate(format: "label CONTAINS 'terminal'")).firstMatch
        if mac.waitForExistence(timeout: 6) {
            attachScreenshot(app, named: "macs")
            mac.tap()
        }
        XCTAssertTrue(app.segmentedControls["mac-section"].waitForExistence(timeout: 8))
        attachScreenshot(app, named: "mac")

        // Sideways there's room: Herdr's sidebar beside the terminal, with the Mac part in it.
        let uprightWidth = app.windows.firstMatch.frame.width
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        attachScreenshot(app, named: "landscape-mac")
        // A simulator that keeps its window size has nothing more to show.
        guard app.windows.firstMatch.frame.width != uprightWidth else { return }
        let sidebarSpace = element("sidebar-space-row", in: app)
        XCTAssertTrue(sidebarSpace.waitForExistence(timeout: 8), "The sidebar should be beside the content")
        XCTAssertTrue(app.buttons["show-mac"].isHittable, "The sidebar's footer should offer the Mac")
        // Other paired Macs can come first, so the list may need a scroll on a short screen.
        let sidebar = app.collectionViews["Sidebar"].firstMatch
        for _ in 0..<4 where !sidebarSpace.isHittable { sidebar.swipeUp() }
        XCTAssertTrue(sidebarSpace.isHittable)
        attachScreenshot(app, named: "landscape-sidebar")
        let sidebarAgent = element("sidebar-agent-row", in: app)
        for _ in 0..<4 where !(sidebarAgent.exists && sidebarAgent.isHittable) { sidebar.swipeUp() }
        XCTAssertTrue(sidebarAgent.isHittable, "The sidebar should list the waiting agent")
        sidebarAgent.tap()
        sleep(1)
        attachScreenshot(app, named: "landscape-agent")
        XCTAssertTrue(app.buttons["show-mac"].isHittable, "The terminal shows beside the sidebar")
    }

    /// Opens the shell and types into it. The script checks the private engine ran it.
    func testHerdrLayoutAndATerminalThatWorks() throws {
        let app = launch()
        openShell(app)
        XCTAssertTrue(terminalView.waitForExistence(timeout: 15), "A pane should open full screen")
        takeOver(app)
        terminalView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        // The script checks that the private engine ran this: it prints ok-2.
        app.typeText("echo herdr-mode-ok-$((1+1))\n")
        sleep(1)
        attachScreenshot(app, named: "typed")
    }

    /// A waiting agent's choices under its row: tapping one answers it without opening the terminal,
    /// and its next question comes as a banner with buttons. Then the list by folder, and the
    /// sidebar with both. The script checks the stand-in agent got "2" both times.
    func testQuickAnswersAndFolders() throws {
        let app = launch()

        // The stand-in agent's permission prompt, with its three choices and Open.
        let choices = app.buttons.matching(identifier: "answer-choice")
        let dontAsk = choices.matching(NSPredicate(format: "label BEGINSWITH '2. Yes, and'")).firstMatch
        XCTAssertTrue(dontAsk.waitForExistence(timeout: 40), "The agent's choices should be under its row")
        XCTAssertTrue(choices.matching(NSPredicate(format: "label BEGINSWITH '3. No, and tell Claude'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["answer-open"].firstMatch.exists, "Open should go to the terminal")
        sleep(1)
        attachScreenshot(app, named: "inbox-answers")
        dontAsk.tap()
        XCTAssertTrue(dontAsk.waitForNonExistence(timeout: 10), "Answering should take the choices away")
        attachScreenshot(app, named: "inbox-answered")

        // Its next, shorter question arrives as a banner, with its choices on it.
        let no = app.buttons.matching(identifier: "banner-choice").matching(NSPredicate(format: "label == '2. No'")).firstMatch
        XCTAssertTrue(no.waitForExistence(timeout: 20), "The banner should offer the new question's choices")
        attachScreenshot(app, named: "banner-answers")
        no.tap()
        XCTAssertTrue(no.waitForNonExistence(timeout: 8))
        sleep(2)
        attachScreenshot(app, named: "inbox-after")

        // By folder: the project folder with its agent before its shell.
        group(by: "Folders", in: app)
        // Back to Spaces at the end: the choice is remembered, and other tests start from Spaces.
        defer {
            XCUIDevice.shared.orientation = .portrait
            sleep(1)
            if app.buttons["grouping"].firstMatch.waitForExistence(timeout: 5) { group(by: "Spaces", in: app) }
        }
        let folder = app.descendants(matching: .any).matching(identifier: "folder-header").matching(NSPredicate(format: "label CONTAINS 'sample-app'")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "The project folder should have a section")
        let rows = app.buttons.matching(identifier: "folder-row")
        XCTAssertGreaterThanOrEqual(rows.count, 3)
        sleep(1)
        attachScreenshot(app, named: "folders")
        let agentRow = rows.matching(NSPredicate(format: "label CONTAINS 'Claude Code'")).firstMatch
        XCTAssertTrue(agentRow.exists, "The agent should be listed in its folder")
        agentRow.tap()
        XCTAssertTrue(terminalView.waitForExistence(timeout: 15), "Tapping it should open its terminal")
        sleep(1)
        attachScreenshot(app, named: "folder-opened")
        goBack(app)

        // Sideways: the sidebar by folder, and the answer bar for the other waiting agent.
        let uprightWidth = app.windows.firstMatch.frame.width
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        guard app.windows.firstMatch.frame.width != uprightWidth else { return }
        let sidebarFolder = element("folder-header", in: app)
        XCTAssertTrue(sidebarFolder.waitForExistence(timeout: 8), "The sidebar should remember Folders")
        attachScreenshot(app, named: "landscape-folders")
        let sidebar = app.collectionViews["Sidebar"].firstMatch
        let open = sidebar.buttons.matching(identifier: "answer-open").firstMatch
        for _ in 0..<5 where !(open.exists && open.isHittable) { sidebar.swipeUp() }
        XCTAssertTrue(open.exists, "The sidebar should offer the waiting agent's choices")
        attachScreenshot(app, named: "landscape-inbox-answers")
    }
}
