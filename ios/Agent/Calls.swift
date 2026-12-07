import Foundation
import PerlaKit

/// Live calls with bots. A phone sends what its microphone hears and plays what comes back; this
/// holds the line to a realtime voice model, which talks as the bot. What the voice doesn't know,
/// or can't do, it asks the bot's brain, whose answer (`perla say`) it then says aloud.
/// One call a phone. All state lives on `agent.queue`.
final class CallManager {
    private unowned let agent: Agent

    private final class Call {
        let bot: String
        let name: String
        weak var client: Client?
        let route: RealtimeRoute
        let link: RealtimeLink
        let instructions: String
        var live = false
        /// Set up again without having what you say written down, after the provider refused that.
        var plain = false
        /// Tool calls already dealt with, as the provider can announce one twice.
        var answered = Set<String>()
        /// The tool call waiting for the bot's brain to answer.
        var waiting: String?
        /// The question has been typed into the brain, which was idle then: what it says next is the answer.
        var answerIsNext = false
        /// What the bot called to say, when it placed the call.
        var opening: String?
        /// It has said something, so what it called about isn't left unsaid.
        var spoke = false
        let started = Date()

        init(bot: String, name: String, client: Client, route: RealtimeRoute, link: RealtimeLink, instructions: String) {
            self.bot = bot
            self.name = name
            self.client = client
            self.route = route
            self.link = link
            self.instructions = instructions
        }
    }

    private var calls: [ObjectIdentifier: Call] = [:]
    /// Bots ringing you now, by bot, each with the turn it has: a later ring isn't ended by an earlier one's timer.
    private var rings: [String: (ring: Ring, turn: Int)] = [:]
    private var turns = 0

    /// How long a bot rings before it gives up and leaves a message.
    private static let ringTime: TimeInterval = {
        ProcessInfo.processInfo.environment["PERLA_RING_SECONDS"].flatMap(Double.init) ?? 30
    }()

    init(agent: Agent) { self.agent = agent }

    // MARK: A bot calling you (on queue)

    /// Every bot ringing right now.
    var ringing: [Ring] { rings.values.map(\.ring) }

    /// A bot's brain rings your phones (`perla call`). What comes back is told to the brain.
    func ring(_ bot: String, about text: String) throws -> String {
        guard let name = agent.bots.name(bot) else { throw AgentError("There's no bot called \(bot) on this Mac.") }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AgentError("perla call needs what you want to tell them.") }
        if calls.values.contains(where: { $0.bot == bot }) { throw AgentError("You're on a call with them already.") }
        turns += 1
        let turn = turns
        let ring = Ring(bot: bot, name: name, text: text, isRinging: true)
        rings[bot] = (ring, turn)
        agent.broadcast(.ring(ring))
        ringPush(ring)
        log("calls: \(name) is ringing")
        agent.queue.asyncAfter(deadline: .now() + Self.ringTime) { [weak self] in
            guard let self, let current = rings[bot], current.turn == turn else { return }
            missed(current.ring, why: "Missed call from \(name)")
        }
        return "Ringing. If they pick up you'll be talking; if not, what you wrote is left for them as a message."
    }

    /// Tells phones that are away, as a bot's message does. Set by main.
    var ringPush: (Ring) -> Void = { _ in }

    /// A phone picked up, or declined.
    func answer(_ bot: String, accept: Bool, on client: Client) throws {
        guard let current = rings[bot] else {
            // It stopped ringing a moment ago: picking up still gets you the bot.
            if accept { try start(bot, for: client) }
            return
        }
        guard accept else { return missed(current.ring, why: "You declined \(current.ring.name)'s call") }
        stop(current.ring)
        do {
            try start(bot, for: client, opening: current.ring.text)
        } catch {
            // No line to talk over: its words still reach you.
            leave(current.ring, why: "\(current.ring.name) called")
            throw error
        }
    }

    private func stop(_ ring: Ring) {
        rings[ring.bot] = nil
        var stopped = ring
        stopped.isRinging = false
        agent.broadcast(.ring(stopped))
    }

    private func missed(_ ring: Ring, why: String) {
        stop(ring)
        leave(ring, why: why)
    }

    /// What the bot called to say, left in the chat: aloud unless it's set to write.
    private func leave(_ ring: Ring, why: String) {
        agent.bots.remark(ring.bot, why)
        agent.bots.leave(ring.bot, ring.text, spoken: agent.bots.leavesVoice(ring.bot))
    }

    /// What the voice can ask for.
    /// A read-only bot gets no hands on the Mac: `canAct` leaves those tools out.
    private static func tools(person: String, canAct: Bool) -> [[String: Any]] {
        let all: [[String: Any]] = [
            ["type": "function", "name": "ask_brain",
             "description": "Hands a question or a task to your full self at the Mac, who can read \(person)'s projects and files, run coding agents, and remembers everything. Use it for anything you don't know for certain from this call, and for anything that needs doing. It takes a moment: say you're checking first. It returns what your brain found, for you to say in your own words.",
             "parameters": ["type": "object",
                            "properties": ["message": ["type": "string", "description": "What \(person) wants, in plain words, with what your brain needs to know to do it."]],
                            "required": ["message"]]],
            ["type": "function", "name": "agents_now",
             "description": "What every coding agent on the Mac is doing this second: which need \(person), which are working, which are done.",
             "parameters": ["type": "object", "properties": [String: Any]()]],
            ["type": "function", "name": "hang_up",
             "description": "Ends this call. Use it when \(person) says goodbye or asks you to hang up, after a word of goodbye.",
             "parameters": ["type": "object", "properties": [String: Any]()]],
            ["type": "function", "name": "open_app",
             "description": "Opens an app on \(person)'s Mac and brings it to the front, such as Safari, Xcode or Music.",
             "parameters": ["type": "object", "properties": ["name": ["type": "string", "description": "The app's name, such as Safari."]], "required": ["name"]]],
            ["type": "function", "name": "quit_app",
             "description": "Quits an app that's running on \(person)'s Mac.",
             "parameters": ["type": "object", "properties": ["name": ["type": "string", "description": "The app's name, such as Safari."]], "required": ["name"]]],
            ["type": "function", "name": "open_website",
             "description": "Opens a web page on \(person)'s Mac in its browser.",
             "parameters": ["type": "object", "properties": ["url": ["type": "string", "description": "The page's address, such as https://apple.com."]], "required": ["url"]]],
            ["type": "function", "name": "mac_control",
             "description": "Locks \(person)'s Mac, turns its display off, changes its volume, or controls what's playing on it.",
             "parameters": ["type": "object",
                            "properties": ["action": ["type": "string", "enum": Array(macActions.keys).sorted() + ["volume"],
                                                      "description": "What to do. volume sets the level given in `level`."],
                                           "level": ["type": "number", "description": "For volume: 0 (silent) to 100 (loudest)."]],
                            "required": ["action"]]],
        ]
        return canAct ? all : all.filter { !hands.contains($0["name"] as? String ?? "") }
    }

    /// The tools that change something on the Mac.
    private static let hands: Set<String> = ["open_app", "quit_app", "open_website", "mac_control"]

    /// What mac_control can do, by the word the voice uses. Sleeping, restarting and shutting down
    /// aren't here: a misheard word shouldn't end your work.
    private static let macActions: [String: MacAction] = [
        "lock": .lock, "display_off": .sleepDisplay, "play_pause": .playPause, "next_track": .nextTrack,
        "previous_track": .previousTrack, "mute": .mute, "unmute": .unmute,
    ]

    /// Does something on the Mac for the voice and says how it went, in words to work from. Off the agent's queue.
    private static func act(_ name: String, _ asked: JSON?) -> String {
        do {
            switch name {
            case "open_app":
                let wanted = asked?["name"].string ?? ""
                guard let app = closest(wanted, in: Apps.installed(), name: \.name) else { return "There's no app called \(wanted) on the Mac." }
                try Apps.launch(app.path)
                return "\(app.name) is open on the Mac."
            case "quit_app":
                let wanted = asked?["name"].string ?? ""
                guard let app = closest(wanted, in: Apps.running(), name: \.name) else { return "\(wanted) isn't running on the Mac." }
                try Apps.perform(.quit, pid: app.pid)
                return "\(app.name) was asked to quit."
            case "open_website":
                var address = (asked?["url"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !address.contains("://") { address = "https://" + address }
                // Web pages only: `open` would also run a file or another app's link.
                guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
                    return "That isn't a web address."
                }
                let result = try Shell.run("/usr/bin/open", [url.absoluteString])
                return result.ok ? "\(url.host ?? "The page") is open on the Mac." : "The Mac couldn't open it: \(result.combined)"
            default:
                let action = asked?["action"].string ?? ""
                if action == "volume" {
                    guard let level = asked?["level"].number else { return "Say how loud, from 0 to 100." }
                    try Sound.setVolume(Int(min(max(level, 0), 100)))
                    return "The Mac's volume is at \(Int(min(max(level, 0), 100)))."
                }
                guard let known = macActions[action] else { return "The Mac can't do \(action) from a call." }
                try SystemInfo.perform(known)
                return "Done."
            }
        } catch {
            return "That didn't work: \(error)"
        }
    }

    /// The item a spoken name most likely means: that name, else one starting with it, else one containing it.
    private static func closest<Item>(_ spoken: String, in items: [Item], name: (Item) -> String) -> Item? {
        let spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return nil }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return items.first { name($0).compare(spoken, options: options) == .orderedSame }
            ?? items.first { name($0).range(of: spoken, options: options.union(.anchored)) != nil }
            ?? items.first { name($0).range(of: spoken, options: options) != nil }
    }

    // MARK: Starting and ending (on queue)

    /// `opening` is what the bot called to say, when it placed the call itself.
    func start(_ bot: String, for client: Client, opening: String? = nil) throws {
        end(client)
        let context = try agent.bots.callContext(bot)
        let route = try Voice.callRoute(for: context.voice)
        let instructions = BotText.callInstructions(name: context.name, person: agent.bots.person, soul: context.soul,
                                                    memory: context.memory, recent: context.recent, opening: opening,
                                                    canAct: !agent.bots.isReadOnly(bot))
        let link = RealtimeLink(url: route.url, key: route.key, queue: agent.queue)
        let call = Call(bot: bot, name: context.name, client: client, route: route, link: link, instructions: instructions)
        call.opening = opening
        calls[ObjectIdentifier(client)] = call
        link.onEvent = { [weak self, weak call] event in
            if let self, let call { handle(event, in: call) }
        }
        link.onClose = { [weak self, weak call] reason in
            if let self, let call { finish(call, reason: "The call dropped." + (reason.map { " \($0)" } ?? "")) }
        }
        link.open()
        link.send(route.setup(instructions: instructions, tools: Self.tools(person: agent.bots.person, canAct: !agent.bots.isReadOnly(bot)), listens: true, transcribes: true))
        client.send(.event(.call(CallUpdate(bot: bot, state: .connecting))))
        log("calls: \(context.name) over \(route.provider)")
        // A provider that doesn't say the session is set still gets talked to.
        agent.queue.asyncAfter(deadline: .now() + 4) { [weak self, weak call] in
            if let self, let call, isCurrent(call) { goLive(call) }
        }
    }

    /// You hung up, or the phone went away.
    func end(_ client: Client) {
        guard let call = calls[ObjectIdentifier(client)] else { return }
        finish(call, reason: nil)
    }

    private func isCurrent(_ call: Call) -> Bool {
        calls.values.contains { $0 === call }
    }

    private func finish(_ call: Call, reason: String?) {
        guard isCurrent(call) else { return }
        calls = calls.filter { $0.value !== call }
        call.link.close()
        call.client?.send(.event(.call(CallUpdate(bot: call.bot, state: .ended, reason: reason))))
        if call.live { agent.bots.callEnded(call.bot, seconds: Date().timeIntervalSince(call.started)) }
        // It called to say something and the call ended before it had: the words are left as a message.
        if let opening = call.opening, !call.spoke {
            agent.bots.leave(call.bot, opening, spoken: agent.bots.leavesVoice(call.bot))
        }
        if let reason { log("calls: \(call.name) ended: \(reason)") }
    }

    private func goLive(_ call: Call) {
        guard !call.live else { return }
        call.live = true
        call.client?.send(.event(.call(CallUpdate(bot: call.bot, state: .live))))
        // It answers the phone: its first words are its own.
        call.link.send(["type": "response.create"])
    }

    // MARK: Sound (on queue)

    /// What the phone's microphone heard.
    func audio(from client: Client, _ samples: Data) {
        guard let call = calls[ObjectIdentifier(client)], call.live, !samples.isEmpty else { return }
        call.link.send(["type": "input_audio_buffer.append", "audio": samples.base64EncodedString()])
    }

    // MARK: What the voice service says (on queue)

    private func handle(_ event: JSON, in call: Call) {
        guard isCurrent(call) else { return }
        if let sound = Realtime.audio(in: event) {
            goLive(call)
            call.client?.sendTerminal(id: CallAudio.channel, bytes: sound)
            return
        }
        switch event["type"].string {
        case "session.updated":
            goLive(call)
        case "input_audio_buffer.speech_started":
            // You're talking over it: what it was saying stops.
            call.client?.send(.event(.callFlush))
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            if let said = event["transcript"].string {
                call.spoke = true
                agent.bots.spoken(call.bot, by: .bot, said)
            }
        case "conversation.item.input_audio_transcription.completed":
            if let said = event["transcript"].string { agent.bots.spoken(call.bot, by: .you, said) }
        case "response.function_call_arguments.done":
            tool(event["name"].string, id: event["call_id"].string, arguments: event["arguments"].string, in: call)
        case "response.done":
            for item in event["response"]["output"].array where item["type"].string == "function_call" {
                tool(item["name"].string, id: item["call_id"].string, arguments: item["arguments"].string, in: call)
            }
        case "error":
            let problem = Realtime.problem(in: event) ?? "The voice service reported an error."
            if !call.live, !call.plain, call.route.style == .openAI {
                // Most likely the writing down of what you say: the call matters more.
                call.plain = true
                call.link.send(call.route.setup(instructions: call.instructions, tools: Self.tools(person: agent.bots.person, canAct: !agent.bots.isReadOnly(call.bot)),
                                                listens: true, transcribes: false))
            } else if !call.live {
                finish(call, reason: problem)
            } else {
                log("calls: \(call.name): \(problem)")
            }
        default:
            break
        }
    }

    // MARK: Tools (on queue)

    private func tool(_ name: String?, id: String?, arguments: String?, in call: Call) {
        guard let id, call.answered.insert(id).inserted else { return }
        let asked = arguments.flatMap { JSON.parse(Data($0.utf8)) }
        switch name {
        case "ask_brain":
            guard let message = asked?["message"].string, !message.isEmpty else { return answer(id, "There was nothing to ask.", in: call) }
            call.waiting = id
            call.answerIsNext = false
            call.client?.send(.event(.call(CallUpdate(bot: call.bot, state: .live, isThinking: true))))
            agent.bots.ask(call.bot, message)
            // A call can't wait for long work. The brain's answer then comes as a message in the chat.
            agent.queue.asyncAfter(deadline: .now() + 150) { [weak self, weak call] in
                guard let self, let call, isCurrent(call), call.waiting == id else { return }
                call.waiting = nil
                answer(id, "That's taking longer than a call can wait. Tell them you're still on it and that you'll write to them in the chat when it's done.", in: call)
            }
        case "agents_now":
            // The board is read off the queue it blocks on.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let board = agent.roster()
                agent.queue.async { [weak self, weak call] in
                    if let self, let call, isCurrent(call) { answer(id, Self.words(for: board), in: call) }
                }
            }
        case "hang_up":
            // A moment for its goodbye to finish playing.
            agent.queue.asyncAfter(deadline: .now() + 2.5) { [weak self, weak call] in
                if let self, let call { finish(call, reason: nil) }
            }
        case "open_app"?, "quit_app"?, "open_website"?, "mac_control"?:
            // A read-only bot wasn't offered these; asked for anyway, they're refused.
            guard !agent.bots.isReadOnly(call.bot) else {
                return answer(id, "Refused: you are read-only and can't change anything on the Mac.", in: call)
            }
            // The Mac is acted on off the queue; some of it waits on the main thread.
            let name = name ?? ""
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let outcome = Self.act(name, asked)
                log("calls: \(call.name) \(name): \(outcome)")
                agent.queue.async { [weak self, weak call] in
                    if let self, let call, isCurrent(call) { answer(id, outcome, in: call) }
                }
            }
        default:
            answer(id, "There's no tool called \(name ?? "that").", in: call)
        }
    }

    private func answer(_ id: String, _ text: String, in call: Call) {
        call.link.send(["type": "conversation.item.create", "item": ["type": "function_call_output", "call_id": id, "output": text]])
        call.link.send(["type": "response.create"])
        call.client?.send(.event(.call(CallUpdate(bot: call.bot, state: .live, isThinking: false))))
    }

    /// A call's question has been typed into the bot's brain.
    func asked(_ bot: String, brainWasIdle: Bool) {
        calls.values.first { $0.bot == bot && $0.waiting != nil }?.answerIsNext = brainWasIdle
    }

    /// The bot's brain said something (`perla say`). A call waiting on it takes that as its answer
    /// and says it aloud; whether one did. Marked as the call's answer (`--call`) it always is; not
    /// marked, only when the brain had nothing else going, so a late word about something else
    /// isn't said as the answer.
    func heard(_ bot: String, _ text: String, forCall: Bool) -> Bool {
        guard let call = calls.values.first(where: { $0.bot == bot && $0.waiting != nil }), let id = call.waiting,
              forCall || call.answerIsNext else { return false }
        call.waiting = nil
        call.answerIsNext = false
        answer(id, text, in: call)
        return true
    }

    /// The agents board in a sentence or two, for a voice to work from.
    private static func words(for board: AgentBoard?) -> String {
        guard let board else { return "The Mac's terminals can't be reached right now." }
        guard !board.isEmpty else { return "No agent is doing anything right now." }
        let line: (AgentBoard.Status, String) -> String? = { status, word in
            let agents = board.agents.filter { $0.status == status }
            return agents.isEmpty ? nil : "\(word): " + agents.map { $0.task == $0.space ? $0.space : "\($0.space) (\($0.task))" }.joined(separator: "; ")
        }
        return [line(.needsYou, "Needs them"), line(.working, "Working"), line(.done, "Done")].compactMap { $0 }.joined(separator: ". ")
    }
}
