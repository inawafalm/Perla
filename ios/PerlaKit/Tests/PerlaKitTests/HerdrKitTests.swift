import Foundation
import Testing
@testable import PerlaKit

@Suite struct LayoutTests {
    static let document: JSON = ["spaces": [[
        "id": "s", "name": "", "folder": "/Users/me/app", "color": "teal",
        "tabs": [[
            "id": "t", "name": "", "extra": 1,
            "root": ["id": "t", "type": "row", "children": [["id": "p", "type": "block", "content": ["terminal": "t1"]]]],
        ]],
    ]]]

    @Test func aSpaceIsNamedAfterWhereItIsNow() {
        var space = HerdrSpace(id: "s", name: "", folder: "/", tabs: [])
        #expect(space.displayName == "/")
        space.liveFolder = "/Users/someone/Desktop/hiking"
        #expect(space.displayName == "hiking")
        space.name = "Mine"
        #expect(space.displayName == "Mine")
    }

    @Test func aTerminalIsWhereItsProgramIsElseItsShell() {
        var terminal = HerdrTerminal(record: ["address": "t1", "cwd": "/", "pid": 42])
        #expect(terminal.folder == "/" && terminal.pid == 42)
        terminal.shellFolder = "/src/app"
        #expect(terminal.folder == "/src/app")
        terminal.foregroundFolder = "/src/app/sub"
        #expect(terminal.folder == "/src/app/sub")
    }

    @Test func readsSpacesAndTabs() throws {
        let layout = HerdrLayout(document: Self.document)
        #expect(layout.spaces.first?.displayName == "app")
        #expect(layout.place(of: "t1")?.tab.id == "t")
        #expect(layout.place(of: "t9") == nil)
    }

    @Test func aTabThatGotInTwiceIsShownOnce() {
        // The Mac's window and a phone each added the tab a new terminal started in.
        let pane: (String, String) -> JSON = { id, terminal in ["id": .string(id), "type": "block", "content": ["terminal": .string(terminal)]] }
        let split: JSON = ["id": "tb1", "name": "", "root": ["id": "tb1", "type": "row", "children": [pane("p1", "t5d"), pane("p2", "t5h")]]]
        let again: JSON = ["id": "tb1", "name": "Claude Code", "root": ["id": "tb1", "type": "row", "children": [pane("p3", "t5d")]]]
        let other: JSON = ["id": "tb2", "name": "arch", "root": ["id": "tb2", "type": "row", "children": [pane("p4", "t4q")]]]
        let document: JSON = ["spaces": [["id": "s", "name": "Cafe", "folder": "/c", "color": "teal", "tabs": [other, split, again]]]]
        let layout = HerdrLayout(document: document)
        #expect(layout.spaces[0].tabs.map(\.id) == ["tb2", "tb1"])
        // The first one stays, with its split, and takes the name it didn't have.
        #expect(layout.spaces[0].tabs[1].name == "Claude Code" && layout.spaces[0].tabs[1].root.terminals == ["t5d", "t5h"])
        let cleaned = HerdrLayout.withoutRepeats(document)
        #expect(cleaned["spaces"].array[0]["tabs"].array.count == 2 && cleaned["spaces"].array[0]["color"].string == "teal")
        // One with nothing in twice is left exactly as it was.
        #expect(HerdrLayout.withoutRepeats(Self.document) == Self.document)
    }

    @Test func splitKeepsFieldsItDoesNotKnow() {
        let changed = HerdrStore.splitting(Self.document, terminal: "t1", adding: "t2", paneID: "q", wrapperID: "w", axis: "row")
        let tab = changed["spaces"].array[0]["tabs"].array[0]
        #expect(HerdrNode(tab["root"]).terminals == ["t1", "t2"])
        #expect(tab["extra"].int == 1)
        #expect(changed["spaces"].array[0]["color"].string == "teal")
        #expect(tab["root"]["children"].array[0]["size"]["weight"].number == 0.5)
    }

    @Test func splittingTheOtherWayNests() {
        let once = HerdrStore.splitting(Self.document, terminal: "t1", adding: "t2", paneID: "q", wrapperID: "w", axis: "row")
        let twice = HerdrStore.splitting(once, terminal: "t2", adding: "t3", paneID: "r", wrapperID: "x", axis: "column")
        let root = twice["spaces"].array[0]["tabs"].array[0]["root"]
        #expect(root["type"].string == "row")
        #expect(root["children"].array[1]["type"].string == "column")
        #expect(HerdrNode(root).terminals == ["t1", "t2", "t3"])
    }

    @Test func removingTheLastTerminalRemovesTheSpace() {
        let split = HerdrStore.splitting(Self.document, terminal: "t1", adding: "t2", paneID: "q", wrapperID: "w", axis: "row")
        let one = HerdrStore.removing(split, terminal: "t1")
        #expect(HerdrNode(one["spaces"].array[0]["tabs"].array[0]["root"]).terminals == ["t2"])
        #expect(HerdrStore.removing(one, terminal: "t2")["spaces"].array.isEmpty)
    }

    @Test func inboxFollowsHerdrsSharedLabels() {
        func agent(_ status: String, turn: Int, seen: String?) -> HerdrTerminal {
            var labels: [String: JSON] = [:]
            if let seen { labels["herdr.seen"] = .string(seen) }
            return HerdrTerminal(record: ["address": "t1", "status": ["state": .string(status)], "turn": .number(Double(turn)), "labels": .object(labels)])
        }
        #expect(agent("blocked", turn: 3, seen: "3").attention == .needsYou)
        #expect(agent("working", turn: 3, seen: "1").attention == .working)
        #expect(agent("idle", turn: 3, seen: "2").attention == .done)
        #expect(agent("idle", turn: 3, seen: "3").attention == .idle)
        #expect(agent("idle", turn: 3, seen: nil).attention == .idle)
        #expect(agent("done", turn: 3, seen: nil).attention == .done)
        let pinned = HerdrTerminal(record: ["address": "t2", "labels": ["herdr.pinned": "1"]])
        #expect(pinned.isPinned)
        #expect(HerdrTerminal(record: ["address": "t3", "status": ["state": "working", "title": "Fix CI"]]).headline == "Fix CI")
    }

    @Test func onlyTheMacSayingNoStopsRetrying() {
        #expect(HerdrStore.isRefusal("This device isn't paired with this Mac."))
        #expect(HerdrStore.isRefusal("Phone access is turned off on this Mac."))
        #expect(!HerdrStore.isRefusal("The connection to this Mac's terminals closed."))
    }

    @Test func wholeNumbersEncodeAsIntegers() {
        #expect(String(decoding: JSON.number(80).data(), as: UTF8.self) == "80")
    }

    @Test func statusReadsARecordOrAWord() {
        let terminal = HerdrTerminal(record: ["address": "t1", "status": ["state": "blocked", "app": "claude-code", "msg": "Allow?"]])
        #expect(terminal.status == .blocked)
        #expect(terminal.displayName == "Claude Code")
        #expect(HerdrTerminal(record: ["address": "t2", "status": "idle"]).status == .idle)
        #expect(HerdrTerminal(record: ["address": "t3", "status": nil]).isAgent == false)
    }
}

@Suite struct TimelineTests {
    @Test func aCompactionSummaryIsNotShownAsYourMessage() {
        var timeline = SessionTimeline()
        timeline.append([
            ChatItem(id: "a", kind: .user, text: "Fix the build"),
            ChatItem(id: "b", kind: .system, text: "Conversation compacted"),
            ChatItem(id: "c", kind: .user, text: "This session is being continued from a previous conversation that ran out of context. The summary below covers…"),
            ChatItem(id: "d", kind: .user, text: "wait, one more thing"),
        ], provider: .claude)
        #expect(timeline.rows.map(\.item.id) == ["a", "b", "d"])
    }

    @Test func aPlanWaitingForAnAnswerIsReadWhole() {
        var timeline = SessionTimeline()
        timeline.append([ChatItem(id: "p", kind: .toolUse, text: ##"{"plan":"# Plan\n\n1. Do it","planFilePath":"/x.md"}"##,
                                  toolName: "ExitPlanMode", toolCallID: "call")], provider: .claude)
        #expect(timeline.proposedPlan == "# Plan\n\n1. Do it")
        timeline.append([ChatItem(id: "r", kind: .toolResult, text: "User approved", toolCallID: "call")], provider: .claude)
        #expect(timeline.proposedPlan == nil)
    }
}

#if os(macOS)
/// Against a real engine in a private session. Skipped without `HC_SESSION=test-…`.
@MainActor @Suite struct EngineTests {
    nonisolated static var session: String? {
        ProcessInfo.processInfo.environment["HC_SESSION"].flatMap { $0.hasPrefix("test-") ? $0 : nil }
    }

    static func makeStore() -> HerdrStore {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(NSHomeDirectory())/.local/bin:" + (environment["PATH"] ?? "")
        let hc = "\(NSHomeDirectory())/.local/bin/hc"
        return HerdrStore { ProcessTransport(hc: hc, environment: environment) }
    }

    static func until(_ what: String, seconds: Double = 30, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { throw HerdrError("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test(.enabled(if: session != nil)) func spacesTabsSplitsAndATerminalStream() async throws {
        let store = Self.makeStore()
        store.connect()
        defer { store.disconnect() }
        try await Self.until("connecting") { store.isConnected }

        let first = try await store.newSpace(folder: "/tmp", name: "from-test")
        let space = try #require(store.layout.place(of: first)?.space)
        #expect(space.name == "from-test")
        let tabbed = try await store.newTab(in: space.id)
        #expect(store.layout.place(of: tabbed)?.space.tabs.count == 2)
        let split = try await store.split(tabbed, vertically: false)
        #expect(store.layout.place(of: split)?.tab.root.terminals == [tabbed, split])

        // Terminal bytes both ways, with the frames carrying them.
        final class Output: @unchecked Sendable {
            let lock = NSLock(); var text = ""
            func add(_ data: Data) { lock.lock(); text += String(decoding: data, as: UTF8.self); lock.unlock() }
            var value: String { lock.lock(); defer { lock.unlock() }; return text }
        }
        let output = Output()
        let attachment = try await store.attach(tabbed, cols: 90, rows: 30, observe: false, history: 0, resumed: false) { kind, data in
            if kind == .data { output.add(data) }
        }
        attachment.connection.send(channel: attachment.channel, kind: .data, payload: Data("echo stream-$((40+2))\n".utf8))
        try await Self.until("output") { output.value.contains("stream-42") }
        try await Self.until("the size to arrive") { store.terminals[tabbed]?.cols == 90 }
        attachment.connection.close(channel: attachment.channel)

        // A status report reaches the list, and the choice reaches the program.
        let agent = try await store.newTab(in: space.id, argv: ["sh", "-c", #"printf '\033]7501;state=blocked:app=claude-code\033\\'; stty -icanon -echo; k=$(dd bs=1 count=1 2>/dev/null); echo "GOT:$k"; printf '\033]7501;state=idle:app=claude-code\033\\'; exec sleep 60"#])
        try await Self.until("the agent to block") { store.terminals[agent]?.status == .blocked }
        #expect(store.agents.first?.address == agent)
        try await store.press(["2"], in: agent)
        try await Self.until("the agent to go idle") { store.terminals[agent]?.status == .idle }
        #expect(try await store.read(agent).contains("GOT:2"))

        let path = try await store.put(Data("hello".utf8), name: "note.txt", beside: tabbed)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "hello")

        // Closing panes takes them out; the last one takes its space.
        for address in [agent, split, tabbed, first] { try await store.close(address) }
        try await Self.until("the space to go") { !store.layout.spaces.contains { $0.id == space.id } }

        // A space can start with a program in place of a shell, in a tab named after it.
        let started = try await store.newSpace(folder: "/tmp", argv: ["sh", "-c", #"printf '\033]7501;state=idle:app=claude-code\033\\'; exec sleep 60"#], tabName: "Claude Code")
        #expect(store.layout.place(of: started)?.tab.name == "Claude Code")
        try await Self.until("the program to report") { store.terminals[started]?.isAgent == true }
        try await store.close(started)
    }

    /// An observer is told the terminal's real grid, before the paint drawn at it, and never sets it.
    @Test(.enabled(if: session != nil)) func anObserverHearsTheGridBeforeItsPaint() async throws {
        let store = Self.makeStore()
        store.connect()
        defer { store.disconnect() }
        try await Self.until("connecting") { store.isConnected }
        let address = try await store.newSpace(folder: "/tmp", name: "observer-test")
        defer { Task { try? await store.close(address) } }

        final class Frames: @unchecked Sendable {
            let lock = NSLock(); var list: [(HerdrFrame, Data)] = []
            func add(_ kind: HerdrFrame, _ data: Data) { lock.lock(); list.append((kind, data)); lock.unlock() }
            var value: [(HerdrFrame, Data)] { lock.lock(); defer { lock.unlock() }; return list }
        }
        func grid(_ data: Data) -> (Int, Int) {
            let bytes = [UInt8](data)
            return (Int(bytes[0]) | Int(bytes[1]) << 8, Int(bytes[2]) | Int(bytes[3]) << 8)
        }
        let active = try await store.attach(address, cols: 100, rows: 30, observe: false, history: 0, resumed: false) { _, _ in }
        try await Self.until("the size to arrive") { store.terminals[address]?.cols == 100 }
        #expect(active.resizeNotifications == false)

        let frames = Frames()
        let observer = try await store.attach(address, cols: 40, rows: 10, observe: true, history: 0, resumed: false) { kind, data in frames.add(kind, data) }
        #expect(observer.resizeNotifications)
        try await Self.until("the first grid") { frames.value.contains { $0.0 == .resize } }
        let first = try #require(frames.value.first { $0.0 == .resize })
        #expect(grid(first.1) == (100, 30))
        #expect(frames.value.first?.0 == .resize, "The grid comes before the first paint")
        #expect(store.terminals[address]?.cols == 100, "Watching never resizes")

        // Another screen changes the size: the observer hears the new grid.
        var payload = Data()
        withUnsafeBytes(of: UInt16(70).littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(20).littleEndian) { payload.append(contentsOf: $0) }
        active.connection.send(channel: active.channel, kind: .resize, payload: payload)
        try await Self.until("the new grid") { frames.value.contains { $0.0 == .resize && grid($0.1) == (70, 20) } }
        observer.connection.close(channel: observer.channel)
        active.connection.close(channel: active.channel)
    }

    @Test(.enabled(if: session != nil)) func reconnectsWhenTheLineDrops() async throws {
        let store = Self.makeStore()
        store.connect()
        defer { store.disconnect() }
        try await Self.until("connecting") { store.isConnected }
        let generation = store.generation
        store.dropForTesting()
        try await Self.until("reconnecting") { store.generation > generation && store.isConnected }
    }
}
#endif
