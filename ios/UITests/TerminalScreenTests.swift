import XCTest

/// The terminal screen against a private Perla agent and Herdr engine. Skipped without them.
/// Run like Scripts/test-herdr-mode.sh, with `-only-testing:PerlaDevUITests/TerminalScreenTests`.
final class TerminalScreenTests: XCTestCase {
    private var pairURL = URLComponents()

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let url = ProcessInfo.processInfo.environment["PERLA_TEST_PAIR_URL"], let parts = URLComponents(string: url) else {
            throw XCTSkip("Run through Scripts/test-herdr-mode.sh")
        }
        pairURL = parts
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        // These tests are about watching first, which is what opening does with fitting off.
        app.launchArguments = ["-perla.didChooseAppLayout", "YES", "-perla.modernSessions", "NO", "-pairURL", pairURL.string ?? "", "-fitTerminalOnOpen", "NO"]
        app.launchEnvironment["PERLA_TEST_STEADY_CURSOR"] = "1"
        app.launch()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        return app
    }

    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func wait(_ element: XCUIElement, _ format: String, _ value: String, timeout: TimeInterval = 15) {
        let found = expectation(for: NSPredicate(format: format, value), evaluatedWith: element)
        XCTAssertEqual(XCTWaiter.wait(for: [found], timeout: timeout), .completed, "\(element) was: \(element.value ?? element.label)")
    }

    /// The demo space, which opens on its first tab: the plain shell, made at 200×50 as if by the Mac.
    private func openShell(_ app: XCUIApplication) {
        let space = element("space-row", in: app)
        XCTAssertTrue(space.waitForExistence(timeout: 40), "The list should have the seeded space")
        space.tap()
    }

    func testWatchTypeKeyBarComposeAndTakeOver() throws {
        // The Mac, showing the shell at its own size. (With no screen showing it, the engine keeps a
        // terminal at its headless size instead.)
        let address = ProcessInfo.processInfo.environment["PERLA_TEST_TERMINAL"] ?? "t1"
        let mac = try EngineClient(pairURL: pairURL)
        let macChannel = try mac.attach(terminal: address, cols: 150, rows: 45)
        defer { mac.close() }
        let app = launch()
        openShell(app)
        let terminal = element("herdr-terminal", in: app)
        XCTAssertTrue(terminal.waitForExistence(timeout: 15), "A pane should open full screen")
        // Sized for another screen: it only watches, drawn at that size, and asks nothing.
        wait(terminal, "value == %@", "Watching")
        XCTAssertFalse(app.buttons["switch-terminal-here"].exists)
        sleep(2)
        screenshot(app, "1-watching")
        let probe = try EngineClient(pairURL: pairURL)
        let record = try probe.call("terminal.get", ["terminal": address])
        XCTAssertEqual(record["cols"] as? Int, 150, "Watching must never resize the terminal")
        XCTAssertEqual(record["rows"] as? Int, 45, "Watching must never resize the terminal")
        probe.close()

        // Typing takes it over, at this screen's size, and the key goes through.
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.typeText("echo term-screen-ok-$((2+3))\n")
        wait(terminal, "value == %@", "Typing")
        sleep(2)
        screenshot(app, "2-typed")

        // The key bar: ^C abandons a line, esc goes through, ctrl is sticky.
        app.typeText("echo never-run")
        element("key-interrupt", in: app).tap()
        element("key-esc", in: app).tap()
        app.typeText("echo never-run-either")
        let ctrl = element("key-ctrl", in: app)
        ctrl.tap()
        XCTAssertTrue(ctrl.isSelected, "ctrl should stay on for the next key")
        // ctrl-u: the shell drops the line.
        app.typeText("u")
        sleep(1)
        XCTAssertFalse(ctrl.isSelected, "ctrl lets go after one key")
        app.typeText("\n")
        app.typeText("echo bar-ok-$((4+4))\n")
        sleep(1)
        screenshot(app, "3-key-bar")

        // Compose: one paste, then Enter.
        element("compose", in: app).tap()
        let text = element("compose-text", in: app)
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("echo compose-ok-$((3+4))")
        screenshot(app, "4-compose")
        element("compose-send", in: app).tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 10), "Sending closes compose")
        sleep(4)
        screenshot(app, "5-composed")

        // The Mac takes the terminal back (its window resized, or clicked): back to watching, no prompt.
        try mac.resize(channel: macChannel, cols: 120, rows: 40)
        wait(terminal, "value == %@", "Watching", timeout: 10)
        XCTAssertFalse(app.buttons["switch-terminal-here"].exists)
        sleep(2)
        screenshot(app, "6-mac-took-over")
        let after = try EngineClient(pairURL: pairURL)
        let taken = try after.call("terminal.get", ["terminal": address])
        XCTAssertEqual(taken["cols"] as? Int, 120, "Watching again leaves the Mac's size alone")
        after.close()

        // The tab's map shows its panes live; one tap goes back.
        element("tab-map", in: app).tap()
        let pane = element("tab-pane", in: app)
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        sleep(2)
        screenshot(app, "7-tab-map")
        pane.tap()
        XCTAssertTrue(pane.waitForNonExistence(timeout: 8))

        // Typing again takes it back.
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        app.typeText("echo again-ok-$((5+5))\n")
        wait(terminal, "value == %@", "Typing")
        sleep(2)
        screenshot(app, "8-typing-again")
    }

    /// Reading on the phone: the history above the screen comes along, a swipe reads it without
    /// sending the program anything, a long press selects with Copy beside it, the menu copies and
    /// shares, and a pinch changes the text size.
    func testWatchingReadsHistorySelectsAndSizesText() throws {
        let address = ProcessInfo.processInfo.environment["PERLA_TEST_TERMINAL"] ?? "t1"
        let mac = try EngineClient(pairURL: pairURL)
        _ = try mac.attach(terminal: address, cols: 150, rows: 45)
        defer { mac.close() }
        // A few hundred numbered lines, typed as if on the Mac.
        _ = try mac.call("terminal.send", ["terminal": address, "text": "clear; seq -f 'reading-line-%g' 1 400"])
        sleep(2)
        let app = launch()
        openShell(app)
        let terminal = element("herdr-terminal", in: app)
        XCTAssertTrue(terminal.waitForExistence(timeout: 15), "A pane should open full screen")
        wait(terminal, "value == %@", "Watching")
        sleep(2)
        screenshot(app, "r1-watching")
        let jump = element("jump-to-bottom", in: app)
        XCTAssertFalse(jump.exists, "At the bottom there's nothing to jump to")

        // Swiping down the screen goes back through the history the engine sent with the screen.
        for _ in 0..<3 { terminal.swipeDown(velocity: .slow) }
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "Scrolled back, a button goes back to the bottom")
        sleep(1)
        screenshot(app, "r2-history")
        // Reading sent nothing: still watching, at the Mac's size.
        XCTAssertEqual(terminal.value as? String, "Watching")
        let probe = try EngineClient(pairURL: pairURL)
        XCTAssertEqual(try probe.call("terminal.get", ["terminal": address])["cols"] as? Int, 150, "Scrolling must not take the terminal")
        probe.close()

        // A long press selects a word, with no keyboard, and Copy beside it.
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.4)).press(forDuration: 1)
        let copy = app.descendants(matching: .any)["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "A long press offers Copy")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Selecting doesn't open the keyboard")
        screenshot(app, "r3-selected")
        copy.tap()
        XCTAssertEqual(terminal.value as? String, "Watching")

        jump.tap()
        XCTAssertTrue(jump.waitForNonExistence(timeout: 5), "Back at the bottom")

        // Pinching in until the Mac's whole grid fits.
        terminal.pinch(withScale: 0.2, velocity: -1)
        screenshot(app, "r4-pinched-to-fit")
        let menu = element("terminal-menu", in: app)
        menu.tap()
        let larger = element("text-larger", in: app)
        XCTAssertTrue(larger.waitForExistence(timeout: 5), "The menu has the text size")
        // A pinch synthesized in the simulator didn't reach the pinch recognizer, so it isn't checked
        // here; try it on a phone. The menu's size buttons are checked below.
        screenshot(app, "r5-menu")
        larger.tap()
        menu.tap()
        let copyVisible = element("copy-visible", in: app)
        XCTAssertTrue(copyVisible.waitForExistence(timeout: 5))
        copyVisible.tap()
        menu.tap()
        let share = element("share-output", in: app)
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        // The output as text, from the Mac: the screen and the history above it.
        let output = element("output-text", in: app)
        XCTAssertTrue(output.waitForExistence(timeout: 10), "The output opens as text")
        XCTAssertTrue(element("output-share", in: app).exists, "with the share button")
        sleep(1)
        screenshot(app, "r6-output")
        element("output-done", in: app).tap()
        XCTAssertTrue(output.waitForNonExistence(timeout: 5))

        // Typing at a bigger size: the terminal takes this screen's grid at that size.
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.typeText("seq -f 'typed-line-%g' 1 120\n")
        wait(terminal, "value == %@", "Typing")
        terminal.pinch(withScale: 4, velocity: 2)
        sleep(2)
        let typed = try EngineClient(pairURL: pairURL)
        let cols = try typed.call("terminal.get", ["terminal": address])["cols"] as? Int ?? 0
        typed.close()
        XCTAssertTrue(cols > 10 && cols < 60, "Typing fits the phone at the text size, got \(cols) columns")
        screenshot(app, "r7-typing-larger")
        terminal.swipeDown(velocity: .slow)
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "History while typing too")
        XCTAssertEqual(terminal.value as? String, "Typing")
        sleep(1)
        screenshot(app, "r8-typing-history")

        // The space's live cards stay readable.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element("herdr-pane", in: app).waitForExistence(timeout: 8))
        sleep(3)
        screenshot(app, "r9-space-cards")
    }
}

/// A second viewer on the private engine, through the agent's relay, standing in for the Mac.
private final class EngineClient {
    private let input: InputStream
    private let output: OutputStream

    init(pairURL: URLComponents) throws {
        let query = Dictionary(uniqueKeysWithValues: (pairURL.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        guard let host = query["host"], let port = Int(query["port"] ?? ""), let token = query["token"] else { throw Failure("Bad pair URL") }
        var read: InputStream?, write: OutputStream?
        Stream.getStreamsToHost(withName: host, port: port + 2, inputStream: &read, outputStream: &write)
        guard let read, let write else { throw Failure("No connection") }
        input = read
        output = write
        input.open()
        output.open()
        try send(line: ["token": token])
        _ = try readLine()
        try send(line: ["jsonrpc": "2.0", "id": 0, "method": "hello", "params": ["framed": true, "generation": 1]])
        _ = try readLine()
    }

    private var nextID = 1

    /// Joins as the active viewer, which sets the terminal's size to this one's.
    func attach(terminal: String, cols: Int, rows: Int) throws -> UInt32 {
        let reply = try call("terminal.attach", ["terminal": terminal, "cols": cols, "rows": rows, "observe": false, "history": 0])
        return UInt32(reply["channel"] as? Int ?? 0)
    }

    /// A viewer resizing becomes the active one, and the terminal takes its size.
    func resize(channel: UInt32, cols: Int, rows: Int) throws {
        var frame = Data()
        withUnsafeBytes(of: channel.littleEndian) { frame.append(contentsOf: $0) }
        frame.append(3)
        withUnsafeBytes(of: UInt32(4).littleEndian) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(cols).littleEndian) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(rows).littleEndian) { frame.append(contentsOf: $0) }
        try write(frame)
    }

    func call(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        nextID += 1
        let id = nextID
        let payload = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        var frame = Data([0, 0, 0, 0, 0])
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { frame.append(contentsOf: $0) }
        frame.append(payload)
        try write(frame)
        while true {
            let header = try read(9)
            let channel = header.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            let length = header.suffix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            let body = try read(length)
            guard channel == 0, header[4] == 0,
                  let reply = try JSONSerialization.jsonObject(with: body) as? [String: Any], reply["id"] as? Int == id
            else { continue }
            if let error = reply["error"] { throw Failure("\(method) failed: \(error)") }
            return reply["result"] as? [String: Any] ?? [:]
        }
    }

    private func read(_ count: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: max(count, 1))
        while data.count < count {
            let got = input.read(&buffer, maxLength: count - data.count)
            guard got > 0 else { throw Failure("Connection closed") }
            data.append(buffer, count: got)
        }
        return data
    }

    func close() {
        input.close()
        output.close()
    }

    private func send(line object: [String: Any]) throws {
        try write(JSONSerialization.data(withJSONObject: object) + Data([0x0A]))
    }

    private func write(_ data: Data) throws {
        let written = data.withUnsafeBytes { output.write($0.bindMemory(to: UInt8.self).baseAddress!, maxLength: data.count) }
        guard written == data.count else { throw Failure("Write failed") }
    }

    private func readLine() throws -> Data {
        var line = Data()
        var byte: UInt8 = 0
        while input.read(&byte, maxLength: 1) == 1 {
            if byte == 0x0A { return line }
            line.append(byte)
        }
        throw Failure("Connection closed")
    }

    private struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }
}
