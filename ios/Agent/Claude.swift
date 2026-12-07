import Foundation
import PerlaKit

/// Claude Code sessions launched by Perla Dev. Each one runs in an agent
/// terminal (`claude-<project>`) with our hook settings, so the phone can show
/// it as a chat (from the transcript), answer permission prompts, and still
/// attach to the real CLI at any time. All state lives on `agent.queue`.
final class ClaudeManager {
    private unowned let agent: Agent

    private struct Tracked {
        var project: String
        var state: ClaudeState
        var transcriptPath: String?
        var offset = 0
        var partial = Data()
    }

    private struct Pending {
        var approval: Approval
        weak var hookClient: Client?
        var reply: (Response) -> Void
    }

    private var tracked: [String: Tracked] = [:]
    private var pending: [String: Pending] = [:]
    private var timer: DispatchSourceTimer?

    init(agent: Agent) { self.agent = agent }

    var pendingApprovals: [Approval] {
        pending.values.map(\.approval).sorted { $0.createdAt < $1.createdAt }
    }

    func start() {
        writeHookSettings()
        let timer = DispatchSource.makeTimerSource(queue: agent.queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.4)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    /// Hooks only for sessions we launch (`claude --settings <this file>`);
    /// the user's global ~/.claude/settings.json is left alone.
    private func writeHookSettings() {
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
        let command = "\(Shell.quote(exe)) hook"
        let quick: [[String: Any]] = [["hooks": [["type": "command", "command": command, "timeout": 10]]]]
        let settings: [String: Any] = [
            "hooks": [
                "SessionStart": quick,
                "UserPromptSubmit": quick,
                "Stop": quick,
                "PermissionRequest": [["matcher": "*", "hooks": [["type": "command", "command": command, "timeout": 900]]]],
            ],
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: AgentConfig.claudeSettingsURL, options: .atomic)
        } catch {
            log("could not write Claude hook settings: \(error)")
        }
    }

    // MARK: Sessions

    func start(project: String) throws -> ClaudeSession {
        let path = try PathPolicy.resolve(project)
        let terminal = try agent.terminals.create(.claude(project: path), cwd: path)
        if tracked[terminal.id] == nil { tracked[terminal.id] = Tracked(project: path, state: .starting) }
        return snapshot(terminal.id)!
    }

    func sessions() -> [ClaudeSession] {
        agent.terminals.list.compactMap { info in
            guard case .claude(let project) = info.kind else { return nil }
            if tracked[info.id] == nil { tracked[info.id] = Tracked(project: project, state: .idle) }
            return snapshot(info.id)
        }
    }

    /// The Claude terminal exited: forget it and drop its pending approvals.
    func terminalExited(_ id: String) {
        guard tracked.removeValue(forKey: id) != nil else { return }
        let stale = pending.filter { $0.value.approval.session == id }
        for (key, entry) in stale {
            pending.removeValue(forKey: key)
            entry.reply(.hookOutput(nil))
        }
        if !stale.isEmpty { agent.broadcast(.approvals(pendingApprovals)) }
    }

    private func snapshot(_ name: String) -> ClaudeSession? {
        guard let t = tracked[name] else { return nil }
        return ClaudeSession(name: name, project: t.project, state: t.state, transcriptPath: t.transcriptPath)
    }

    private func setState(_ name: String, _ state: ClaudeState) {
        guard tracked[name] != nil, tracked[name]?.state != state else { return }
        tracked[name]?.state = state
        if let s = snapshot(name) { agent.broadcast(.claudeState(s)) }
    }

    // MARK: Transcript watching (on queue)

    func watch(_ name: String, client: Client) throws -> [ChatItem] {
        if tracked[name] == nil {
            guard let info = agent.terminals.session(name)?.info, case .claude(let project) = info.kind else {
                throw AgentError("No Claude session named \(name)")
            }
            tracked[name] = Tracked(project: project, state: .idle)
        }
        tick() // flush pending deltas to existing watchers first
        client.watching.insert(name)
        guard let path = resolveTranscript(name) else { return [] }
        let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        let complete = data.lastIndex(of: UInt8(ascii: "\n")).map { data.prefix(through: $0) } ?? Data()
        if tracked[name]?.offset == 0 { tracked[name]?.offset = complete.count }
        let upTo = min(tracked[name]?.offset ?? complete.count, complete.count)
        return Array(Transcript.parse(complete.prefix(upTo)).suffix(400))
    }

    func clientDisconnected(_ client: Client) {
        let orphaned = pending.filter { $0.value.hookClient == nil || $0.value.hookClient === client }
        guard !orphaned.isEmpty else { return }
        for (id, entry) in orphaned {
            pending.removeValue(forKey: id)
            if pending.values.allSatisfy({ $0.approval.session != entry.approval.session }) {
                setState(entry.approval.session, .working)
            }
        }
        agent.broadcast(.approvals(pendingApprovals))
    }

    private func watchers(of name: String) -> [Client] {
        agent.phones.filter { $0.watching.contains(name) }
    }

    /// Uses the hook-reported transcript, falling back to the newest transcript
    /// in Claude's folder for the project.
    private func resolveTranscript(_ name: String) -> String? {
        guard let t = tracked[name] else { return nil }
        if let path = t.transcriptPath { return path }
        let folder = String(t.project.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let dir = URL(fileURLWithPath: PathPolicy.home).appendingPathComponent(".claude/projects/\(folder)")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files.filter { $0.pathExtension == "jsonl" }.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        return newest?.path
    }

    private func switchTranscript(_ name: String, to path: String) {
        guard tracked[name] != nil, tracked[name]?.transcriptPath != path else { return }
        tracked[name]?.transcriptPath = path
        tracked[name]?.offset = 0
        tracked[name]?.partial = Data()
        let clients = watchers(of: name)
        guard !clients.isEmpty else { return }
        let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        let complete = data.lastIndex(of: UInt8(ascii: "\n")).map { data.prefix(through: $0) } ?? Data()
        tracked[name]?.offset = complete.count
        let items = Array(Transcript.parse(complete).suffix(400))
        for c in clients { c.send(.event(.claudeItems(session: name, items: items, reset: true))) }
    }

    private func tick() {
        for name in tracked.keys {
            let clients = watchers(of: name)
            guard !clients.isEmpty, let path = resolveTranscript(name) else { continue }
            if tracked[name]?.transcriptPath == nil {
                tracked[name]?.transcriptPath = path
            }
            guard let handle = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? handle.close() }
            let size = Int((try? handle.seekToEnd()) ?? 0)
            var offset = tracked[name]?.offset ?? 0
            if size < offset { offset = 0; tracked[name]?.partial = Data() }
            guard size > offset else { continue }
            try? handle.seek(toOffset: UInt64(offset))
            let chunk = handle.readData(ofLength: size - offset)
            tracked[name]?.offset = offset + chunk.count

            var buffer = (tracked[name]?.partial ?? Data()) + chunk
            guard let lastNewline = buffer.lastIndex(of: UInt8(ascii: "\n")) else {
                tracked[name]?.partial = buffer
                continue
            }
            let complete = buffer.prefix(through: lastNewline)
            buffer = Data(buffer.suffix(from: lastNewline + 1))
            tracked[name]?.partial = buffer
            let items = Transcript.parse(complete)
            guard !items.isEmpty else { continue }
            for c in clients { c.send(.event(.claudeItems(session: name, items: items, reset: false))) }
        }
    }

    // MARK: Hooks and approvals (on queue)

    func handleHook(event: String, session: String, payload: String, client: Client, reply: @escaping (Response) -> Void) {
        let json = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] ?? [:]
        if tracked[session] == nil {
            tracked[session] = Tracked(project: json["cwd"] as? String ?? PathPolicy.home, state: .idle)
        }
        if let path = json["transcript_path"] as? String { switchTranscript(session, to: path) }

        switch event {
        case "SessionStart", "Stop":
            setState(session, .idle)
            reply(.hookOutput(nil))
        case "UserPromptSubmit":
            setState(session, .working)
            reply(.hookOutput(nil))
        case "PermissionRequest":
            // Nobody is watching on the phone: let Claude prompt in the terminal as usual.
            guard !agent.phones.isEmpty else {
                reply(.hookOutput(nil))
                return
            }
            let tool = json["tool_name"] as? String ?? "Tool"
            let input = json["tool_input"] as? [String: Any] ?? [:]
            let approval = Approval(id: UUID().uuidString, session: session, toolName: tool,
                                    summary: Transcript.summarize(tool: tool, input: input), createdAt: Date())
            pending[approval.id] = Pending(approval: approval, hookClient: client, reply: reply)
            setState(session, .waitingApproval)
            agent.broadcast(.approvals(pendingApprovals))
        default:
            reply(.hookOutput(nil))
        }
    }

    func resolve(_ id: String, decision: ApprovalDecision) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        let output: String?
        switch decision {
        case .allow:
            output = Self.permissionOutput(["behavior": "allow"])
        case .deny(let reason):
            output = Self.permissionOutput(["behavior": "deny", "message": reason.isEmpty ? "Denied from Perla Dev" : reason])
        case .askInTerminal:
            output = nil
        }
        entry.reply(.hookOutput(output))
        if pending.values.allSatisfy({ $0.approval.session != entry.approval.session }) {
            setState(entry.approval.session, .working)
        }
        agent.broadcast(.approvals(pendingApprovals))
    }

    private static func permissionOutput(_ decision: [String: String]) -> String? {
        let object: [String: Any] = [
            "hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision],
        ]
        return (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) }
    }
}
