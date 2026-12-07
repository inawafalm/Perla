import Foundation
import PerlaKit
import Observation
import PerlaScreenClient
import SwiftUI

/// Everything you can open. One stack per Mac, rooted at Home.
enum Route: Hashable, Codable {
    /// This Mac: live stats, actions, its terminals.
    case mac
    case project(String)
    /// A Claude session, by its agent terminal id.
    case claude(String)
    case terminal(String)
    /// A project's repository, opened on a section.
    case repository(String, RepoSection)
    /// A file's changes, in a project.
    case diff(String, DiffTarget)
    case directory(String)
    case file(String)
    case screen
    /// One Mac window, streamed and fitted to the phone.
    case window(UInt32)
    case inbox
    case apps
    case processes
    /// Dev servers listening on the Mac.
    case ports
    /// A dev server opened in the in-app browser.
    case web(String)
    case transfer
    case shortcuts
}

extension Route {
    fileprivate var belongsToMacTab: Bool {
        switch self {
        case .mac, .screen, .window, .apps, .processes, .ports, .web, .transfer, .shortcuts: true
        default: false
        }
    }

}

/// A saved command for a project, e.g. "Run tests" → `npm test`.
struct ProjectCommand: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var command: String
    var notify = true
}

enum RepoSection: String, CaseIterable, Identifiable, Codable {
    case changes = "Changes", history = "History", branches = "Branches", files = "Files"
    var id: String { rawValue }
}

/// The sections inside a Mac.
enum MacTab: String, Hashable {
    case projects, mac
}

enum ConnectionState: Equatable {
    case disconnected, connecting, connected
    case failed(String)
}

/// Your own grouping of a Mac's projects (e.g. Production, Development).
struct ProjectGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Project paths, in your order.
    var projects: [String] = []
    var isCollapsed = false
}

struct DiffTarget: Hashable, Codable {
    var path: String
    var staged: Bool
    var untracked: Bool
}

/// One paired Mac: its connection, data and navigation. `Fleet` owns one per Mac.
@MainActor
@Observable
final class AppModel {
    let macID: String
    /// Your name for this Mac, if you renamed it.
    var customName: String?
    var displayName: String { customName ?? hello?.hostname ?? pairing?.host ?? "Mac" }
    /// The id this Mac gives itself, the same on every device that pairs with it. Kept so Siri and
    /// Shortcuts can name the Mac while it's offline.
    private(set) var machineID: String?
    /// The Mac said who it is for the first time, or it changed.
    @ObservationIgnored var onIdentified: (() -> Void)?
    /// The Mac you're looking at; others only keep Claude state and approvals fresh.
    var isSelected = false {
        didSet { if isSelected, !oldValue, state == .connected { Task { await refreshAll() } } }
    }

    var connectionTone: StatusTone {
        if !approvals.isEmpty { return .warning }
        switch state {
        case .connected: return .success
        case .connecting: return .neutral
        default: return .danger
        }
    }

    var connectionText: String {
        switch state {
        case .connected:
            if !approvals.isEmpty { return approvals.count == 1 ? "Needs you" : "\(approvals.count) need you" }
            return claudeSessions.contains { $0.state == .working } ? "Claude working" : "Connected"
        case .connecting: return "Connecting…"
        case .failed(let reason) where HerdrStore.isRefusal(reason): return reason
        case .disconnected, .failed: return "Offline"
        }
    }

    // Connection
    private(set) var pairing: Pairing?
    private(set) var state: ConnectionState = .disconnected { didSet { WidgetBridge.shared.setNeedsUpdate() } }
    private(set) var needsTailscaleHelp = false
    private(set) var hello: HelloInfo?
    @ObservationIgnored let connection = AgentConnection()
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectDelay: Double = 1
    @ObservationIgnored private var isActive = true

    // Mac data
    var status: MacStatus? { didSet { WidgetBridge.shared.setNeedsUpdate() } }
    var projects: [Project] = []
    /// The agents this Mac can start, such as Claude Code. Empty until asked for.
    var agentPrograms: [AgentProgram] = []
    var terminals: [TerminalInfo] = []
    var herdrSessions: [HerdrSession] = []
    var claudeSessions: [ClaudeSession] = [] { didSet { WidgetBridge.shared.setNeedsUpdate() } }
    var windows: [MacWindow] = []
    /// Saved commands by project path.
    var projectCommands: [String: [ProjectCommand]] = [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(projectCommands), forKey: "projectCommands.\(macID)") }
    }
    var projectGroups: [ProjectGroup] = [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(projectGroups), forKey: "projectGroups.\(macID)") }
    }
    var windowIcons: [String: Data] = [:]
    var approvals: [Approval] = [] { didSet { WidgetBridge.shared.setNeedsUpdate() } }
    var transcripts: [String: [ChatItem]] = [:]
    @ObservationIgnored private var watchedClaude = Set<String>()

    var currentProjectPath: String? {
        didSet {
            guard currentProjectPath != oldValue else { return }
            UserDefaults.standard.set(currentProjectPath, forKey: "currentProject.\(macID)")
        }
    }
    var currentProject: Project? {
        guard let path = currentProjectPath else { return nil }
        return projects.first { $0.path == path }
            ?? Project(path: path, name: URL(fileURLWithPath: path).lastPathComponent, branch: nil, lastModified: nil)
    }

    // Navigation, kept here so it survives fold/unfold.
    var tab = MacTab.mac
    /// Showing the Perla screens (streaming, volume, apps…) instead of this Mac's terminals.
    var showsControls = false
    /// Screens pushed over the current section. Setting it opens the section its first screen belongs to.
    var path: [Route] = [] {
        didSet {
            // The Mac section's root is the Mac page, so it isn't pushed again.
            if path.first == .mac { path.removeFirst() }
            if let first = path.first { tab = first.belongsToMacTab ? .mac : .projects }
            // Anything that opens a Perla screen, such as a notification, has to show it.
            if !path.isEmpty { showsControls = true }
        }
    }
    var showsPalette = false

    // Terminals
    @ObservationIgnored private var openTerminals: [String: TerminalSession] = [:]
    @ObservationIgnored private var terminalsByID: [UInt32: TerminalSession] = [:]

    var banner: String?

    /// This Mac's Herdr: its spaces, tabs, terminals and agents.
    let herdr = HerdrLink()
    /// This Mac's bots and your chats with them.
    let bots = MacBots()

    init(mac: SavedMac, pairing: Pairing) {
        macID = mac.id
        customName = mac.name
        machineID = mac.machine
        self.pairing = pairing
        currentProjectPath = UserDefaults.standard.string(forKey: "currentProject.\(mac.id)")
        if let data = UserDefaults.standard.data(forKey: "projectGroups.\(mac.id)"),
           let groups = try? JSONDecoder().decode([ProjectGroup].self, from: data) {
            projectGroups = groups
        }
        if let data = UserDefaults.standard.data(forKey: "projectCommands.\(mac.id)"),
           let commands = try? JSONDecoder().decode([String: [ProjectCommand]].self, from: data) {
            projectCommands = commands
        }
        bots.mac = self
        connection.onEvent = { [weak self] in self?.handle($0) }
        connection.onTerminalData = { [weak self] id, data in
            guard let self else { return }
            // A call's sound has a channel of its own.
            if id == CallAudio.channel { BotCall.shared.receive(data, from: self) } else { terminalsByID[id]?.receive(data) }
        }
        connection.onDisconnect = { [weak self] reason in self?.connectionDropped(reason) }
    }

    // MARK: Pairing & connection

    /// New token (or address) for this Mac: reconnect with it.
    func updatePairing(_ pairing: Pairing) {
        self.pairing = pairing
        needsTailscaleHelp = false
        reconnectDelay = 1
        connection.close()
        state = .disconnected
        Task { await connect() }
    }

    /// Stops for good; used when the Mac is removed.
    func disconnect() {
        isActive = false
        reconnectTask?.cancel()
        connection.close()
        herdr.stop()
        state = .disconnected
    }

    func connect() async {
        guard let pairing, state != .connecting else { return }
        reconnectTask?.cancel()
        state = .connecting
        do {
            hello = try await connection.connect(pairing)
            needsTailscaleHelp = false
            state = .connected
            if let id = hello?.machineID, id != machineID {
                machineID = id
                onIdentified?()
            }
            reconnectDelay = 1
            await afterConnect()
        } catch {
            let domain = (error as NSError).domain
            let unreachable = domain == NSURLErrorDomain || domain == NSPOSIXErrorDomain ||
                (error as? AgentFailure)?.message == AgentFailure.timeoutMessage
            needsTailscaleHelp = unreachable && PeerAddress.isTailscaleHost(pairing.host)
            state = .failed(error.localizedDescription)
            // The Mac said no, so asking again won't help. Coming back to the app tries once more.
            if !HerdrStore.isRefusal(error.localizedDescription) { scheduleReconnect() }
        }
    }

    func setActive(_ active: Bool) {
        isActive = active
        if active, pairing != nil, state != .connected { Task { await connect() } }
        if active { herdr.resume() }
    }

    private func connectionDropped(_ reason: String) {
        state = .failed(reason)
        BotCall.shared.dropped(self)
        for session in openTerminals.values { session.connectionLost(sessionEnded: false) }
        terminalsByID.removeAll()
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard isActive, pairing != nil else { return }
        reconnectTask?.cancel()
        let delay = reconnectDelay
        reconnectDelay = min(reconnectDelay * 2, 15)
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.connect()
        }
    }

    /// Connects to this Mac's terminals, with the Perla pairing there's nothing else to set up.
    func refreshHerdr() {
        guard let pairing else { return }
        herdr.connect(pairing, macID: macID)
        guard let store = herdr.store else { return }
        store.home = hello?.home
        // Only the Mac can read where an idle shell is; the agent reads it for us.
        store.lookUpFolders = { [weak self] pids in
            guard let self, case .processFolders(let found)? = try? await self.connection.request(.processFolders(pids: pids.map(Int32.init)), timeout: 10)
            else { return [:] }
            return Dictionary(found.compactMap { key, value in Int(key).map { ($0, value) } }, uniquingKeysWith: { a, _ in a })
        }
    }

    private func afterConnect() async {
        refreshHerdr()
        PushRegistrar.shared.connected(self)
        // Bots show for every Mac, selected or not.
        await bots.refresh()
        for session in openTerminals.values where session.wantsAttachment { await session.attach() }
        for name in watchedClaude { await loadTranscript(name) }
        // Approvals arrive with the hello; background Macs only need Claude state.
        guard isSelected else { return await refreshClaude() }
        await refreshAll()
        // Drop open screens whose terminal or session has gone.
        let isStale: (Route) -> Bool = { [self] route in
            switch route {
            case .terminal(let id): !terminals.contains { $0.id == id }
            case .claude(let name): !claudeSessions.contains { $0.name == name }
            default: false
            }
        }
        path.removeAll(where: isStale)
    }

    // MARK: Navigation

    /// Back to the top of the current section.
    func goHome() { path = [] }

    /// Going back to the Macs list closes this Mac, so opening it again starts on what's running.
    func resetNavigation() {
        path = []
        tab = .mac
        showsControls = false
        herdr.clearSelection()
    }

    /// Opens a project's page, then `route` on top of it.
    private func show(_ route: Route, in project: String?) {
        guard let project else { return path = [route] }
        currentProjectPath = project
        path = [.project(project), route]
    }

    /// The project a path belongs to, if it's inside one we know.
    func project(containing path: String) -> String? {
        projects.map(\.path).filter { path == $0 || path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    /// The repository's Changes list for a project.
    func showChanges(in project: String) {
        show(.repository(project, .changes), in: project)
    }

    /// Opens the diff of a file Claude touched, given its absolute path.
    func showDiff(ofFile file: String, in project: String) async {
        guard file.hasPrefix(project + "/") else { return show("\(file) is outside \(URL(fileURLWithPath: project).lastPathComponent).") }
        let relative = String(file.dropFirst(project.count + 1))
        guard case .gitStatus(let status)? = await perform(.gitStatus(repo: project)) else { return }
        guard let change = status.files.first(where: { $0.path == relative }) else {
            return show("No uncommitted changes in \(relative).")
        }
        let staged = change.hasStagedChange && !change.hasUnstagedChange
        currentProjectPath = project
        path = [.project(project), .repository(project, .changes),
                .diff(project, DiffTarget(path: relative, staged: staged, untracked: change.isUntracked))]
    }

    /// perladev://session/<name>, perladev://terminal/<id>, perladev://open/<mac|screen|inbox|home>
    func open(_ url: URL) {
        guard url.scheme == PDProtocol.urlScheme, let target = url.pathComponents.dropFirst().first else { return }
        switch url.host {
        case "session": openClaude(target)
        case "terminal": showTerminal(target)
        case "open":
            switch target {
            case "mac": path = [.mac]
            case "screen": path = [.mac, .screen]
            case "inbox": path = [.inbox]
            default: goHome()
            }
        default: break
        }
    }

    func refreshAll() async {
        async let s: Void = refreshStatus()
        async let p: Void = refreshProjects()
        async let t: Void = refreshTerminals()
        async let c: Void = refreshClaude()
        _ = await (s, p, t, c)
    }

    func refreshStatus() async {
        if case .status(let s)? = try? await connection.request(.status) { status = s }
    }

    // MARK: Project groups

    @discardableResult
    func addGroup(named name: String) -> UUID? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let group = ProjectGroup(name: name)
        projectGroups.append(group)
        return group.id
    }

    func renameGroup(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let i = projectGroups.firstIndex(where: { $0.id == id }) else { return }
        projectGroups[i].name = name
    }

    /// Its projects go back to Other projects; nothing on the Mac changes.
    func deleteGroup(_ id: UUID) {
        projectGroups.removeAll { $0.id == id }
    }

    func toggleGroup(_ id: UUID) {
        guard let i = projectGroups.firstIndex(where: { $0.id == id }) else { return }
        projectGroups[i].isCollapsed.toggle()
    }

    /// Puts a project in a group (nil = no group). A project is in at most one.
    func move(project path: String, to group: UUID?) {
        for i in projectGroups.indices { projectGroups[i].projects.removeAll { $0 == path } }
        guard let group, let i = projectGroups.firstIndex(where: { $0.id == group }) else { return }
        projectGroups[i].projects.append(path)
    }

    func group(of path: String) -> ProjectGroup? {
        projectGroups.first { $0.projects.contains(path) }
    }

    /// Windows open on the Mac, front to back, with previews.
    func refreshWindows() async throws {
        guard case .windows(let list) = try await connection.request(.windows) else { return }
        windows = list.windows
        windowIcons.merge(list.icons) { $1 }
    }

    /// The window list in the screen viewer's terms.
    func windowChoices() async throws -> [ScreenWindowChoice] {
        try await refreshWindows()
        return windows.map {
            ScreenWindowChoice(id: $0.id, app: $0.app, title: $0.title, thumbnail: $0.thumbnail,
                               icon: $0.bundleID.flatMap { windowIcons[$0] })
        }
    }

    /// Keep awake, sleep display. The agent answers with fresh status.
    func macAction(_ action: MacAction) async {
        if case .status(let s)? = await perform(.macAction(action)) { status = s }
    }

    func setVolume(_ volume: Int) async {
        if case .status(let s)? = await perform(.setVolume(volume)) { status = s }
    }

    /// A request whose failure isn't worth a banner (e.g. git status of a non-repo).
    func quietly(_ request: Request) async -> Response? {
        try? await connection.request(request)
    }

    func refreshProjects() async {
        if case .projects(let list)? = try? await connection.request(.projects, timeout: 60) {
            projects = list
            if currentProjectPath == nil { currentProjectPath = list.first?.path }
        }
    }

    /// Asks which agents this Mac can start. A Mac whose Perla is older than this question keeps the list empty.
    func refreshAgentPrograms() async {
        if case .agentPrograms(let list)? = try? await connection.request(.agentPrograms, timeout: 20) {
            agentPrograms = list
        }
    }

    func refreshTerminals() async {
        if case .terminals(let list)? = try? await connection.request(.terminals) { terminals = list }
        if case .herdrSessions(let list)? = try? await connection.request(.herdrSessions) { herdrSessions = list }
    }

    func refreshClaude() async {
        if case .claudeSessions(let list)? = try? await connection.request(.claudeSessions) { claudeSessions = list }
    }

    // MARK: Requests

    /// Sends a request; failures show in the banner and return nil.
    @discardableResult
    func perform(_ request: Request, timeout: Double = 30) async -> Response? {
        do {
            return try await connection.request(request, timeout: timeout)
        } catch {
            show(error)
            return nil
        }
    }

    func show(_ error: Error) { show(error.localizedDescription) }

    func show(_ message: String) {
        banner = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if banner == message { banner = nil }
        }
    }

    // MARK: Terminals

    func terminal(_ id: String) -> TerminalSession {
        if let existing = openTerminals[id] { return existing }
        let title = terminals.first { $0.id == id }?.title ?? id
        let session = TerminalSession(name: id, title: title, model: self)
        openTerminals[id] = session
        return session
    }

    func register(_ session: TerminalSession, id: UInt32) {
        terminalsByID[id] = session
    }

    func closeTerminal(_ id: String) {
        openTerminals.removeValue(forKey: id)?.detach()
    }

    /// Ends the process on the Mac.
    func killTerminal(_ id: String) async {
        closeTerminal(id)
        await perform(.terminalKill(id: id))
    }

    /// Runs a command in a new terminal and opens it. With `notify`, you get a
    /// notification when it ends, even if you've left that screen.
    func run(_ command: String, in cwd: String?, title: String? = nil, notify: Bool = true) async {
        guard case .terminalInfo(let info)? = await perform(.run(command: command, cwd: cwd, title: title, notify: notify))
        else { return }
        upsert(info)
        showTerminal(info.id)
    }

    /// A new login shell, like opening a Terminal window on the Mac.
    func newShell(cwd: String?) async {
        guard case .terminalInfo(let info)? = await perform(.terminalCreate(kind: .shell, cwd: cwd)) else { return }
        upsert(info)
        showTerminal(info.id)
    }

    /// Opens (or re-attaches to) a herdr session.
    func openHerdr(_ name: String) async {
        guard case .terminalInfo(let info)? = await perform(.terminalCreate(kind: .herdr(session: name), cwd: nil)) else { return }
        upsert(info)
        showTerminal(info.id)
    }

    /// Opens a terminal over its project's page, or over this Mac's page.
    func showTerminal(_ id: String) {
        guard path.last != .terminal(id) else { return }
        let cwd = terminals.first { $0.id == id }?.cwd
        if let project = cwd.flatMap(project(containing:)) {
            show(.terminal(id), in: project)
        } else {
            path = [.mac, .terminal(id)]
        }
    }

    private func upsert(_ info: TerminalInfo) {
        if let i = terminals.firstIndex(where: { $0.id == info.id }) { terminals[i] = info } else { terminals.append(info) }
    }

    // MARK: Claude

    func startClaude(in project: String) async {
        guard case .claudeSession(let session)? = await perform(.claudeStart(project: project)) else { return }
        if !claudeSessions.contains(where: { $0.name == session.name }) { claudeSessions.insert(session, at: 0) }
        openClaude(session.name)
    }

    func openClaude(_ name: String) {
        guard path.last != .claude(name) else { return }
        show(.claude(name), in: claudeSessions.first { $0.name == name }?.project)
    }

    func watchClaude(_ name: String) async {
        watchedClaude.insert(name)
        await loadTranscript(name)
    }

    private func loadTranscript(_ name: String) async {
        if case .claudeTranscript(let items)? = try? await connection.request(.claudeWatch(session: name)) {
            transcripts[name] = items
        }
    }

    func sendToClaude(_ name: String, text: String) async -> Bool {
        await perform(.claudeSend(session: name, text: text)) != nil
    }

    func resolve(_ approval: Approval, _ decision: ApprovalDecision) async {
        approvals.removeAll { $0.id == approval.id }
        await perform(.approvalResolve(id: approval.id, decision: decision))
    }

    // MARK: Events

    private func handle(_ event: Event) {
        switch event {
        case .terminalExited(let id):
            terminalsByID.removeValue(forKey: id)?.connectionLost(sessionEnded: true)
        case .terminalsChanged(let list):
            terminals = list
            claudeSessions.removeAll { session in !list.contains { $0.id == session.name } }
        case .claudeItems(let session, let items, let reset):
            if reset {
                transcripts[session] = items
            } else {
                var list = transcripts[session] ?? []
                let recent = Set(list.suffix(200).map(\.id))
                list.append(contentsOf: items.filter { !recent.contains($0.id) })
                transcripts[session] = list
            }
        case .claudeState(let session):
            if let i = claudeSessions.firstIndex(where: { $0.name == session.name }) {
                let wasWorking = claudeSessions[i].state == .working
                claudeSessions[i] = session
                if wasWorking, session.state == .idle, !isLooking(at: .claude(session.name)) {
                    Notifier.shared.claudeFinished(session, on: self)
                }
            } else {
                claudeSessions.insert(session, at: 0)
            }
        case .approvals(let list):
            let previous = Set(approvals.map(\.id))
            approvals = list
            for approval in list where !previous.contains(approval.id) {
                Notifier.shared.approvalRequested(approval, on: self)
            }
            Notifier.shared.approvalsResolved(Array(previous.subtracting(list.map(\.id))))
        case .notification(let title, let body):
            Notifier.shared.message(title: title, body: body, from: self)
        case .botMessage, .botsChanged:
            bots.handle(event)
        case .call(let update):
            BotCall.shared.handle(update, from: self)
        case .callFlush:
            BotCall.shared.flush(from: self)
        case .ring(let ring):
            BotCall.shared.handle(ring, from: self)
        }
    }

    /// The app is open on this Mac and showing `route`.
    private func isLooking(at route: Route) -> Bool {
        UIApplication.shared.applicationState == .active && isSelected && showsControls && path.last == route
    }
}
