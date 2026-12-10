import Foundation

public enum SessionProvider: String, Codable, Sendable {
    case claude, codex, grok

    public init?(command: String) {
        switch (command as NSString).lastPathComponent.lowercased() {
        case "claude", "claude-code", "claude code": self = .claude
        case "codex", "codex-cli": self = .codex
        case "grok", "grok-build", "grok build": self = .grok
        default: return nil
        }
    }

    public var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .grok: "Grok"
        }
    }
}

/// A conversation an agent had in a folder, to resume.
public struct PastSession: Codable, Sendable, Hashable, Identifiable {
    /// The agent's own session id, as `claude --resume` and `codex resume` take it.
    public var id: String
    public var provider: SessionProvider
    /// Its summary, else the first thing you asked.
    public var title: String
    /// When it was last written to.
    public var date: Date
    /// The agent still running it, so it opens instead of starting again.
    public var pid: Int32?

    public init(id: String, provider: SessionProvider, title: String, date: Date, pid: Int32? = nil) {
        self.id = id
        self.provider = provider
        self.title = title
        self.date = date
        self.pid = pid
    }
}

public struct SessionCursor: Codable, Equatable, Sendable {
    public var file: String
    public var offset: UInt64
    public init(file: String, offset: UInt64) { self.file = file; self.offset = offset }
}

public struct SessionPage: Codable, Sendable {
    public var start: SessionCursor
    public var end: SessionCursor
    public var reset: Bool
    public var items: [ChatItem]

    public init(start: SessionCursor, end: SessionCursor, reset: Bool, items: [ChatItem]) {
        self.start = start
        self.end = end
        self.reset = reset
        self.items = items
    }
}

extension ChatItem {
    /// The summary Claude Code writes for itself after compacting. A Mac agent from before 0.9.2 sends
    /// it as if you'd said it.
    var isCompactionSummary: Bool {
        kind == .user && text.hasPrefix("This session is being continued from a previous conversation")
    }
}

/// Tools can finish out of order. The call ID joins each result to its own disclosure.
public struct SessionTimeline: Sendable {
    public struct Row: Identifiable, Sendable {
        public var item: ChatItem
        public var result: ChatItem?
        public var id: String { item.id }
    }

    public struct Group: Identifiable, Sendable {
        public let id: String
        public fileprivate(set) var range: Range<Int>
        public let isActivity: Bool
    }

    public private(set) var groups: [Group] = []
    public private(set) var rows: [Row] = []
    private var latestToolIndex: Int?
    private var pendingTools: [Int] = []
    public var latestTool: Row? { (pendingTools.last ?? latestToolIndex).map { rows[$0] } }

    /// The plan Claude is asking to go ahead with: its last ExitPlanMode call, until that has an answer.
    public var proposedPlan: String? {
        guard let row = latestTool, row.result == nil, row.item.toolName == "ExitPlanMode" else { return nil }
        let text = row.item.text
        // An agent from before plans were read whole sends the call's input as JSON.
        if text.hasPrefix("{"), let input = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
           let plan = input["plan"] as? String { return plan }
        return text.isEmpty ? nil : text
    }

    private var calls: [String: Int] = [:]
    private var seen: Set<String> = []
    public init() {}

    public mutating func append(_ items: [ChatItem], provider: SessionProvider?) {
        for item in items where seen.insert(item.id).inserted && !item.isCompactionSummary {
            if item.kind == .user {
                latestToolIndex = nil
                pendingTools.removeAll(keepingCapacity: true)
            }
            if item.kind == .toolUse {
                latestToolIndex = rows.count
                if item.toolCallID != nil { pendingTools.append(rows.count) }
            }
            if item.kind == .toolResult, let id = item.toolCallID, let index = calls[id] {
                rows[index].result = item
                pendingTools.removeAll { $0 == index }
            } else if provider == .grok, [.user, .assistant].contains(item.kind), rows.last?.item.kind == item.kind {
                rows[rows.count - 1].item.text += item.text
            } else {
                if item.kind == .toolUse, let id = item.toolCallID { calls[id] = rows.count }
                let isActivity = item.kind == .toolUse || item.kind == .toolResult
                if isActivity, let last = groups.last, last.isActivity {
                    groups[groups.count - 1].range = last.range.lowerBound..<(rows.count + 1)
                } else {
                    groups.append(Group(id: item.id, range: rows.count..<(rows.count + 1), isActivity: isActivity))
                }
                rows.append(Row(item: item))
            }
        }
    }
}
