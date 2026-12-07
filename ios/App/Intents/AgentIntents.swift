import AppIntents
import Foundation
import PerlaKit

// The coding agents running on your Macs: what they're doing, telling them things, and answering
// what they ask.

struct AgentsStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Agents Status"
    static let description = IntentDescription(
        "Says which coding agents on your Macs need you, are working, or are done, with what each waiting one is asking, and returns them.",
        categoryName: "Agents", searchKeywords: ["what are my agents doing", "Claude", "Codex", "needs me", "waiting"],
        resultValueName: "Agents")

    @Parameter(title: "Mac", description: "Only this Mac's agents. Leave empty for the agents on every Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Get the agents on \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<[AgentEntity]> {
        guard !Fleet.shared.macs.isEmpty else { throw IntentFailure("Pair a Mac in Perla first.") }
        let macs: [AppModel]
        if let mac {
            macs = [try await IntentMacs.ready(mac)]
        } else {
            macs = await IntentMacs.reachable()
        }
        let wanted = mac == nil ? Fleet.shared.macs : macs
        let missed = wanted.filter { mac in !macs.contains { $0 === mac } }.map(\.displayName)
        guard !macs.isEmpty else { throw IntentFailure("Couldn't reach \(missed.spoken).") }

        let agents = await AgentQuery.all(on: macs)
        // Claude sessions the Perla agent runs ask through it rather than on their screen.
        let approvals = macs.flatMap { mac in mac.approvals.map { (mac: mac, approval: $0) } }
        let several = Fleet.shared.macs.count > 1

        let waiting = agents.filter { $0.status == .needsYou }
        let working = agents.count { $0.status == .working }, done = agents.count { $0.status == .done }
        var counts: [String] = []
        let needy = waiting.count + approvals.count
        if needy > 0 { counts.append("\(needy) need\(needy == 1 ? "s" : "") you") }
        if working > 0 { counts.append("\(working) \(working == 1 ? "is" : "are") working") }
        if done > 0 { counts.append("\(done) \(done == 1 ? "is" : "are") done") }

        var sentences: [String] = []
        if counts.isEmpty {
            sentences.append(agents.isEmpty ? "No agents are running." : "Your \(agents.count == 1 ? "agent is" : "\(agents.count) agents are") idle.")
        } else {
            let summary = counts.spoken
            sentences.append(summary.prefix(1).uppercased() + String(summary.dropFirst()) + ".")
        }
        for agent in waiting.prefix(3) {
            let place = several ? " on \(agent.macName)" : ""
            sentences.append(agent.question.map { "\(agent.label)\(place) asks: \($0)" } ?? "\(agent.label)\(place) is waiting for you.")
        }
        for (mac, approval) in approvals.prefix(3) {
            sentences.append("Claude\(several ? " on \(mac.displayName)" : "") wants to use \(approval.toolName): \(approval.summary)")
        }
        if !missed.isEmpty { sentences.append("Couldn't reach \(missed.spoken).") }
        return .result(value: agents, dialog: "\(sentences.joined(separator: " "))")
    }
}

struct MessageAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "Tell Coding Agent"
    static let description = IntentDescription(
        "Types an instruction into a coding agent's terminal on a Mac, such as Claude Code or Codex, and presses Return, so the agent starts working on it. It can wait until the agent stops and say how it ended. Not for texting or messaging a person.",
        categoryName: "Agents", searchKeywords: ["tell Claude", "tell my agent", "prompt", "ask the agent", "instruct"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Agent", description: "The running agent to message.")
    var agent: AgentEntity

    @Parameter(title: "Message", description: "What to tell the agent, in your own words. It's sent as written.",
               inputOptions: String.IntentInputOptions(multiline: true))
    var message: String

    @Parameter(title: "Wait Until It Stops",
               description: "Off returns as soon as the message is sent. On waits until the agent finishes or asks something, then says which.",
               default: false)
    var waitUntilDone: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Tell \(\.$agent): \(\.$message)") { \.$waitUntilDone }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<AgentEntity> {
        let (mac, store, terminal) = try await agent.location()
        let label = agent.label
        guard terminal.attention != .needsYou else {
            throw IntentFailure("\(label) is waiting for an answer first\(terminal.message.map { ": \($0)" } ?? "."). Answer it, then send your message.")
        }
        do {
            try await store.compose(message, to: terminal.address)
        } catch {
            throw IntentFailure("The message didn't reach \(label). \(error.localizedDescription)")
        }
        guard waitUntilDone else {
            return .result(value: AgentEntity(terminal, in: store, on: mac, id: agent.id), dialog: "Sent to \(label).")
        }
        let address = terminal.address, turn = terminal.turn
        let ended = try await outlasting("Waiting for \(label)") {
            try await Self.waitUntilStopped(address, in: store, after: turn, label: label)
        }
        let result = AgentEntity(ended, in: store, on: mac, id: agent.id)
        let outcome = ended.attention == .needsYou ? "\(label) needs you\(ended.message.map { ": \($0)" } ?? ".")" : "\(label) is done."
        return .result(value: result, dialog: "\(outcome)")
    }

    /// The agent's terminal once it has taken the message, worked, and stopped: finished, or asking something.
    @MainActor
    private static func waitUntilStopped(_ address: String, in store: HerdrStore, after turn: Int, label: String) async throws -> HerdrTerminal {
        var worked = false
        // An hour is longer than a turn takes; past that something is stuck.
        for second in 0..<3600 {
            try await Task.sleep(for: .seconds(1))
            guard let terminal = store.terminals[address], terminal.isLive else {
                throw IntentFailure("\(label) ended before it finished.")
            }
            if terminal.status == .working {
                worked = true
            } else if worked || terminal.turn > turn || second >= 20 {
                // Twenty seconds without starting means it took the message some other way; say where it stands.
                return terminal
            }
        }
        throw IntentFailure("\(label) is still working after an hour. Check it in Perla.")
    }
}

extension MessageAgentIntent: LongRunningIntent {}

struct StopAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Agent"
    static let description = IntentDescription(
        "Interrupts a coding agent, as pressing Escape in its terminal does. It stops what it's doing and waits for you; it isn't closed, and what it already changed stays.",
        categoryName: "Agents", searchKeywords: ["interrupt", "cancel", "halt", "stop Claude"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Agent", description: "The running agent to interrupt.")
    var agent: AgentEntity

    static var parameterSummary: some ParameterSummary { Summary("Stop \(\.$agent)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (_, store, terminal) = try await agent.location()
        do {
            try await store.interrupt(terminal.address)
        } catch {
            throw IntentFailure("Couldn't interrupt \(agent.label). \(error.localizedDescription)")
        }
        return .result(dialog: "Interrupted \(agent.label).")
    }
}

/// A quick answer to an agent's yes-or-no question.
enum AgentAnswer: String, AppEnum {
    case allow = "allow"
    case deny = "deny"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Answer"
    static let caseDisplayRepresentations: [AgentAnswer: DisplayRepresentation] = [
        .allow: DisplayRepresentation(title: "Allow", subtitle: "Says yes, this once, to what the agent asked"),
        .deny: DisplayRepresentation(title: "Deny", subtitle: "Says no, so the agent doesn't do it"),
    ]
}

struct AnswerAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "Answer Agent"
    static let description = IntentDescription(
        "Answers the question a coding agent is waiting on, such as whether it may run a command or edit a file. Allowing lets the agent do what it asked on your Mac.",
        categoryName: "Agents", searchKeywords: ["allow", "approve", "deny", "permission", "yes", "no"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Answer",
               description: "Allow says yes this once; Deny says no. Leave empty to choose from the options the agent itself offers.")
    var answer: AgentAnswer?

    @Parameter(title: "Agent", description: "The agent that's waiting. Leave empty when only one agent is waiting.")
    var agent: AgentEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Answer \(\.$agent) with \(\.$answer)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let asking: AgentEntity
        if let agent {
            asking = agent
        } else {
            let waiting = await AgentQuery.all().filter { $0.status == .needsYou }
            switch waiting.count {
            case 0: return .result(dialog: "\(try await answerApproval())")
            case 1: asking = waiting[0]
            default: asking = try await $agent.requestDisambiguation(among: waiting, dialog: "Which agent?")
            }
        }
        let (_, store, terminal) = try await asking.location()
        let label = asking.label
        guard let prompt = HerdrPrompt.parse(try await Self.screen(of: terminal, in: store)) else {
            throw IntentFailure(terminal.attention == .needsYou
                ? "\(label) is waiting, but not with a question Perla can answer from here. Open it in Perla."
                : "\(label) isn't asking anything right now.")
        }
        let asked = [terminal.message, prompt.question].compactMap { $0 }.joined(separator: " ")
        let choice: HerdrPrompt.Choice
        switch answer {
        case .allow:
            // "Yes", and not "Yes, and don't ask again", which would allow more than was asked.
            guard let yes = prompt.choices.first(where: { Self.says("yes", $0) && !$0.title.contains(",") })
                    ?? prompt.choices.first(where: { Self.says("yes", $0) }) else {
                throw IntentFailure("\(label) isn't asking a yes-or-no question. Its options are: \(prompt.choices.map(\.shortTitle).spoken).")
            }
            // You haven't seen the question, so hear it before saying yes.
            try await requestConfirmation(dialog: "\(label) asks: \(asked.isEmpty ? "for permission" : asked) Answer “\(yes.shortTitle)”?")
            choice = yes
        case .deny:
            guard let no = prompt.choices.first(where: { Self.says("no", $0) }) else {
                throw IntentFailure("\(label) isn't asking a yes-or-no question. Its options are: \(prompt.choices.map(\.shortTitle).spoken).")
            }
            choice = no
        case nil:
            let options = prompt.choices.map { IntentChoiceOption(title: "\($0.shortTitle)") }
            let picked = try await requestChoice(between: options + [.cancel], dialog: "\(label) asks: \(asked.isEmpty ? "Choose an answer." : asked)")
            guard let index = options.firstIndex(of: picked) else { throw IntentFailure("That isn't one of \(label)'s options.") }
            choice = prompt.choices[index]
        }
        // The question can change while you decide; pressing a key for a different one would answer the wrong thing.
        guard HerdrPrompt.parse(try await Self.screen(of: terminal, in: store))?.choices == prompt.choices else {
            throw IntentFailure("\(label)'s question changed. Ask what it needs again.")
        }
        do {
            try await store.type(presses: choice.presses, into: terminal.address)
        } catch {
            throw IntentFailure("The answer didn't reach \(label). \(error.localizedDescription)")
        }
        store.markSeen(terminal.address)
        return .result(dialog: "Answered \(label): \(choice.shortTitle).")
    }

    private static func says(_ word: String, _ choice: HerdrPrompt.Choice) -> Bool {
        choice.title.lowercased().hasPrefix(word)
    }

    @MainActor
    private static func screen(of terminal: HerdrTerminal, in store: HerdrStore) async throws -> String {
        do {
            return try await store.read(terminal.address)
        } catch {
            throw IntentFailure("Couldn't read what the agent is asking. \(error.localizedDescription)")
        }
    }

    /// No agent is asking on its screen. A Claude session the Perla agent runs asks through it instead.
    /// Returns what to say.
    @MainActor
    private func answerApproval() async throws -> String {
        guard let (owner, approval) = Fleet.shared.allApprovals.first else { throw IntentFailure("No agent is waiting for an answer.") }
        let asked = "Claude wants to use \(approval.toolName): \(approval.summary)"
        var allow = answer == .allow
        if answer == nil {
            let yes = IntentChoiceOption(title: "Allow"), no = IntentChoiceOption(title: "Deny")
            allow = try await requestChoice(between: [yes, no, .cancel], dialog: "\(asked)") == yes
        } else if allow {
            try await requestConfirmation(dialog: "\(asked) Allow it?")
        }
        guard owner.approvals.contains(where: { $0.id == approval.id }) else {
            throw IntentFailure("That question was already answered.")
        }
        let mac = try await IntentMacs.connected(owner)
        try await IntentMacs.ask(mac, .approvalResolve(id: approval.id, decision: allow ? .allow : .deny(reason: "Denied from iPhone")))
        mac.approvals.removeAll { $0.id == approval.id }
        return allow ? "Allowed \(approval.toolName)." : "Denied \(approval.toolName)."
    }
}

// MARK: - Claude Code, started by Perla

struct AskClaudeIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Claude on Mac"
    static let description = IntentDescription(
        "Sends a message to Claude Code in one of your projects on a Mac. It starts a Claude session there if the project has none.",
        categoryName: "Agents", searchKeywords: ["Claude Code", "start Claude", "new session"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Project", description: "The project to work in. Each project is on one of your Macs.")
    var project: ProjectEntity

    @Parameter(title: "Message", description: "What to ask Claude, in your own words. It's sent as written.",
               inputOptions: String.IntentInputOptions(multiline: true))
    var message: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask Claude in \(\.$project): \(\.$message)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (mac, path) = try await project.location()
        await mac.refreshClaude()
        var session = mac.claudeSessions.first { $0.project == path }
        if session == nil {
            guard case .claudeSession(let started) = try await IntentMacs.ask(mac, .claudeStart(project: path)) else {
                throw IntentFailure("Couldn't start Claude in \(project.name).")
            }
            session = started
            // Claude needs a moment before it takes input.
            for _ in 0..<50 {
                if let state = mac.claudeSessions.first(where: { $0.name == started.name })?.state, state != .starting { break }
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        guard let session else { throw IntentFailure("Couldn't start Claude in \(project.name).") }
        try await IntentMacs.ask(mac, .claudeSend(session: session.name, text: message))
        return .result(dialog: "Sent to Claude in \(project.name).")
    }
}
