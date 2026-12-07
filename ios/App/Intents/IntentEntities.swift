import AppIntents
import Foundation
import PerlaKit

// The things a command can name: a Mac, a project on one, an agent running on one.
//
// Siri finds them through `allEntities()`; there's no "search" command. What it reads about each is
// its display name and the properties marked `@Property`, so a Mac's address and pairing stay out.

// MARK: - Mac

struct MacEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery = MacQuery()

    /// The id the Mac gives itself, the same on every device (see `Fleet.entityID`).
    var id: String

    @Property(title: "Name", description: "What the person calls this Mac, such as Studio or MacBook. This is the name they say.")
    var name: String
    @Property(title: "Hostname", description: "The Mac's own name for itself, such as Sam's MacBook Pro. It can differ from the name the person gave it.")
    var hostname: String
    @Property(title: "Reachable", description: "Whether this Mac is answering right now. A Mac that's asleep, off, or off the network isn't, and commands sent to it fail.")
    var isReachable: Bool
    @Property(title: "Default Mac", description: "Whether this is the Mac a command goes to when the person doesn't say which Mac, as in “my Mac”.")
    var isDefault: Bool

    var displayRepresentation: DisplayRepresentation {
        var details: [String] = []
        if hostname != name { details.append(hostname) }
        if isDefault { details.append("Default") }
        if !isReachable { details.append("Offline") }
        return DisplayRepresentation(title: "\(name)", subtitle: details.isEmpty ? nil : "\(details.joined(separator: " · "))",
                                     image: .init(systemName: "laptopcomputer"))
    }

    /// `id` keeps the id that was asked for, so a shortcut saved under an older one still gets its Mac back.
    @MainActor
    init(_ mac: AppModel, id: String? = nil) {
        let fleet = Fleet.shared
        self.id = id ?? fleet.entityID(for: mac)
        name = mac.displayName
        hostname = mac.hello?.hostname ?? mac.pairing?.host ?? mac.displayName
        isReachable = mac.state == .connected
        isDefault = fleet.defaultMac === mac
    }
}

struct MacQuery: EnumerableEntityQuery, EntityStringQuery {
    @MainActor
    func allEntities() async throws -> [MacEntity] {
        Fleet.shared.macs.map { MacEntity($0) }
    }

    @MainActor
    func entities(for identifiers: [String]) async throws -> [MacEntity] {
        identifiers.compactMap { id in Fleet.shared.mac(entityID: id).map { MacEntity($0, id: id) } }
    }

    @MainActor
    func entities(matching string: String) async throws -> [MacEntity] {
        let macs = Fleet.shared.macs
        var found = NameMatch.find(string, in: macs, name: { $0.displayName })
        if found.isEmpty { found = NameMatch.find(string, in: macs, name: { $0.hello?.hostname ?? "" }) }
        return found.map { MacEntity($0) }
    }

    @MainActor
    func suggestedEntities() async throws -> [MacEntity] {
        Fleet.shared.macs.map { MacEntity($0) }
    }
}

extension Fleet {
    /// What Siri and Shortcuts call a Mac: the id it gives itself, so a shortcut made on the iPhone
    /// finds the same Mac on the iPad. Until its agent says (an older agent), or when two pairings
    /// reach one Mac, it's the pairing's own id.
    func entityID(for mac: AppModel) -> String {
        guard let machine = mac.machineID, macs.first(where: { $0.machineID == machine }) === mac else { return mac.macID }
        return machine
    }

    /// Either id finds the Mac, so a shortcut saved before the Mac had its own id still works.
    func mac(entityID id: String) -> AppModel? {
        macs.first { entityID(for: $0) == id } ?? macs.first { $0.macID == id || $0.machineID == id }
    }
}

// MARK: - Project

struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static let defaultQuery = ProjectQuery()

    /// The Mac it's on and its folder there, as `<mac>:<path>`. Ids saved before a project knew its Mac
    /// are the bare path, and mean the default Mac.
    var id: String

    @Property(title: "Name", description: "The project's name, which is the name of its folder, such as perla-ios.")
    var name: String
    @Property(title: "Folder", description: "The full path of the project's folder on its Mac, such as /Users/sam/Projects/perla-ios.")
    var path: String
    @Property(title: "Branch", description: "The git branch the project is on, such as main. Empty when the project isn't a git repository.")
    var branch: String?
    @Property(title: "Mac", description: "The name of the Mac this project is on. A project exists on one Mac only.")
    var macName: String
    /// With one Mac there's no need to say which Mac it's on.
    var showsMac = false

    var displayRepresentation: DisplayRepresentation {
        let details = [branch, showsMac ? macName : nil].compactMap { $0 }
        return DisplayRepresentation(title: "\(name)", subtitle: details.isEmpty ? nil : "\(details.joined(separator: " · "))",
                                     image: .init(systemName: "folder"))
    }

    @MainActor
    init(_ project: Project, on mac: AppModel, id: String? = nil) {
        self.id = id ?? Self.id(mac: Fleet.shared.entityID(for: mac), path: project.path)
        name = project.name
        path = project.path
        branch = project.branch
        macName = mac.displayName
        showsMac = Fleet.shared.macs.count > 1
    }

    static func id(mac: String, path: String) -> String { "\(mac):\(path)" }

    /// A path starts with a slash and a Mac's id has no colon, so the first colon divides them.
    static func parse(_ id: String) -> (mac: String?, path: String) {
        guard !id.hasPrefix("/"), let colon = id.firstIndex(of: ":") else { return (nil, id) }
        return (String(id[..<colon]), String(id[id.index(after: colon)...]))
    }

    /// The Mac an id names. One with no Mac in it, saved before projects knew theirs, means the default Mac.
    @MainActor
    static func mac(named key: String?) -> AppModel? {
        guard let key else { return Fleet.shared.defaultMac }
        return Fleet.shared.mac(entityID: key)
    }

    /// The Mac this project is on, connected, and its folder there.
    @MainActor
    func location() async throws -> (mac: AppModel, path: String) {
        let key = Self.parse(id)
        guard let mac = Self.mac(named: key.mac) else {
            throw IntentFailure("The Mac with \(name) isn't paired with Perla any more.")
        }
        return (try await IntentMacs.connected(mac), key.path)
    }
}

struct ProjectQuery: EnumerableEntityQuery, EntityStringQuery {
    /// Every project on every Mac that answers.
    @MainActor
    private func all() async -> [ProjectEntity] {
        var found: [ProjectEntity] = []
        for mac in await IntentMacs.reachable() {
            // Only the Mac you have open keeps its projects loaded.
            if mac.projects.isEmpty { await mac.refreshProjects() }
            found += mac.projects.map { ProjectEntity($0, on: mac) }
        }
        return found
    }

    func allEntities() async throws -> [ProjectEntity] { await all() }

    @MainActor
    func entities(for identifiers: [String]) async throws -> [ProjectEntity] {
        _ = await all()
        return identifiers.compactMap { id in
            let key = ProjectEntity.parse(id)
            guard let mac = ProjectEntity.mac(named: key.mac) else { return nil }
            if let project = mac.projects.first(where: { $0.path == key.path }) { return ProjectEntity(project, on: mac, id: id) }
            // A Mac that answered and doesn't have the project: it's gone.
            guard mac.state != .connected else { return nil }
            // An offline Mac can't say. Keep the project, so running the command says the Mac is unreachable.
            let name = URL(fileURLWithPath: key.path).lastPathComponent
            return ProjectEntity(Project(path: key.path, name: name, branch: nil, lastModified: nil), on: mac, id: id)
        }
    }

    func entities(matching string: String) async throws -> [ProjectEntity] {
        NameMatch.find(string, in: await all(), name: { $0.name })
    }

    func suggestedEntities() async throws -> [ProjectEntity] {
        Array(await all().prefix(40))
    }
}

// MARK: - Agent

/// Where an agent stands, by the inbox's rules.
enum AgentState: String, AppEnum {
    case needsYou = "needsYou"
    case working = "working"
    case done = "done"
    case idle = "idle"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent Status"
    static let caseDisplayRepresentations: [AgentState: DisplayRepresentation] = [
        .needsYou: DisplayRepresentation(title: "Needs You", subtitle: "Waiting for your answer before it goes on"),
        .working: DisplayRepresentation(title: "Working", subtitle: "Busy with its task"),
        .done: DisplayRepresentation(title: "Done", subtitle: "Finished, and nobody has looked yet"),
        .idle: DisplayRepresentation(title: "Idle", subtitle: "Finished and seen, with nothing to do"),
    ]

    init(_ attention: HerdrTerminal.Attention) {
        switch attention {
        case .needsYou: self = .needsYou
        case .working: self = .working
        case .done: self = .done
        case .idle: self = .idle
        }
    }

    var title: String {
        switch self {
        case .needsYou: "Needs You"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }

    var spoken: String {
        switch self {
        case .needsYou: "needs you"
        case .working: "is working"
        case .done: "is done"
        case .idle: "is idle"
        }
    }
}

/// A coding agent, such as Claude Code or Codex, running in one of a Mac's terminals.
struct AgentEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent"
    static let defaultQuery = AgentQuery()

    /// The Mac it's on and its terminal there, as `<mac>:<address>`. It lasts as long as the terminal does.
    var id: String

    @Property(title: "Name", description: "The name of the workspace the agent runs in, usually its project, such as api. This is what the person calls the agent.")
    var name: String
    @Property(title: "Task", description: "What the agent says it's working on, in its own words, such as Fix the flaky retry test.")
    var task: String
    @Property(title: "Program", description: "Which coding agent it is, such as Claude Code or Codex. Empty when it doesn't say.")
    var program: String?
    @Property(title: "Status", description: "Whether the agent needs the person, is working, is done, or is idle.")
    var status: AgentState
    @Property(title: "Question", description: "What the agent is waiting for the person to answer, when its status is Needs You and it says. Empty otherwise.")
    var question: String?
    @Property(title: "Folder", description: "The full path of the folder the agent is working in on its Mac.")
    var folder: String
    @Property(title: "Mac", description: "The name of the Mac this agent runs on.")
    var macName: String
    /// With one Mac there's no need to say which Mac it's on.
    var showsMac = false

    /// "api · Fix the flaky test", as on the agents board.
    var label: String { task == name ? name : "\(name) · \(task)" }

    var displayRepresentation: DisplayRepresentation {
        let details = [status.title, program, showsMac ? macName : nil].compactMap { $0 }
        return DisplayRepresentation(title: "\(label)", subtitle: "\(details.joined(separator: " · "))",
                                     image: .init(systemName: "sparkles"))
    }

    @MainActor
    init(_ terminal: HerdrTerminal, in store: HerdrStore, on mac: AppModel, id: String? = nil) {
        self.id = id ?? "\(Fleet.shared.entityID(for: mac)):\(terminal.address)"
        name = store.layout.place(of: terminal.address)?.space.displayName ?? terminal.displayName
        task = terminal.headline
        program = terminal.app.map(HerdrTerminal.agentName)
        status = AgentState(terminal.attention)
        question = terminal.message
        folder = terminal.folder
        macName = mac.displayName
        showsMac = Fleet.shared.macs.count > 1
    }

    /// The Mac's terminals, and this agent's terminal there, still running.
    @MainActor
    func location() async throws -> (mac: AppModel, store: HerdrStore, terminal: HerdrTerminal) {
        guard let colon = id.firstIndex(of: ":"), let mac = Fleet.shared.mac(entityID: String(id[..<colon])) else {
            throw IntentFailure("The Mac with \(label) isn't paired with Perla any more.")
        }
        let store = try await IntentMacs.agents(on: IntentMacs.connected(mac))
        guard let terminal = store.terminals[String(id[id.index(after: colon)...])], terminal.isLive else {
            throw IntentFailure("\(label) isn't running on \(mac.displayName) any more.")
        }
        return (mac, store, terminal)
    }
}

struct AgentQuery: EnumerableEntityQuery, EntityStringQuery {
    /// Every agent on every Mac that answers, most urgent first on each Mac.
    @MainActor
    static func all(on macs: [AppModel]? = nil) async -> [AgentEntity] {
        var found: [AgentEntity] = []
        var list = macs
        if list == nil { list = await IntentMacs.reachable() }
        for mac in list ?? [] {
            guard let store = try? await IntentMacs.agents(on: mac) else { continue }
            found += store.inbox.map { AgentEntity($0, in: store, on: mac) }
        }
        return found
    }

    func allEntities() async throws -> [AgentEntity] { await Self.all() }

    func entities(for identifiers: [String]) async throws -> [AgentEntity] {
        let all = await Self.all()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [AgentEntity] {
        let all = await Self.all()
        let named = NameMatch.find(string, in: all, name: { $0.name })
        return named.isEmpty ? NameMatch.find(string, in: all, name: { $0.label }) : named
    }

    func suggestedEntities() async throws -> [AgentEntity] { await Self.all() }
}
