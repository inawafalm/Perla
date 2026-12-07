import Foundation
import Observation

/// What the sidebar has selected: a space, or one agent wherever it lives.
public enum HerdrSelection: Hashable, Sendable {
    case space(String)
    case agent(String)
}

/// One Mac's Herdr: its terminals and agents, kept live, and the spaces the Herdr window arranges them in.
@MainActor
@Observable
public final class HerdrStore {
    public enum State: Equatable, Sendable {
        case connecting
        case connected
        case failed(String)
    }

    public static let documentName = "herdr-app"

    public private(set) var state = State.connecting
    public private(set) var terminals: [String: HerdrTerminal] = [:]
    public private(set) var layout = HerdrLayout()
    /// Terminals this device started. Nobody else is using them, so there's nothing to ask before taking them.
    public private(set) var startedHere = Set<String>()
    /// Goes up with each new connection, so attached terminals know to attach again.
    public private(set) var generation = 0
    /// What the engine on the other end says it supports (`hello.features`), such as `automatic_input`.
    public private(set) var features = Set<String>()

    // What this device is looking at. Other screens keep their own.
    public var selection: HerdrSelection?
    public var selectedTabs: [String: String] = [:]
    public var focusedTerminals: [String: String] = [:]

    /// Asks the Mac where each shell is now, by process. Only the Mac can read that; the engine says only for programs in front.
    @ObservationIgnored public var lookUpFolders: (([Int]) async -> [Int: String])?
    /// This Mac's home folder, where new spaces start unless told otherwise.
    public var home: String?
    @ObservationIgnored private var folderPoll: Task<Void, Never>?

    @ObservationIgnored private let makeTransport: () -> HerdrTransport
    @ObservationIgnored private var connection: HerdrConnection?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var retryDelay: TimeInterval = 0.5
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var eventBuffer = Data()
    @ObservationIgnored private var lastSeq: UInt64 = 0
    @ObservationIgnored private var lastHeard = Date()
    @ObservationIgnored private var document: JSON = ["spaces": []]
    @ObservationIgnored private var documentVersion = 0
    @ObservationIgnored private var documentReload: Task<Void, Never>?
    @ObservationIgnored private var attempt = 0
    /// The turn each agent was last looked at here, so `markSeen` writes once per turn.
    @ObservationIgnored private var looked: [String: Int] = [:]

    public let clientID: String

    public init(clientID: String = UUID().uuidString, makeTransport: @escaping () -> HerdrTransport) {
        self.clientID = clientID
        self.makeTransport = makeTransport
    }

    public var isConnected: Bool { state == .connected }

    // MARK: Lists

    /// Running terminals whose programs report a status, most urgent first.
    public var agents: [HerdrTerminal] {
        let order: [HerdrStatus: Int] = [.blocked: 0, .error: 1, .working: 2, .done: 3, .idle: 4]
        return terminals.values.filter { $0.isLive && $0.isAgent }.sorted { left, right in
            let (a, b) = (order[left.status ?? .idle] ?? 5, order[right.status ?? .idle] ?? 5)
            return a == b ? Self.isOrdered(left.address, right.address) : a < b
        }
    }

    /// `t2` before `t10`.
    nonisolated static func isOrdered(_ left: String, _ right: String) -> Bool {
        left.compare(right, options: .numeric) == .orderedAscending
    }

    /// Agents for an inbox: pinned first, then needs you, done, working, idle; newest first within each.
    public var inbox: [HerdrTerminal] {
        terminals.values.filter { $0.isLive && $0.isAgent && $0.showsAsAgent }.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            if a.attention != b.attention { return a.attention < b.attention }
            return (a.statusSince ?? .distantPast) > (b.statusSince ?? .distantPast)
        }
    }

    /// Helpers an agent started, as Herdr shows them under it.
    public func helpers(of address: String) -> [HerdrTerminal] {
        terminals.values.filter { $0.parent == address && $0.isLive }.sorted { Self.isOrdered($0.address, $1.address) }
    }

    public var liveTerminalCount: Int { terminals.values.count { $0.isLive } }

    /// A one-line count, such as "1 needs you · 2 working · 3 terminals".
    public var summary: String {
        let list = agents
        let waiting = list.count { $0.status == .blocked }, working = list.count { $0.status == .working }
        let others = liveTerminalCount - list.count
        let parts = [
            waiting > 0 ? "\(waiting) need\(waiting == 1 ? "s" : "") you" : nil,
            working > 0 ? "\(working) working" : nil,
            list.count - waiting - working > 0 ? "\(list.count - waiting - working) idle" : nil,
            others > 0 ? "\(others) terminal\(others == 1 ? "" : "s")" : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? "No terminals running" : parts.joined(separator: " · ")
    }

    /// The most urgent status in a set of terminals, for a space or tab's dot.
    public func status(of addresses: [String]) -> HerdrStatus? {
        let statuses = addresses.compactMap { terminals[$0]?.status }
        return [.blocked, .error, .working, .done].first { statuses.contains($0) }
    }

    /// The terminal to open when coming into this Mac.
    public var defaultSelection: HerdrSelection? {
        if let agent = agents.first(where: { layout.place(of: $0.address) != nil }), agent.status == .blocked { return .agent(agent.address) }
        if let selection, isValid(selection) { return selection }
        if let space = layout.spaces.first(where: { !$0.tabs.isEmpty }) { return .space(space.id) }
        return agents.first.map { .agent($0.address) }
    }

    public func isValid(_ selection: HerdrSelection) -> Bool {
        switch selection {
        case .space(let id): layout.spaces.contains { $0.id == id }
        case .agent(let address): terminals[address]?.isLive == true
        }
    }

    // MARK: Connection

    public func connect() {
        wanted = true
        guard connection == nil else { return }
        retryTask?.cancel()
        open()
    }

    public func disconnect() {
        wanted = false
        retryTask?.cancel()
        watchdog?.cancel()
        folderPoll?.cancel()
        connection?.close()
        connection = nil
    }

    /// Call when the app comes back. A suspended socket is usually dead without saying so.
    public func resume() {
        wanted = true
        if connection == nil {
            retryDelay = 0.5
            retryTask?.cancel()
            open()
        } else if Date().timeIntervalSince(lastHeard) > 20 {
            connection?.close()
        }
    }

    /// The Mac said no, as opposed to not answering.
    public nonisolated static func isRefusal(_ reason: String) -> Bool {
        reason.contains("isn't paired with this Mac") || reason.contains("turned off on this Mac")
    }

    func dropForTesting() { connection?.close() }

    private func open() {
        attempt += 1
        let current = attempt
        if state != .connected { state = .connecting }
        let connection = HerdrConnection(transport: makeTransport())
        self.connection = connection
        connection.onClose = { [weak self] reason in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.connectionEnded(current, reason: reason) }
            }
        }
        Task { [weak self] in
            do {
                let hello = try await connection.open()
                guard let self, self.attempt == current else { return }
                self.features = Set(hello["features"].array.compactMap(\.string))
                try await self.subscribe(on: connection)
                try await self.reloadDocument()
                self.retryDelay = 0.5
                self.lastHeard = Date()
                self.generation += 1
                self.state = .connected
                self.startWatchdog(current)
                self.startFolderPoll(current)
            } catch {
                guard let self, self.attempt == current else { return }
                // Closing is what reports the failure and retries.
                self.lastError = error.localizedDescription
                connection.close()
            }
        }
    }

    @ObservationIgnored private var lastError: String?

    private func connectionEnded(_ ended: Int, reason: String?) {
        guard ended == attempt else { return }
        connection = nil
        watchdog?.cancel()
        eventBuffer = Data()
        guard wanted else { return }
        let why = lastError ?? reason ?? "Can't reach this Mac's terminals."
        state = .failed(why)
        lastError = nil
        // Asking again won't help until something changes. `resume` or a new pairing tries again.
        if Self.isRefusal(why) { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 10)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.wanted, self.connection == nil else { return }
            self.open()
        }
    }

    /// The engine sends something at least every 15 seconds, so silence means a dead line.
    private func startWatchdog(_ current: Int) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self, self.attempt == current else { return }
                if Date().timeIntervalSince(self.lastHeard) > 40 { self.connection?.close() }
            }
        }
    }

    // MARK: Events

    private func subscribe(on connection: HerdrConnection) async throws {
        let reply = try await connection.call("events.subscribe")
        replaceTerminals(reply["terminals"])
        lastSeq = UInt64(reply["seq"].int ?? 0)
        eventBuffer = Data()
        guard let channel = reply["channel"].int else { throw HerdrError("This Mac's engine didn't start its event stream.") }
        connection.listen(channel: UInt32(channel)) { [weak self] kind, payload in
            guard kind == .data else {
                if kind == .close { DispatchQueue.main.async { connection.close() } }
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receiveEvents(payload) }
            }
        }
    }

    private func replaceTerminals(_ records: JSON) {
        var next: [String: HerdrTerminal] = [:]
        for record in records.array {
            let terminal = HerdrTerminal(record: record)
            next[terminal.address] = terminal
        }
        if next != terminals { terminals = next }
        refreshLiveFolders()
    }

    private func receiveEvents(_ data: Data) {
        lastHeard = Date()
        eventBuffer.append(data)
        while let end = eventBuffer.firstIndex(of: 0x0A) {
            let line = eventBuffer[eventBuffer.startIndex..<end]
            eventBuffer = Data(eventBuffer[eventBuffer.index(after: end)...])
            if let message = JSON.parse(line) { apply(message) }
        }
    }

    func apply(_ message: JSON) {
        let params = message["params"]
        let seq = UInt64(params["seq"].int ?? 0)
        switch message["method"].string {
        case "missed":
            replaceTerminals(params["terminals"])
            lastSeq = seq
            scheduleDocumentReload()
        case "event":
            guard seq > lastSeq else { return }
            lastSeq = seq
            apply(event: params["type"].string ?? "", terminal: params["terminal"].string, data: params["data"])
        default:
            break
        }
    }

    private func apply(event type: String, terminal address: String?, data: JSON) {
        if type == "doc" {
            if data["name"].string == Self.documentName, data["machine"].isNull { scheduleDocumentReload() }
            return
        }
        guard let address else { return }
        defer { if ["created", "restarted", "removed", "foreground", "lost"].contains(type) { refreshLiveFolders() } }
        switch type {
        case "created", "restarted": terminals[address] = HerdrTerminal(record: data)
        case "removed": terminals[address] = nil
        case "finished":
            terminals[address]?.isLive = false
            terminals[address]?.apply(status: .null)
        case "lost":
            terminals[address]?.apply(foreground: .null)
            terminals[address]?.pid = nil
        case "status":
            terminals[address]?.apply(status: data["status"])
            terminals[address]?.statusSince = Date()
        case "turn": if let turn = data["turn"].int { terminals[address]?.turn = turn }
        case "labels":
            if terminals[address] == nil, !data["record"].isNull { terminals[address] = HerdrTerminal(record: data["record"]) }
            terminals[address]?.apply(labels: data["labels"])
        case "title": terminals[address]?.title = data["title"].string
        case "size":
            terminals[address]?.cols = data["cols"].int ?? terminals[address]?.cols ?? 80
            terminals[address]?.rows = data["rows"].int ?? terminals[address]?.rows ?? 24
        case "foreground":
            terminals[address]?.apply(foreground: data)
        default: break
        }
    }

    // MARK: Layout

    private func scheduleDocumentReload() {
        guard documentReload == nil else { return }
        documentReload = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard let self else { return }
            self.documentReload = nil
            try? await self.reloadDocument()
        }
    }

    private func reloadDocument() async throws {
        guard let connection else { return }
        let reply = try await connection.call("doc.get", ["name": .string(Self.documentName)])
        adopt(document: reply["value"], version: reply["version"].int ?? 0)
    }

    private func adopt(document value: JSON, version: Int) {
        document = value.isNull ? ["spaces": []] : value
        documentVersion = version
        let next = withLiveFolders(HerdrLayout(document: document))
        if next != layout { layout = next }
    }

    /// Each space's live folder: its first terminal that has one, first tab first, as the Herdr window does.
    private func withLiveFolders(_ layout: HerdrLayout) -> HerdrLayout {
        var layout = layout
        for index in layout.spaces.indices {
            let terminals = layout.spaces[index].tabs.flatMap(\.root.terminals)
            layout.spaces[index].liveFolder = terminals.lazy.compactMap { self.terminals[$0]?.folder }.first { !$0.isEmpty } ?? ""
        }
        return layout
    }

    private func refreshLiveFolders() {
        let next = withLiveFolders(layout)
        if next != layout { layout = next }
    }

    /// Reads where idle shells are every few seconds while connected, as the Herdr window does.
    private func startFolderPoll(_ current: Int) {
        folderPoll?.cancel()
        guard lookUpFolders != nil else { return }
        folderPoll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.attempt == current else { return }
                await self.updateShellFolders()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// Asks the Mac now, for shells whose program in front doesn't say where it is.
    public func updateShellFolders() async {
        guard let lookUpFolders else { return }
        let pids = terminals.values.filter { $0.isLive && $0.foregroundFolder == nil }.compactMap(\.pid)
        guard !pids.isEmpty else { return }
        let found = await lookUpFolders(pids)
        guard !found.isEmpty else { return }
        var next = terminals
        for (address, terminal) in terminals {
            guard let pid = terminal.pid, let folder = found[pid], !folder.isEmpty else { continue }
            next[address]?.shellFolder = folder
        }
        if next != terminals {
            terminals = next
            refreshLiveFolders()
        }
    }

    /// Changes the shared layout, starting over if another screen changed it meanwhile.
    private func editDocument(_ edit: (inout JSON) -> Void) async throws {
        guard let connection else { throw HerdrError("Not connected to this Mac's terminals.") }
        for _ in 0..<5 {
            let current = try await connection.call("doc.get", ["name": .string(Self.documentName)])
            var value = current["value"].isNull ? ["spaces": []] as JSON : current["value"]
            let version = current["version"].int ?? 0
            edit(&value)
            // A space or tab that got in twice is put right with the next change.
            value = HerdrLayout.withoutRepeats(value)
            do {
                let written = try await connection.call("doc.set", ["name": .string(Self.documentName), "value": value, "version": .number(Double(version))])
                adopt(document: value, version: written["version"].int ?? version + 1)
                return
            } catch let error as HerdrError where error.kind == "conflict" {
                continue
            }
        }
        throw HerdrError("Another screen kept changing the layout. Try again.")
    }

    private static func newID(_ prefix: String) -> String {
        prefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    // MARK: Actions

    private func call(_ method: String, _ params: JSON) async throws -> JSON {
        guard let connection else { throw HerdrError("Not connected to this Mac's terminals.") }
        return try await connection.call(method, params)
    }

    /// Starts a terminal in a new tab of a space and shows it.
    @discardableResult
    public func newTab(in spaceID: String, argv: [String] = [], name: String = "") async throws -> String {
        guard let space = layout.spaces.first(where: { $0.id == spaceID }) else { throw HerdrError("That space is gone.") }
        let folder = focusedFolder(in: space)
        let tabID = Self.newID("tb"), paneID = Self.newID("p")
        let address = try await run(argv: argv, folder: folder, space: spaceID, tab: tabID)
        let root: JSON = ["id": .string(tabID), "type": "row", "children": [["id": .string(paneID), "type": "block", "content": ["terminal": .string(address)]]]]
        let tab: JSON = ["id": .string(tabID), "name": .string(name), "root": root]
        // Before the layout arrives, so the screen never shows the old tab with the new one in the strip.
        selectedTabs[spaceID] = tabID
        focusedTerminals[tabID] = address
        selection = .space(spaceID)
        try await editDocument { document in
            guard case .object(var object) = document, case .array(var spaces)? = object["spaces"] else { return }
            // The Mac's window may have put the new terminal in its tab already, from its labels.
            // Then the tab is there, without a name: adding it again would show it twice.
            for index in spaces.indices where spaces[index]["id"].string == spaceID {
                guard case .object(var spaceObject) = spaces[index] else { continue }
                var tabs = spaces[index]["tabs"].array
                if let there = tabs.firstIndex(where: { $0["id"].string == tabID }) {
                    if !name.isEmpty, (tabs[there]["name"].string ?? "").isEmpty, case .object(var tabObject) = tabs[there] {
                        tabObject["name"] = .string(name)
                        tabs[there] = .object(tabObject)
                    }
                } else {
                    tabs.append(tab)
                }
                spaceObject["tabs"] = .array(tabs)
                spaces[index] = .object(spaceObject)
            }
            object["spaces"] = .array(spaces)
            document = .object(object)
        }
        return address
    }

    /// Makes a space with one terminal in it and shows it. `argv` starts something other than a shell
    /// there, such as an agent, and `tabName` names its tab.
    @discardableResult
    public func newSpace(folder: String? = nil, name: String = "", argv: [String] = [], tabName: String = "") async throws -> String {
        // Unless told otherwise it starts at home, never wherever the engine itself happens to be.
        let folder = folder ?? home
        let spaceID = Self.newID("sp"), tabID = Self.newID("tb"), paneID = Self.newID("p")
        let address = try await run(argv: argv, folder: folder, space: spaceID, tab: tabID)
        let reply = try await call("terminal.get", ["terminal": .string(address)])
        let root: JSON = ["id": .string(tabID), "type": "row", "children": [["id": .string(paneID), "type": "block", "content": ["terminal": .string(address)]]]]
        let space: JSON = [
            "id": .string(spaceID), "name": .string(name), "folder": .string(folder ?? reply["cwd"].string ?? ""),
            "tabs": [["id": .string(tabID), "name": .string(tabName), "root": root]],
        ]
        try await editDocument { document in
            guard case .object(var object) = document else { return }
            var spaces = object["spaces"]?.array ?? []
            // The Mac's window may have made the space already, from the new terminal's labels.
            if let there = spaces.firstIndex(where: { $0["id"].string == spaceID }) {
                if case .object(var made) = spaces[there] {
                    if !name.isEmpty, (made["name"]?.string ?? "").isEmpty { made["name"] = .string(name) }
                    if !tabName.isEmpty, case .array(var tabs)? = made["tabs"],
                       let tab = tabs.firstIndex(where: { $0["id"].string == tabID }), (tabs[tab]["name"].string ?? "").isEmpty,
                       case .object(var tabObject) = tabs[tab] {
                        tabObject["name"] = .string(tabName)
                        tabs[tab] = .object(tabObject)
                        made["tabs"] = .array(tabs)
                    }
                    spaces[there] = .object(made)
                }
            } else {
                spaces.append(space)
            }
            object["spaces"] = .array(spaces)
            document = .object(object)
        }
        selection = .space(spaceID)
        return address
    }

    /// Starts a terminal beside another one and shows it.
    @discardableResult
    public func split(_ address: String, vertically: Bool, argv: [String] = []) async throws -> String {
        guard let place = layout.place(of: address) else { throw HerdrError("That terminal isn't in a tab.") }
        let added = try await run(argv: argv, folder: terminals[address]?.folder ?? place.space.folder, space: place.space.id, tab: place.tab.id)
        let paneID = Self.newID("p"), wrapperID = Self.newID("p")
        focusedTerminals[place.tab.id] = added
        selectedTabs[place.space.id] = place.tab.id
        selection = .space(place.space.id)
        try await editDocument { document in
            document = Self.splitting(document, terminal: address, adding: added, paneID: paneID, wrapperID: wrapperID, axis: vertically ? "column" : "row")
        }
        return added
    }

    /// Starts a terminal the way the Herdr window does, so it treats it as one of its own.
    private func run(argv: [String], folder: String?, space: String, tab: String) async throws -> String {
        var params: [String: JSON] = [
            "keep": true,
            "env": ["TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "herdr"],
            "labels": ["herdr.space": .string(space), "herdr.tab": .string(tab), "herdr.seen": "0"],
        ]
        if !argv.isEmpty {
            // Grok can close its transcript between turns. Give the new session an explicit identity.
            let command = argv == ["grok"] ? argv + ["--session-id", UUID().uuidString.lowercased()] : argv
            params["argv"] = .array(command.map(JSON.string))
        }
        if let folder, !folder.isEmpty { params["cwd"] = .string(folder) }
        let reply = try await call("terminal.run", .object(params))
        guard let address = reply["address"].string else { throw HerdrError("The terminal didn't start.") }
        startedHere.insert(address)
        // Its events can get here first, and they're newer than this reply.
        if terminals[address] == nil { terminals[address] = HerdrTerminal(record: reply) }
        return address
    }

    private func focusedFolder(in space: HerdrSpace) -> String? {
        let tab = space.tabs.first { $0.id == selectedTabs[space.id] } ?? space.tabs.first
        let address = tab.flatMap { focusedTerminals[$0.id] ?? $0.root.terminals.first }
        return address.flatMap { terminals[$0]?.folder } ?? (space.folder.isEmpty ? nil : space.folder)
    }

    /// Ends a terminal and takes its pane out of the layout.
    public func close(_ address: String) async throws {
        _ = try? await call("terminal.kill", ["terminal": .string(address)])
        try await editDocument { document in document = Self.removing(document, terminal: address) }
    }

    /// Someone here is looking at it: shares that on every Herdr client. Only ever raises it,
    /// and once per turn, so a "mark unread" from elsewhere isn't undone by a screen nobody watches.
    public func markSeen(_ address: String) {
        guard let terminal = terminals[address], terminal.isAgent, looked[address] != terminal.turn else { return }
        looked[address] = terminal.turn
        if let seen = terminal.seenTurn, seen >= terminal.turn { return }
        terminals[address]?.seenTurn = terminal.turn
        Task { try? await label(address, ["herdr.seen": String(terminal.turn)]) }
    }

    /// Brings the blue dot back.
    public func markUnread(_ address: String) {
        guard let terminal = terminals[address], terminal.turn > 0 else { return }
        terminals[address]?.seenTurn = terminal.turn - 1
        looked[address] = terminal.turn
        Task { try? await label(address, ["herdr.seen": String(terminal.turn - 1)]) }
    }

    public func setPinned(_ address: String, _ pinned: Bool) {
        terminals[address]?.isPinned = pinned
        Task { try? await label(address, ["herdr.pinned": pinned ? "1" : ""]) }
    }

    private func label(_ address: String, _ labels: [String: String]) async throws {
        _ = try await call("terminal.label", ["terminal": .string(address), "labels": .object(labels.mapValues(JSON.string))])
    }

    /// Renames a tab in the shared layout. An empty name goes back to its number.
    public func rename(tab tabID: String, to name: String) async throws {
        try await editDocument { document in
            guard case .object(var object) = document else { return }
            object["spaces"] = .array(document["spaces"].array.map { space in
                guard case .object(var spaceObject) = space else { return space }
                spaceObject["tabs"] = .array(space["tabs"].array.map { tab in
                    guard tab["id"].string == tabID, case .object(var tabObject) = tab else { return tab }
                    tabObject["name"] = .string(name)
                    return .object(tabObject)
                })
                return .object(spaceObject)
            })
            document = .object(object)
        }
    }

    /// Pastes text and presses Enter, the way Herdr's compose box does. `force` also types into a
    /// program that's asking something.
    public func compose(_ text: String, to address: String, force: Bool = false) async throws {
        _ = try await call("terminal.send", ["terminal": .string(address), "text": .string(text), "force": .bool(force)])
    }

    /// Presses the stop key.
    public func interrupt(_ address: String) async throws {
        _ = try await call("terminal.interrupt", ["terminal": .string(address)])
    }

    /// Presses named keys: `1`, `enter`, `esc`, `ctrl+c`.
    public func press(_ keys: [String], in address: String) async throws {
        _ = try await call("terminal.keys", ["terminal": .string(address), "keys": .array(keys.map(JSON.string))])
    }

    /// Pastes text and presses enter.
    public func send(text: String, to address: String) async throws {
        _ = try await call("terminal.send", ["terminal": .string(address), "text": .string(text)])
    }

    /// The terminal's screen as text, with `lines` of history above it. A full-screen program's
    /// history comes from the engine scrolling it, when it isn't busy.
    public func read(_ address: String, lines: Int = 0) async throws -> String {
        var params: [String: JSON] = ["terminal": .string(address)]
        if lines > 0 { params["lines"] = .number(Double(lines)) }
        return try await call("terminal.read", .object(params))["text"].string ?? ""
    }

    /// Copies a file next to a terminal and returns where it landed. At most 8 MB.
    public func put(_ data: Data, name: String, beside address: String) async throws -> String {
        let reply = try await call("terminal.put", ["terminal": .string(address), "name": .string(name), "data": .string(data.base64EncodedString())])
        guard let path = reply["path"].string else { throw HerdrError("The file didn't reach the Mac.") }
        return path
    }

    // MARK: Attach

    public struct Attachment: Sendable {
        public let channel: UInt32
        public let connection: HerdrConnection
        public let terminal: HerdrTerminal
        /// The engine confirmed it sends an observer the terminal's grid (RESIZE) before each repaint.
        public var resizeNotifications = false
        /// Terminal-generated replies can go as AUTOMATIC_INPUT, which doesn't count as someone typing.
        public var automaticInput = false
    }

    /// Joins a terminal. `observe` only watches: it never types or sets the size.
    public func attach(
        _ address: String, cols: Int, rows: Int, observe: Bool, history: Int, resumed: Bool,
        handler: @escaping HerdrConnection.StreamHandler
    ) async throws -> Attachment {
        guard let connection else { throw HerdrError("Not connected to this Mac's terminals.") }
        let reply = try await connection.call("terminal.attach", [
            "terminal": .string(address), "cols": .number(Double(cols)), "rows": .number(Double(rows)),
            "observe": .bool(observe), "history": .number(Double(history)), "resumed": .bool(resumed),
            "resize_notifications": .bool(observe),
        ])
        guard let channel = reply["channel"].int else { throw HerdrError("That terminal didn't open.") }
        connection.listen(channel: UInt32(channel), handler: handler)
        var attachment = Attachment(channel: UInt32(channel), connection: connection, terminal: HerdrTerminal(record: reply["terminal"]))
        attachment.resizeNotifications = observe && reply["resize_notifications"].bool == true
        // Both ends have to say so: an engine that doesn't know kind 6 drops it.
        attachment.automaticInput = reply["automatic_input"].bool == true && features.contains("automatic_input")
        return attachment
    }

    // MARK: Editing the layout tree

    nonisolated static func splitting(_ document: JSON, terminal: String, adding: String, paneID: String, wrapperID: String, axis: String) -> JSON {
        let added: JSON = ["id": .string(paneID), "type": "block", "content": ["terminal": .string(adding)]]
        return mapTabs(document) { root in splitNode(root, terminal: terminal, added: added, wrapperID: wrapperID, axis: axis) ?? root }
    }

    /// Returns the changed tree, or nil if the terminal isn't in this one.
    private nonisolated static func splitNode(_ node: JSON, terminal: String, added: JSON, wrapperID: String, axis: String) -> JSON? {
        guard case .object(var object) = node else { return nil }
        let children = node["children"].array
        if let index = children.firstIndex(where: { $0["content"]["terminal"].string == terminal }) {
            var next = children
            if node["type"].string == axis || children.count == 1 {
                // Beside it in the same row or column; the two share its room.
                let share = children[index]["size"]["weight"].number ?? 1
                next[index] = setting(children[index], weight: share / 2)
                next.insert(setting(added, weight: share / 2), at: index + 1)
                object["type"] = .string(axis)
            } else {
                var old = children[index]
                let size = old["size"]
                if case .object(var oldObject) = old { oldObject["size"] = nil; old = .object(oldObject) }
                var wrapper: [String: JSON] = ["id": .string(wrapperID), "type": .string(axis), "children": [old, added]]
                if !size.isNull { wrapper["size"] = size }
                next[index] = .object(wrapper)
            }
            object["children"] = .array(next)
            return .object(object)
        }
        for index in children.indices {
            if let changed = splitNode(children[index], terminal: terminal, added: added, wrapperID: wrapperID, axis: axis) {
                var next = children
                next[index] = changed
                object["children"] = .array(next)
                return .object(object)
            }
        }
        return nil
    }

    private nonisolated static func setting(_ node: JSON, weight: Double) -> JSON {
        guard case .object(var object) = node else { return node }
        object["size"] = ["weight": .number(weight)]
        return .object(object)
    }

    nonisolated static func removing(_ document: JSON, terminal: String) -> JSON {
        guard case .object(var object) = document else { return document }
        object["spaces"] = .array(document["spaces"].array.compactMap { space -> JSON? in
            guard case .object(var spaceObject) = space else { return space }
            let tabs = space["tabs"].array.compactMap { tab -> JSON? in
                guard case .object(var tabObject) = tab else { return tab }
                guard let root = removeNode(tab["root"], terminal: terminal) else { return nil }
                tabObject["root"] = root
                return .object(tabObject)
            }
            // The last tab going takes its space with it, as in the Herdr window.
            if tabs.isEmpty, !space["tabs"].array.isEmpty { return nil }
            spaceObject["tabs"] = .array(tabs)
            return .object(spaceObject)
        })
        return .object(object)
    }

    /// Returns the tree without that terminal, or nil when nothing is left of it.
    private nonisolated static func removeNode(_ node: JSON, terminal: String) -> JSON? {
        if node["content"]["terminal"].string == terminal { return nil }
        guard case .object(var object) = node, object["children"] != nil else { return node }
        let children = node["children"].array.compactMap { removeNode($0, terminal: terminal) }
        if children.isEmpty, !node["children"].array.isEmpty { return nil }
        object["children"] = .array(children)
        return .object(object)
    }

    private nonisolated static func mapTabs(_ document: JSON, _ transform: (JSON) -> JSON) -> JSON {
        guard case .object(var object) = document else { return document }
        object["spaces"] = .array(document["spaces"].array.map { space in
            guard case .object(var spaceObject) = space else { return space }
            spaceObject["tabs"] = .array(space["tabs"].array.map { tab in
                guard case .object(var tabObject) = tab else { return tab }
                tabObject["root"] = transform(tab["root"])
                return .object(tabObject)
            })
            return .object(spaceObject)
        })
        return .object(object)
    }
}
