import Foundation

/// Which agents on one Mac need you, are working, or are done, at a glance: what the Live Activity
/// and the widgets show. Kept small on purpose, since an ActivityKit push carries at most 4 KB.
///
/// The Live Activity decodes it as its content state, so its coding has to stay plain:
/// dates as JSONEncoder writes them by default, which is also how ActivityKit reads them.
public struct AgentBoard: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable {
        case needsYou, working, done
    }

    public struct Agent: Codable, Hashable, Sendable, Identifiable {
        /// The terminal's address, such as `t7`.
        public var id: String
        /// The space it's in, else its own name.
        public var space: String
        /// What it says it's doing, else its title.
        public var task: String
        /// "Claude Code", "Codex".
        public var app: String?
        public var status: Status
        /// When its status last changed.
        public var since: Date?

        public init(id: String, space: String, task: String, app: String?, status: Status, since: Date?) {
            self.id = id
            self.space = space
            self.task = task
            self.app = app
            self.status = status
            self.since = since
        }
    }

    public var needsYou: Int
    public var working: Int
    public var done: Int
    /// The most urgent few, in inbox order.
    public var agents: [Agent]

    public init(needsYou: Int = 0, working: Int = 0, done: Int = 0, agents: [Agent] = []) {
        self.needsYou = needsYou
        self.working = working
        self.done = done
        self.agents = agents
    }

    /// Something is still going on: an agent works or waits for you.
    public var isActive: Bool { needsYou + working > 0 }
    public var isEmpty: Bool { needsYou + working + done == 0 }

    public static let limit = 4
    /// How many a widget with room for a list is given. Too many for a push, so those keep to `limit`.
    public static let rosterLimit = 12

    /// The same board listing only its first few agents, as a Live Activity carries it.
    public func listing(_ limit: Int = AgentBoard.limit) -> AgentBoard {
        var board = self
        board.agents = Array(agents.prefix(limit))
        return board
    }

    /// The board for one Mac, by Herdr's inbox rules: needs you, then done, then working, newest first in each.
    /// Helpers an agent started count under it, unless they need you themselves.
    public init(terminals: [String: HerdrTerminal], layout: HerdrLayout, limit: Int = AgentBoard.limit) {
        let shown = terminals.values.filter { terminal in
            guard terminal.isLive, terminal.isAgent, terminal.attention != .idle, terminal.showsAsAgent else { return false }
            guard let parent = terminal.parent, terminals[parent]?.isLive == true else { return true }
            return terminal.attention == .needsYou
        }
        .sorted { a, b in
            if a.attention != b.attention { return a.attention < b.attention }
            let (left, right) = (a.statusSince ?? .distantPast, b.statusSince ?? .distantPast)
            return left == right ? HerdrStore.isOrdered(a.address, b.address) : left > right
        }
        self.init(
            needsYou: shown.count { $0.attention == .needsYou },
            working: shown.count { $0.attention == .working },
            done: shown.count { $0.attention == .done },
            agents: shown.prefix(limit).map { terminal in
                Agent(id: terminal.address,
                      space: Self.clip(layout.place(of: terminal.address)?.space.displayName ?? terminal.displayName),
                      task: Self.clip(terminal.headline),
                      app: terminal.app.map(HerdrTerminal.agentName),
                      status: Self.status(terminal.attention),
                      since: terminal.statusSince)
            })
    }

    static func status(_ attention: HerdrTerminal.Attention) -> Status {
        switch attention {
        case .needsYou: .needsYou
        case .working, .idle: .working
        case .done: .done
        }
    }

    /// Long tasks would eat the push's 4 KB; the views cut them to a line anyway.
    static func clip(_ text: String, to length: Int = 60) -> String {
        text.count > length ? String(text.prefix(length - 1)) + "…" : text
    }
}

// MARK: - When to alert

/// Where an agent was the last time anyone looked, for telling what changed.
public struct AgentMark: Hashable, Sendable {
    public var attention: HerdrTerminal.Attention
    public var turn: Int

    public init(attention: HerdrTerminal.Attention, turn: Int) {
        self.attention = attention
        self.turn = turn
    }
}

/// An agent worth telling you about.
public struct AgentAlert: Hashable, Sendable {
    public enum Kind: String, Sendable { case needsYou, done }
    public var address: String
    public var kind: Kind

    public init(address: String, kind: Kind) {
        self.address = address
        self.kind = kind
    }
}

/// The in-app banner's rules (HerdrBanner), shared with the Mac's push notifications so both
/// speak up about the same things: an agent turning to "needs you", or finishing a new turn.
public enum AgentAlerts {
    /// Every running agent's mark.
    public static func marks(_ terminals: [String: HerdrTerminal]) -> [String: AgentMark] {
        var marks: [String: AgentMark] = [:]
        for terminal in terminals.values where terminal.isLive && terminal.isAgent {
            // A bot's finished turn is its message in the chat, so it never counts as done here.
            let attention = terminal.bot != nil && terminal.attention == .done ? .idle : terminal.attention
            marks[terminal.address] = AgentMark(attention: attention, turn: terminal.turn)
        }
        return marks
    }

    /// Only changes count, so connecting to a Mac full of waiting agents stays quiet,
    /// and so does an agent that just appeared.
    public static func changes(from before: [String: AgentMark], to after: [String: AgentMark]) -> [AgentAlert] {
        after.compactMap { address, mark -> AgentAlert? in
            guard let old = before[address] else { return nil }
            if mark.attention == .needsYou, old.attention != .needsYou { return AgentAlert(address: address, kind: .needsYou) }
            if mark.attention == .done, mark.turn > old.turn { return AgentAlert(address: address, kind: .done) }
            return nil
        }
        .sorted { $0.address.compare($1.address, options: .numeric) == .orderedAscending }
    }

    /// Still true a moment later. A prompt answered at once, or a turn someone watched finish
    /// (which marks it seen), isn't worth a notification.
    public static func holds(_ alert: AgentAlert, for terminal: HerdrTerminal?) -> Bool {
        guard let terminal, terminal.isLive, terminal.isAgent else { return false }
        switch alert.kind {
        case .needsYou: return terminal.attention == .needsYou
        case .done: return terminal.attention == .done && terminal.bot == nil
        }
    }

    /// "api · Fix the flaky test needs you", and what the agent asked, if it said.
    public static func text(for alert: AgentAlert, terminal: HerdrTerminal, layout: HerdrLayout) -> (title: String, body: String?) {
        // Named as on the board: its space, else its own name.
        let space = layout.place(of: terminal.address)?.space.displayName ?? terminal.displayName
        let task = terminal.headline
        let name = task == space ? space : "\(space) · \(task)"
        switch alert.kind {
        case .needsYou: return ("\(name) needs you", terminal.message)
        case .done: return ("\(name) is done", nil)
        }
    }
}
