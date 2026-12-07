import Foundation

/// What an agent says it is doing. Programs that don't report have none.
public enum HerdrStatus: String, Sendable, Hashable {
    case working, blocked, done, idle, error
}

/// One terminal in Herdr's engine.
public struct HerdrTerminal: Identifiable, Sendable, Hashable {
    /// `t7`: this terminal for as long as the engine knows it.
    public var address: String
    public var name: String?
    public var title: String?
    /// Where it is now, in the order the Herdr window uses: what runs in front, else the shell, else where it started.
    public var folder: String { foregroundFolder ?? shellFolder ?? startFolder }
    /// Where it started.
    public var startFolder: String
    /// The program in front's live folder, when the engine says.
    public var foregroundFolder: String?
    /// The shell's live folder, which only the Mac can read (from `pid`).
    public var shellFolder: String?
    /// The shell's process on the Mac.
    public var pid: Int?
    /// The program in front right now, such as `zsh` or `claude`.
    public var program: String?
    public private(set) var foregroundPID: Int32?
    public private(set) var foregroundCommand: String?
    public private(set) var sessionHint: UUID?

    public var provider: SessionProvider? {
        [app, foregroundCommand, program].compactMap { $0.flatMap(SessionProvider.init(command:)) }.first
    }

    mutating func apply(foreground: JSON) {
        foregroundPID = foreground["pid"].int.flatMap(Int32.init(exactly:))
        let argv = foreground["argv"].array.compactMap(\.string)
        foregroundCommand = argv.first.map { ($0 as NSString).lastPathComponent }
        program = foreground["name"].string ?? foregroundCommand
        foregroundFolder = foreground["cwd"].string
        sessionHint = nil
        if let i = argv.indices.first(where: { ["--session-id", "--resume", "-s", "-r"].contains(argv[$0]) }), i + 1 < argv.count {
            sessionHint = UUID(uuidString: argv[i+1])
        }
    }
    /// The agent's own name, such as `claude-code`, when it reports a status.
    public var app: String?
    public var status: HerdrStatus?
    /// What a blocked agent says it wants, when it says.
    public var message: String?
    /// What the agent says it's working on, such as "Fix the flaky retry test".
    public var task: String?
    /// When the status last changed.
    public var statusSince: Date?
    /// When the terminal was started.
    public var created: Date?
    /// When something last happened in it: an agent started or ended a turn, else when it was started.
    public var lastActive: Date? { statusSince ?? created }
    public var isLive: Bool
    public var cols: Int
    public var rows: Int
    /// Goes up each time the program stops working (herdr-core's `turn`).
    public var turn: Int
    /// The last turn someone looked at, on any Herdr client (`herdr.seen`). Nil when no client has said.
    public var seenTurn: Int?
    /// Pinned to the top of agent lists on every Herdr client (`herdr.pinned`).
    public var isPinned: Bool
    /// The terminal that started this one, for helpers an agent runs.
    public var parent: String?
    public var labels: [String: String]
    public var id: String { address }

    public var isAgent: Bool { status != nil }

    /// Where it belongs in an inbox, by Herdr's shared rules (docs/labels.md in herdr-app).
    public enum Attention: Int, Sendable, Comparable {
        case needsYou, done, working, idle
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public var attention: Attention {
        switch status {
        case .blocked, .error: return .needsYou
        case .working: return .working
        default:
            // Finished since anyone last looked. With no label, only an explicit "done" counts.
            if let seenTurn { return turn > seenTurn ? .done : .idle }
            return status == .done ? .done : .idle
        }
    }

    /// Finished a turn nobody has looked at yet: the blue dot.
    public var isUnread: Bool { attention == .done }

    public init(record: JSON) {
        address = record["address"].string ?? ""
        name = record["name"].string
        title = record["title"].string
        let foreground = record["foreground"]
        startFolder = record["cwd"].string ?? ""
        foregroundFolder = foreground["cwd"].string
        shellFolder = nil
        pid = record["pid"].int
        program = foreground["name"].string ?? record["argv"].array.first?.string.map { ($0 as NSString).lastPathComponent }
        isLive = (record["state"].string ?? "live") == "live"
        cols = record["cols"].int ?? 80
        rows = record["rows"].int ?? 24
        turn = record["turn"].int ?? 0
        parent = record["parent"].string
        labels = [:]
        seenTurn = nil
        isPinned = false
        task = nil
        statusSince = record["status_ms"].number.map { Date(timeIntervalSince1970: $0 / 1000) }
        created = record["created_ms"].number.map { Date(timeIntervalSince1970: $0 / 1000) }
        if !foreground.isNull {
            apply(foreground: foreground)
        } else if let command = record["argv"].array.first?.string, SessionProvider(command: command) != nil {
            // An agent started directly can itself be the terminal process.
            apply(foreground: record)
        }
        apply(status: record["status"])
        apply(labels: record["labels"])
    }

    /// Takes the whole label map, as every `labels` event carries it.
    public mutating func apply(labels record: JSON) {
        var next: [String: String] = [:]
        for (key, value) in record.object { if let text = value.string { next[key] = text } }
        labels = next
        seenTurn = next["herdr.seen"].flatMap { Int($0) }
        isPinned = !(next["herdr.pinned"] ?? "").isEmpty
    }

    /// Takes a status record, or null when the program cleared it.
    public mutating func apply(status record: JSON) {
        // A record, or just its word in shorter listings.
        status = (record["state"].string ?? record.string).flatMap(HerdrStatus.init(rawValue:))
        app = record["app"].string
        message = record["msg"].string.flatMap { $0.isEmpty ? nil : $0 }
        if let title = record["title"].string, !title.isEmpty { task = title }
    }

    /// What to call it in a list: the agent's task, else its window title, else its name.
    public var headline: String {
        if let task { return task }
        if let title, !title.isEmpty, title != program { return title }
        return displayName
    }

    /// The name to show: its own name, the agent's, or the program's.
    public var displayName: String {
        if let name, !name.isEmpty { return name }
        if let app { return HerdrTerminal.agentName(app) }
        return program ?? "Terminal"
    }

    public static func agentName(_ app: String) -> String {
        switch app {
        case "claude-code", "claude": "Claude Code"
        case "codex": "Codex"
        case "pi": "Pi"
        case "gemini": "Gemini"
        default: app.prefix(1).uppercased() + app.dropFirst()
        }
    }
}

/// A tab's arrangement of panes, as the Herdr window saved it.
public indirect enum HerdrNode: Sendable, Hashable {
    case terminal(id: String, address: String)
    case row(id: String, children: [HerdrNode])
    case column(id: String, children: [HerdrNode])
    /// Something this app doesn't draw, such as a mod's panel.
    case other(id: String)

    init(_ json: JSON) {
        let id = json["id"].string ?? UUID().uuidString
        switch json["type"].string {
        case "row": self = .row(id: id, children: json["children"].array.map(HerdrNode.init))
        case "column": self = .column(id: id, children: json["children"].array.map(HerdrNode.init))
        default:
            if let address = json["content"]["terminal"].string { self = .terminal(id: id, address: address) }
            else { self = .other(id: id) }
        }
    }

    /// Every terminal in the tab, in reading order.
    public var terminals: [String] {
        switch self {
        case .terminal(_, let address): [address]
        case .row(_, let children), .column(_, let children): children.flatMap(\.terminals)
        case .other: []
        }
    }
}

public struct HerdrTab: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var root: HerdrNode
}

public struct HerdrSpace: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    /// Where it was made.
    public var folder: String
    public var tabs: [HerdrTab]
    /// Where its first terminal is now. The store fills this in; it isn't part of the shared layout.
    public var liveFolder = ""

    /// A space without a name is called after where it is now, else where it was made, as in the Herdr window.
    public var displayName: String {
        if !name.isEmpty { return name }
        let folder = liveFolder.isEmpty ? self.folder : liveFolder
        let last = (folder as NSString).lastPathComponent
        if folder == NSHomeDirectory() || folder.range(of: #"^/Users/[^/]+$"#, options: .regularExpression) != nil { return "~" }
        return last.isEmpty ? "Space" : last
    }
}

/// The spaces and tabs the Herdr window keeps in the engine.
public struct HerdrLayout: Sendable, Hashable {
    public var spaces: [HerdrSpace] = []

    public init() {}

    public init(document: JSON) {
        spaces = Self.withoutRepeats(document)["spaces"].array.map { space in
            HerdrSpace(
                id: space["id"].string ?? UUID().uuidString, name: space["name"].string ?? "",
                folder: space["folder"].string ?? "",
                tabs: space["tabs"].array.map { tab in
                    HerdrTab(id: tab["id"].string ?? UUID().uuidString, name: tab["name"].string ?? "", root: HerdrNode(tab["root"]))
                })
        }
    }

    /// The document with each space and each tab in it once. Two screens that add the same tab at
    /// the same moment can leave it in twice, which a list would then show, and select, twice. The
    /// first one stays, and takes the other's name when it has none of its own.
    public static func withoutRepeats(_ document: JSON) -> JSON {
        guard case .object(var object) = document, case .array(let spaces)? = object["spaces"] else { return document }
        // An id's first place, and whether anything was in twice.
        func once(_ items: [JSON]) -> [JSON] {
            var kept: [JSON] = [], places: [String: Int] = [:]
            for item in items {
                guard let id = item["id"].string else { kept.append(item); continue }
                if let place = places[id] {
                    if (kept[place]["name"].string ?? "").isEmpty, let name = item["name"].string, !name.isEmpty,
                       case .object(var first) = kept[place] {
                        first["name"] = .string(name)
                        kept[place] = .object(first)
                    }
                } else {
                    places[id] = kept.count
                    kept.append(item)
                }
            }
            return kept
        }
        var seenTabs = Set<String>()
        let cleaned = once(spaces).map { space -> JSON in
            guard case .object(var spaceObject) = space, case .array(let tabs)? = spaceObject["tabs"] else { return space }
            // A tab belongs to one space: the first that has it.
            spaceObject["tabs"] = .array(once(tabs).filter { tab in tab["id"].string.map { seenTabs.insert($0).inserted } ?? true })
            return .object(spaceObject)
        }
        guard cleaned != spaces else { return document }
        object["spaces"] = .array(cleaned)
        return .object(object)
    }

    public func place(of address: String) -> (space: HerdrSpace, tab: HerdrTab)? {
        for space in spaces {
            for tab in space.tabs where tab.root.terminals.contains(address) { return (space, tab) }
        }
        return nil
    }
}
