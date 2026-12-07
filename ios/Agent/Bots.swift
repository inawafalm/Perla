import Foundation
import PerlaKit

/// Where bots live on this Mac: a folder each under ~/Perla/bots.
enum BotHome {
    static var root: URL {
        if let set = ProcessInfo.processInfo.environment["PERLA_BOTS_HOME"], !set.isEmpty { return URL(fileURLWithPath: set) }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Perla/bots")
    }

    /// Holds `perla`, the command a bot's brain reaches you with.
    static var bin: URL { root.deletingLastPathComponent().appendingPathComponent("bin") }

    /// What Claude Code may do without asking when it's a bot's brain, on top of its auto mode: talk to you.
    static var claudeSettings: URL { AgentConfig.directory.appendingPathComponent("bot-settings.json") }

    /// What Claude Code may do as a read-only bot's brain: written for that bot each time it starts.
    static func readOnlySettings(_ id: String) -> URL { AgentConfig.directory.appendingPathComponent("bot-\(id)-readonly.json") }

    /// The bots set to read only, kept where no bot can write: a bot's own bot.json is in its folder,
    /// which it may write in, so that file alone can't be what holds it.
    static var readOnlyBook: URL { AgentConfig.directory.appendingPathComponent("bots-readonly.json") }

    static func readOnlyBots() -> Set<String> {
        guard let data = try? Data(contentsOf: readOnlyBook), let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    static func setReadOnly(_ id: String, _ on: Bool) {
        var ids = readOnlyBots()
        if on { ids.insert(id) } else { ids.remove(id) }
        try? JSONEncoder().encode(ids.sorted()).write(to: readOnlyBook, options: .atomic)
    }

    /// What an operator may run: on its own, and after your yes.
    struct Commands: Codable, Equatable {
        var runs: [String] = []
        var asks: [String] = []
    }

    /// The operators and their commands, kept where no bot can write, as the read-only book is.
    static var operatorBook: URL { AgentConfig.directory.appendingPathComponent("bots-operator.json") }

    static func operators() -> [String: Commands] {
        guard let data = try? Data(contentsOf: operatorBook) else { return [:] }
        return (try? JSONDecoder().decode([String: Commands].self, from: data)) ?? [:]
    }

    static func setOperator(_ id: String, _ commands: Commands?) {
        var book = operators()
        guard book[id] != commands else { return }
        book[id] = commands
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(book).write(to: operatorBook, options: .atomic)
    }

    /// Each project's status command, by bot and by the project's folder. This Mac runs them, so
    /// they're kept where no bot can write.
    static var statusBook: URL { AgentConfig.directory.appendingPathComponent("bots-status.json") }

    static func statuses() -> [String: [String: String]] {
        guard let data = try? Data(contentsOf: statusBook) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
    }

    static func setStatus(_ id: String, _ commands: [String: String]) {
        var book = statuses()
        guard (book[id] ?? [:]) != commands else { return }
        book[id] = commands.isEmpty ? nil : commands
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(book).write(to: statusBook, options: .atomic)
    }

    /// A bot's wake-ups. A check is a command this Mac runs, so they're kept out of the bot's reach too.
    static func wakes(_ id: String) -> URL { AgentConfig.directory.appendingPathComponent("bot-\(id)-wakes.json") }

    /// The commands a bot asked to run that wait for your yes: what runs is what's kept here, not
    /// what its chat says.
    static func waiting(_ id: String) -> URL { AgentConfig.directory.appendingPathComponent("bot-\(id)-waiting.json") }

    /// The engine's socket, which a read-only brain is let through to for `hc ls`, `get` and `read`.
    static var engineSocket: String {
        let environment = ProcessInfo.processInfo.environment
        let session = environment["HC_SESSION"].flatMap { $0.isEmpty ? nil : $0 } ?? "default"
        let home = environment["HOME"] ?? NSHomeDirectory()
        return "\(home)/.local/state/herdr-core/\(session)/\(session).sock"
    }

    /// The settings a read-only brain runs under. Nothing is asked: what isn't allowed here is refused.
    /// Its own folder is the only place it writes; its projects are refused to the file tools by rule
    /// and to every command by the system's sandbox; `perla say`, `call`, `ask`, `wake`, `status` and
    /// `changes` run outside the sandbox, since they reach this agent; the read-only `hc` and `git`
    /// verbs are named one by one.
    /// An operator gets the same and `perla run`, which is how its listed commands reach this agent.
    static func readOnlyRules(folder: String, projects: [String], operates: Bool = false) -> [String: Any] {
        let perla = ["say", "call", "ask", "wake", "status", "changes"] + (operates ? ["run"] : [])
        // The two that make sense with nothing after them.
        let bare = ["perla status", "perla changes"]
        // A rule is text: a folder whose name could end it early gets no rule of its own, and stays
        // refused all the same, since nothing allows it.
        let plain: (String) -> Bool = { path in !path.contains { "()*?[]{}\"'$`\\ ".contains($0) } }
        var allow = ["Edit(/\(folder)/**)"] + perla.map { "Bash(perla \($0) *)" } + bare.map { "Bash(\($0))" }
            + ["Bash(hc ls)", "Bash(hc ls *)", "Bash(hc get *)", "Bash(hc read *)", "Bash(rg *)"]
        for project in projects where plain(project) {
            for verb in ["log", "status", "diff", "show", "branch", "blame", "ls-files", "grep"] {
                allow += ["Bash(git -C \(project) \(verb))", "Bash(git -C \(project) \(verb) *)"]
            }
        }
        // It can't rewrite who it is to Perla, what its brain is allowed, or what was said, asked and decided.
        let secrets = AgentConfig.directory.resolvingSymlinksInPath().path
        var deny = ["bot.json", "CLAUDE.md", "AGENTS.md", ".claude/**", ".perla/**", "chat/**", BotProject.decisions].map { "Edit(/\(folder)/\($0))" }
        deny += projects.filter(plain).map { "Edit(/\($0)/**)" }
        deny += ["run", "send", "keys", "kill", "rm", "exec"].map { "Bash(hc \($0) *)" }
        return [
            "permissions": ["defaultMode": "dontAsk", "denyInsteadOfPrompting": true, "allow": allow, "deny": deny],
            "sandbox": [
                "enabled": true, "failIfUnavailable": true, "allowUnsandboxedCommands": false, "autoAllowBashIfSandboxed": false,
                "excludedCommands": perla.map { "perla \($0) *" } + bare,
                // Its projects can't be written by any command; Perla's own folder, with the pairing
                // token and your voice keys, can't be read by one.
                "filesystem": ["denyWrite": projects.flatMap { ["/\($0)/**", "/\($0)"] },
                               "denyRead": ["/\(secrets)/**", "/\(secrets)"]],
                "network": ["allowUnixSockets": [engineSocket]],
            ],
        ]
    }
}

/// One bot's folder: who it is, what it's told, and its chat.
struct BotFiles {
    let id: String

    var folder: URL { BotHome.root.appendingPathComponent(id) }

    /// bot.json: what you chose for it.
    struct Settings: Codable, Equatable {
        var name: String
        var about: String
        var brain: String
        var watches: Bool
        var created: Date
        /// The folders of the projects it's hired for. Absent in a bot made before there were any.
        var projects: [String]?
        /// The voice it speaks in, when you gave it one.
        var voice: BotVoiceChoice?
        /// The model its brain is told to use, when you chose one.
        var model: String?
        /// How it answers. Absent in a bot made before there was a choice: whichever fits.
        var answers: BotAnswers?
        /// What it may do. Absent: everything.
        var access: BotAccess?
        /// An operator's commands: the ones it runs on its own, and the ones that wait for your yes.
        var runs: [String]?
        var asks: [String]?
        /// Normal or super. Absent: normal.
        var kind: BotKind?
    }

    /// .perla/state.json: what Perla keeps about it between runs.
    struct State: Codable, Equatable {
        /// You've read the chat up to here.
        var read: Date?
        /// The last day its brain was given something, as `2026-11-17`, to tell it when a new one starts.
        var day: String?
        /// The next start begins a new conversation instead of continuing the last.
        var fresh: Bool?
        /// When it last asked what changed in each project, by the project's folder.
        var looked: [String: Date]?
        /// Its weekly look ahead was set once. Removed since, it stays removed.
        var lookAhead: Bool?
    }

    // Dates as text, so the bot can read its own chat.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func file(_ path: String) -> URL { folder.appendingPathComponent(path) }

    func settings() -> Settings? {
        (try? Data(contentsOf: file("bot.json"))).flatMap { try? Self.decoder.decode(Settings.self, from: $0) }
    }

    func save(_ settings: Settings) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: file("bot.json"), options: .atomic)
    }

    func state() -> State {
        (try? Data(contentsOf: file(".perla/state.json"))).flatMap { try? Self.decoder.decode(State.self, from: $0) } ?? State()
    }

    func save(_ state: State) {
        try? FileManager.default.createDirectory(at: file(".perla"), withIntermediateDirectories: true)
        try? Self.encoder.encode(state).write(to: file(".perla/state.json"), options: .atomic)
    }

    /// The folders and first files of a new bot. Files that are there already are left alone.
    func create(_ settings: Settings, soul: String?) throws {
        let fm = FileManager.default
        for path in ["journal", "chat/voice", "chat/media", "work", ".perla"] {
            try fm.createDirectory(at: file(path), withIntermediateDirectories: true)
        }
        try save(settings)
        if !fm.fileExists(atPath: file("SOUL.md").path) {
            try Data(BotText.soul(name: settings.name, about: settings.about, personality: soul).utf8).write(to: file("SOUL.md"))
        }
        if !fm.fileExists(atPath: file("MEMORY.md").path) {
            try Data(BotText.emptyMemory.utf8).write(to: file("MEMORY.md"))
        }
    }

    func write(soul: String) throws {
        try Data(soul.utf8).write(to: file("SOUL.md"), options: .atomic)
    }

    /// What the brain reads when it starts, under the names the agent programs look for.
    func writeInstructions(_ settings: Settings, status: [String: String], person: String, projectRoots: [String], imports: Bool) throws {
        let projects = settings.projects ?? []
        let answers = settings.answers ?? .natural
        let access = settings.access ?? .full
        let (runs, asks) = (settings.runs ?? [], settings.asks ?? [])
        let text = BotText.instructions(name: settings.name, person: person, folder: folder.path, projects: projects,
                                        projectRoots: projectRoots, imports: imports, answers: answers, access: access,
                                        runs: runs, asks: asks, status: status, kind: settings.kind ?? .normal)
        // Claude Code reads CLAUDE.md and follows its @file lines; the others read AGENTS.md as plain text.
        try Data(text.utf8).write(to: file("CLAUDE.md"), options: .atomic)
        let plain = imports ? BotText.instructions(name: settings.name, person: person, folder: folder.path, projects: projects,
                                                   projectRoots: projectRoots, imports: false, answers: answers, access: access,
                                                   runs: runs, asks: asks, status: status, kind: settings.kind ?? .normal) : text
        try Data(plain.utf8).write(to: file("AGENTS.md"), options: .atomic)
    }

    // MARK: What it knows about its projects

    /// Where it keeps what it knows about a project.
    func knowledge(_ key: String) -> URL { file("projects/\(key)") }

    /// When it last wrote each project's map, by the project's folder. One without a map isn't learned.
    func learned(_ projects: [String]) -> [String: Date] {
        var dates: [String: Date] = [:]
        for (project, key) in BotProject.keys(projects) {
            let map = knowledge(key).appendingPathComponent(BotProject.map).path
            if let date = (try? FileManager.default.attributesOfItem(atPath: map))?[.modificationDate] as? Date { dates[project] = date }
        }
        return dates
    }

    /// Adds an answer you tapped to DECISIONS.md, so what you decided is kept whether the bot notes it or not.
    func decided(_ answer: String, to question: BotMessage, person: String) {
        let url = file(BotProject.decisions)
        let line = BotText.decision(answer, to: question.text, command: question.command, at: Date())
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data((BotText.decisionsHead(person: person) + line).utf8).write(to: url)
        }
    }

    // MARK: Chat

    func append(_ message: BotMessage) throws {
        let url = file(BotText.chatPath(message.date))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var line = try Self.encoder.encode(message)
        line.append(UInt8(ascii: "\n"))
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: url)
        }
    }

    /// The last `limit` messages before a date, oldest first. Reads back month by month.
    func messages(before: Date?, limit: Int) -> [BotMessage] {
        let months = ((try? FileManager.default.contentsOfDirectory(atPath: file("chat").path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }.sorted(by: >)
        var found: [BotMessage] = []
        for month in months {
            guard let data = try? Data(contentsOf: file("chat/\(month)")) else { continue }
            let lines = data.split(separator: UInt8(ascii: "\n")).compactMap { try? Self.decoder.decode(BotMessage.self, from: Data($0)) }
            found.insert(contentsOf: lines.filter { before == nil || $0.date < before! }, at: 0)
            if found.count >= limit { break }
        }
        return Array(found.suffix(limit))
    }

    func voice(_ message: String) -> URL {
        // A message's id is a UUID we made; anything else must not name a file elsewhere.
        // AAC as the phone records it.
        file("chat/voice/\(message.filter { $0.isLetter || $0.isNumber || $0 == "-" }).aac")
    }

    /// A message's picture, by its kind: `jpg`, `png` and the like.
    func image(_ message: String, _ kind: String) -> URL {
        file("chat/media/\(message.filter { $0.isLetter || $0.isNumber || $0 == "-" }).\(kind.filter { $0.isLetter || $0.isNumber })")
    }

    /// A bot's message as it was said in its voice: MP3, as the providers send it. Named for the voice,
    /// so a bot given another voice is heard in the new one.
    func spoken(_ message: String, in voice: BotVoiceChoice) -> URL {
        let name = "\(message)-\(voice.provider)-\(voice.id)".filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return file("chat/voice/\(name).mp3")
    }
}

/// What a bot's brain needs beyond the agent program's own command.
private struct BotBrain {
    /// Added to the command every time.
    var extra: [String] = []
    /// Added to continue the last conversation in the folder. The command is tried with these first.
    var resume: [String] = []
    /// It follows `@file` lines in its instructions.
    var imports = false

    /// `projects` are the folders it's hired for, which a brain that keeps to its own folder is let into.
    /// `model` is the one you chose for it; the agent programs here all take it as `--model`.
    /// `readOnly` is the settings file that holds a read-only bot to looking; only Claude Code takes one.
    static func of(_ key: String, projects: [String], model: String?, readOnly: URL? = nil) -> BotBrain {
        let chosen = model.map { ["--model", $0] } ?? []
        switch key {
        case "claude":
            if let readOnly {
                // Nothing is asked and nothing outside its rules runs. Your own settings, plugins and
                // connected services stay out, so nothing of yours widens what it may do.
                return BotBrain(extra: (projects.isEmpty ? [] : ["--add-dir"] + projects) + chosen
                                    + ["--permission-mode", "dontAsk", "--settings", readOnly.path,
                                       "--setting-sources", "project", "--strict-mcp-config"],
                                resume: ["--continue"], imports: true)
            }
            // Auto mode: it works without asking and a classifier stops what looks risky.
            return BotBrain(extra: (projects.isEmpty ? [] : ["--add-dir"] + projects) + chosen
                                + ["--permission-mode", "auto", "--settings", BotHome.claudeSettings.path],
                            resume: ["--continue"], imports: true)
        case "grok":
            return BotBrain(extra: projects.flatMap { ["--add-dir", $0] } + chosen, resume: ["--continue"])
        default:
            return BotBrain(extra: chosen)
        }
    }
}

/// A bot's terminal, as Herdr's engine reports it.
struct BotTerminal: Equatable {
    var address: String
    var status: HerdrStatus?
    var turn: Int
}

/// The bots on this Mac. Each one's brain is an agent program in a terminal of Herdr's engine
/// (`bot-<id>`), in the bot's folder. You talk to it through here: what you say is typed into that
/// terminal, and it answers with `perla say`. State lives on `agent.queue`; `hc` runs on a queue per bot.
final class BotManager {
    private unowned let agent: Agent

    private struct Entry {
        var settings: BotFiles.Settings
        var state: BotFiles.State
        var last: BotMessage?
        var unread = 0
        /// What it asked that still waits for your answer.
        var questions: [BotMessage] = []
        var terminal: BotTerminal?
        /// Its brain is being started.
        var waking = false
        /// How many of its turns may still end before your last message counts as unanswered.
        /// The turn of its brain that, once over without a word to you, means your last message went
        /// unanswered. Nil: nothing of yours is waiting.
        var answerBy: Int?
        /// What couldn't be typed while it was stuck on a question.
        var undelivered: [String] = []
        /// News about other agents, sent together a moment later.
        var notes: [String] = []
        /// Each project's status command, by the project's folder, as the book has it.
        var status: [String: String] = [:]
    }

    private var entries: [String: Entry] = [:]
    private var workers: [String: DispatchQueue] = [:]
    /// What each bot told itself to come back to.
    private var wakes: [String: [BotWake]] = [:]
    /// Checks running now, as `bot/wake`, so a slow one isn't started twice.
    private var checking = Set<String>()
    private var ticker: DispatchSourceTimer?

    /// A command a bot asked to run, waiting for your yes.
    private struct Waiting: Codable, Equatable {
        var command: String
        var date: Date
        /// The project this would become the status command of. Nil: a command to run once.
        var status: String?
    }
    /// By bot, then by the question's message.
    private var waiting: [String: [String: Waiting]] = [:]
    /// Tells phones that don't have Perla in front about a bot's message.
    var push: (_ bot: Bot, _ message: BotMessage) -> Void = { _, _ in }

    /// What the brain calls you: your first name.
    let person: String = {
        let name = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return name.isEmpty ? NSUserName() : name
    }()

    init(agent: Agent) { self.agent = agent }

    // MARK: Starting up (on queue)

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: BotHome.root, withIntermediateDirectories: true)
        installCommand()
        for id in (try? fm.contentsOfDirectory(atPath: BotHome.root.path)) ?? [] {
            let files = BotFiles(id: id)
            guard let settings = files.settings() else { continue }
            let state = files.state()
            let recent = files.messages(before: nil, limit: 200)
            let unread = recent.count { $0.from == .bot && $0.date > (state.read ?? .distantPast) }
            entries[id] = Entry(settings: settings, state: state, last: recent.last, unread: unread, questions: BotMessage.open(in: recent))
        }
        // What a bot is held to is kept outside its reach as well, and that's the word that counts:
        // an operator has the commands in the book, and one the book doesn't know only looks.
        let readOnly = BotHome.readOnlyBots(), operators = BotHome.operators(), statuses = BotHome.statuses()
        for id in entries.keys {
            let projects = entries[id]?.settings.projects ?? []
            entries[id]?.status = (statuses[id] ?? [:]).filter { projects.contains($0.key) }
            if readOnly.contains(id) {
                entries[id]?.settings.access = .readOnly
            } else if let commands = operators[id] {
                entries[id]?.settings.access = .operator
                entries[id]?.settings.runs = commands.runs
                entries[id]?.settings.asks = commands.asks
            } else if entries[id]?.settings.access == .operator {
                entries[id]?.settings.access = .readOnly
            }
            wakes[id] = Self.read([BotWake].self, from: BotHome.wakes(id)) ?? []
            waiting[id] = Self.read([String: Waiting].self, from: BotHome.waiting(id)) ?? [:]
        }
        // Wake-ups are looked at a few times a minute: close enough, and a Mac that slept catches up.
        let timer = DispatchSource.makeTimerSource(queue: agent.queue)
        let pace = ProcessInfo.processInfo.environment["PERLA_WAKE_SECONDS"].flatMap { Double($0) } ?? 20
        timer.schedule(deadline: .now() + pace, repeating: pace)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        ticker = timer
    }

    private static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(type, from: $0) }
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(value).write(to: url, options: .atomic)
    }

    /// Being held to rules is something this Mac can do with Claude Code as the bot's brain, and no other.
    private static func access(_ asked: BotAccess?, brain: String) throws -> BotAccess? {
        guard let asked, asked.isHeld else { return asked }
        guard brain == "claude" else {
            throw AgentError("\(asked == .operator ? "Operator" : "Read only") needs Claude Code as the bot's brain: it's the one Perla can hold to it.")
        }
        return asked
    }

    /// An operator's list as it's kept. A line that can't be held to is refused, with why.
    private static func commands(_ lines: [String], bot folder: URL) throws -> [String] {
        var seen = Set<String>()
        return try lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map { line in
            guard let entry = BotCommand.entry(line, home: NSHomeDirectory()), let program = BotCommand.words(entry)?.first else {
                throw AgentError("“\(line)” can't be on the list. A command starts with a program by its whole path, such as ~/game/admin.sh, or by its bare name, such as gcloud, and has no pipes, variables or wildcards.")
            }
            // A program in the bot's own folder is one it could rewrite.
            let own = folder.resolvingSymlinksInPath().path
            if program.hasPrefix("/"), URL(fileURLWithPath: program).resolvingSymlinksInPath().path.hasPrefix(own + "/") {
                throw AgentError("“\(line)” is inside the bot's own folder, where it could change it.")
            }
            return entry
        }.filter { seen.insert($0).inserted }
    }

    /// It's held to looking, or to looking and its listed commands: it doesn't change things on its own.
    func isReadOnly(_ id: String) -> Bool { (entries[id]?.settings.access ?? .full).isHeld }

    /// Writes down what a bot is held to, where it can't reach.
    private func hold(_ id: String, _ settings: BotFiles.Settings) {
        BotHome.setReadOnly(id, settings.access == .readOnly)
        BotHome.setOperator(id, settings.access == .operator ? .init(runs: settings.runs ?? [], asks: settings.asks ?? []) : nil)
    }

    /// `perla` is this program under another name, on the brain's PATH.
    private func installCommand() {
        let fm = FileManager.default
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
        let link = BotHome.bin.appendingPathComponent("perla").path
        try? fm.createDirectory(at: BotHome.bin, withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: link)) != exe {
            try? fm.removeItem(atPath: link)
            try? fm.createSymbolicLink(atPath: link, withDestinationPath: exe)
        }
        let settings: [String: Any] = ["permissions": ["allow": ["say", "call", "ask", "wake", "status", "changes"].map { "Bash(perla \($0):*)" }]]
        if let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: BotHome.claudeSettings, options: .atomic)
        }
    }

    // MARK: The list (on queue)

    private func bot(_ id: String, _ entry: Entry) -> Bot {
        let state: BotState = switch entry.terminal?.status {
        case .blocked?, .error?: .needsYou
        case .working?: .working
        case .idle?, .done?: .idle
        // Running without a status yet, or being started.
        case nil: entry.terminal != nil || entry.waking ? .working : .asleep
        }
        return Bot(id: id, name: entry.settings.name, about: entry.settings.about, brain: entry.settings.brain,
                   model: entry.settings.model, answers: entry.settings.answers ?? .natural, access: entry.settings.access ?? .full, kind: entry.settings.kind ?? .normal, watches: entry.settings.watches, projects: entry.settings.projects ?? [],
                   runs: entry.settings.runs ?? [], asks: entry.settings.asks ?? [],
                   status: entry.status, learned: BotFiles(id: id).learned(entry.settings.projects ?? []),
                   voice: entry.settings.voice, folder: BotFiles(id: id).folder.path, state: state,
                   terminal: entry.terminal?.address, unread: entry.unread, last: entry.last, questions: entry.questions)
    }

    /// The one you heard from last comes first, as in any list of chats.
    func list() -> [Bot] {
        entries.map { bot($0.key, $0.value) }.sorted { a, b in
            let (left, right) = (a.last?.date ?? .distantPast, b.last?.date ?? .distantPast)
            return left == right ? a.name.localizedStandardCompare(b.name) == .orderedAscending : left > right
        }
    }

    private func changed() {
        agent.broadcast(.botsChanged(list()))
    }

    private func entry(_ id: String) throws -> Entry {
        guard let entry = entries[id] else { throw AgentError("There's no bot called \(id) on this Mac.") }
        return entry
    }

    // MARK: Making and changing bots (on queue)

    func create(_ draft: BotDraft) throws -> Bot {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AgentError("A bot needs a name.") }
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: BotHome.root.path)) ?? []
        let id = BotText.slug(name, taken: Set(onDisk).union(entries.keys))
        let folder = BotFiles(id: id).folder
        let settings = BotFiles.Settings(name: name, about: draft.about.trimmingCharacters(in: .whitespacesAndNewlines),
                                         brain: draft.brain, watches: draft.watches, created: Date(),
                                         projects: try draft.projects.map(Self.folders), model: Self.model(draft.model),
                                         answers: draft.answers, access: try Self.access(draft.access, brain: draft.brain),
                                         runs: try draft.runs.map { try Self.commands($0, bot: folder) },
                                         asks: try draft.asks.map { try Self.commands($0, bot: folder) },
                                         kind: draft.kind)
        let status = try Self.status(draft.status ?? [:], projects: settings.projects ?? [], bot: folder)
        try BotFiles(id: id).create(settings, soul: draft.soul)
        hold(id, settings)
        BotHome.setStatus(id, status)
        entries[id] = Entry(settings: settings, state: BotFiles.State(), status: status)
        log("bots: made \(id)")
        changed()
        // A super bot given projects starts by learning them.
        if isSuper(id) { for project in settings.projects ?? [] { try? learn(id, project: project) } }
        return bot(id, entries[id]!)
    }

    func update(_ id: String, _ draft: BotDraft) throws -> Bot {
        var entry = try entry(id)
        let files = BotFiles(id: id)
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let projects = try draft.projects.map(Self.folders) ?? entry.settings.projects
        let model = draft.model == nil ? entry.settings.model : Self.model(draft.model)
        // Another program or model, or other folders to work in, take a new start. It continues its conversation.
        let answers = draft.answers ?? entry.settings.answers
        // How it answers is in what it's told when it starts, so that takes a new start too.
        // What it may do is how its brain is started.
        let access = try Self.access(draft.access ?? entry.settings.access, brain: draft.brain)
        // Its commands are in what it's told when it starts, too.
        let runs = try draft.runs.map { try Self.commands($0, bot: files.folder) } ?? entry.settings.runs
        let asks = try draft.asks.map { try Self.commands($0, bot: files.folder) } ?? entry.settings.asks
        // A status command goes with its project: one for a project that's no longer the bot's is dropped.
        let status = try draft.status.map { try Self.status($0, projects: projects ?? [], bot: files.folder) }
            ?? entry.status.filter { (projects ?? []).contains($0.key) }
        // Normal or super is in what it's told when it starts, as well.
        let kind = draft.kind ?? entry.settings.kind ?? .normal
        let was = entry.settings.kind ?? .normal
        let restarts = draft.brain != entry.settings.brain || (projects ?? []) != (entry.settings.projects ?? [])
            || model != entry.settings.model || answers != entry.settings.answers
            || (access ?? .full) != (entry.settings.access ?? .full) || kind != was
            || (access == .operator && ((runs ?? []) != (entry.settings.runs ?? []) || (asks ?? []) != (entry.settings.asks ?? [])))
        entry.settings.access = access
        entry.settings.runs = runs
        entry.settings.asks = asks
        hold(id, entry.settings)
        entry.settings.projects = projects
        entry.settings.model = model
        entry.settings.answers = answers
        entry.settings.kind = kind
        if !name.isEmpty { entry.settings.name = name }
        entry.settings.about = draft.about.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.settings.brain = draft.brain
        entry.settings.watches = draft.watches
        try files.save(entry.settings)
        if let soul = draft.soul { try files.write(soul: soul) }
        entry.status = status
        BotHome.setStatus(id, status)
        entries[id] = entry
        if restarts { end(id) }
        changed()
        if kind == .superBot {
            // A project it hasn't written about is learned now, whether the project is new to it or
            // it just became a super bot. One it knew before, and was given back, it still knows.
            let known = files.learned(projects ?? [])
            for project in projects ?? [] where known[project] == nil { try? learn(id, project: project) }
            // One that knew them all already still looks ahead.
            if !(projects ?? []).isEmpty { lookAhead(id) }
        } else if was == .superBot {
            forgetLookAhead(id)
        }
        return bot(id, entries[id] ?? entry)
    }

    /// Status commands as they're kept: one plain command for each project that's the bot's.
    private static func status(_ commands: [String: String], projects: [String], bot folder: URL) throws -> [String: String] {
        var kept: [String: String] = [:]
        for (project, line) in commands where projects.contains(project) {
            if let entry = try Self.commands([line], bot: folder).first { kept[project] = entry }
        }
        return kept
    }

    /// A model's name as it's passed to the program: one word, or none.
    private static func model(_ name: String?) -> String? {
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // It becomes an argument, so nothing that could be read as another one.
        guard !name.isEmpty, !name.hasPrefix("-"), !name.contains(where: \.isWhitespace) else { return nil }
        return name
    }

    /// The projects' folders as they are on this Mac: inside your home, each once.
    private static func folders(_ projects: [String]) throws -> [String] {
        var seen = Set<String>()
        return try projects.map(PathPolicy.resolve).filter { seen.insert($0).inserted }
    }

    /// Its folder goes to the Trash, so nothing it remembered is lost by a slip.
    func delete(_ id: String) throws {
        _ = try entry(id)
        end(id)
        var trashed: NSURL?
        try FileManager.default.trashItem(at: BotFiles(id: id).folder, resultingItemURL: &trashed)
        entries[id] = nil
        // A new bot of the same name starts as it's set, not as this one was.
        BotHome.setReadOnly(id, false)
        BotHome.setOperator(id, nil)
        BotHome.setStatus(id, [:])
        wakes[id] = nil
        waiting[id] = nil
        for file in [BotHome.readOnlySettings(id), BotHome.wakes(id), BotHome.waiting(id)] {
            try? FileManager.default.removeItem(at: file)
        }
        log("bots: moved \(id) to the Trash: \(trashed?.path ?? "")")
        changed()
    }

    // MARK: The chat (on queue)

    func messages(_ id: String, before: Date?, limit: Int) throws -> [BotMessage] {
        _ = try entry(id)
        return BotFiles(id: id).messages(before: before, limit: max(1, min(limit, 500)))
    }

    /// A message's audio when it's on the Mac already: your voice note, or a bot's message said before.
    /// For a bot's message not said yet, what to say and in which voice, and where to keep it.
    enum Sound {
        case ready(name: String, data: Data)
        case toSay(text: String, voice: BotVoiceChoice, keep: URL)
    }

    func sound(_ id: String, message: String) throws -> Sound {
        let entry = try entry(id)
        let files = BotFiles(id: id)
        let note = files.voice(message)
        if let data = try? Data(contentsOf: note) { return .ready(name: note.lastPathComponent, data: data) }
        guard let said = files.messages(before: nil, limit: 500).first(where: { $0.id == message }), said.from == .bot else {
            throw AgentError("That voice note isn't on the Mac any more.")
        }
        guard let voice = entry.settings.voice else { throw AgentError("\(entry.settings.name) has no voice yet. Choose one on its page.") }
        let spoken = files.spoken(message, in: voice)
        if let data = try? Data(contentsOf: spoken) { return .ready(name: spoken.lastPathComponent, data: data) }
        return .toSay(text: said.text, voice: voice, keep: spoken)
    }

    func setVoice(_ id: String, _ voice: BotVoiceChoice?) throws -> Bot {
        var entry = try entry(id)
        entry.settings.voice = voice
        try BotFiles(id: id).save(entry.settings)
        entries[id] = entry
        changed()
        return bot(id, entry)
    }

    func read(_ id: String) {
        guard var entry = entries[id] else { return }
        entry.state.read = Date()
        let hadUnread = entry.unread > 0
        entry.unread = 0
        entries[id] = entry
        BotFiles(id: id).save(entry.state)
        if hadUnread { changed() }
    }

    /// Saves a line of the chat and tells every phone.
    private func record(_ message: BotMessage) throws {
        try BotFiles(id: message.bot).append(message)
        entries[message.bot]?.last = message
        // A question joins the ones that wait; your tap or your words take away what they answer.
        if message.from != .perla, let waiting = entries[message.bot]?.questions, message.choices != nil || !waiting.isEmpty {
            entries[message.bot]?.questions = BotMessage.open(in: waiting + [message])
        }
        agent.broadcast(.botMessage(message))
        changed()
    }

    /// Perla's own word in the chat, such as why a message didn't arrive.
    private func note(_ id: String, _ text: String) {
        try? record(BotMessage(bot: id, from: .perla, text: text))
    }

    /// You said something. It's saved, then typed into the brain's terminal, which is started if it isn't running.
    func send(_ id: String, text: String, voice: Data?, seconds: Double?) throws -> BotMessage {
        _ = try entry(id)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw AgentError(voice == nil ? "There's nothing to send."
                             : "There were no words to make out in that voice note. Try again closer to the phone, or add a voice provider's key in Settings ▸ Voices so it's written down better.")
        }
        let message = BotMessage(bot: id, from: .you, text: text, voice: voice == nil ? nil : seconds ?? 0)
        if let voice { try voice.write(to: BotFiles(id: id).voice(message.id)) }
        try record(message)
        // Having written, you've read what came before.
        read(id)
        deliver(id, BotText.message(text, from: person, spoken: voice != nil), fromYou: true)
        return message
    }

    /// The brain said something to you (`perla say`). `forCall` is its answer to a question from a
    /// call (`perla say --call`); `asVoice` asks for a voice message (`perla say --voice`), which a
    /// bot set to answer with voice gets without asking.
    func say(_ id: String, text: String, forCall: Bool = false, asVoice: Bool = false, image: String? = nil) throws {
        let entry = try entry(id)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let image {
            // A picture goes as it is, with its words under it.
            let (data, kind) = try Self.picture(image)
            let message = BotMessage(bot: id, from: .bot, text: text, image: kind)
            let url = BotFiles(id: id).image(message.id, kind)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            entries[id]?.answerBy = nil
            return try arrived(message)
        }
        guard !text.isEmpty else { throw AgentError("perla say needs a message.") }
        entries[id]?.answerBy = nil
        // A call waiting on this says it aloud, so it's heard already.
        if agent.calls.heard(id, text, forCall: forCall) {
            try record(BotMessage(bot: id, from: .bot, text: text))
            return
        }
        if asVoice || entry.settings.answers == .voice {
            leave(id, text, spoken: true)
        } else {
            try arrived(BotMessage(bot: id, from: .bot, text: text))
        }
    }

    /// A message from the bot reached the chat: it counts as unread and goes to phones that are away.
    private func arrived(_ message: BotMessage) throws {
        entries[message.bot]?.unread += 1
        try record(message)
        if let entry = entries[message.bot] { push(bot(message.bot, entry), message) }
    }

    /// Leaves a message from the bot in the chat. Spoken, it's said in the bot's voice first and
    /// arrives as a voice message with its words under it; when no voice can say it, as writing.
    func leave(_ id: String, _ text: String, spoken: Bool) {
        guard let entry = entries[id] else { return }
        guard spoken else {
            try? arrived(BotMessage(bot: id, from: .bot, text: text))
            return
        }
        let voice = entry.settings.voice, name = entry.settings.name
        Task {
            var sound: (data: Data, seconds: Double)?
            do {
                sound = try await Voice.message(text, in: voice)
            } catch {
                log("bots: \(name)'s voice message went as writing: \(error)")
            }
            agent.queue.async { [self] in
                guard entries[id] != nil else { return }
                let message = BotMessage(bot: id, from: .bot, text: text, voice: sound?.seconds)
                if let sound { try? sound.data.write(to: BotFiles(id: id).voice(message.id)) }
                try? arrived(message)
            }
        }
    }

    /// A picture's bytes and kind, told from how the file starts and not from its name.
    private static func picture(_ path: String) throws -> (Data, String) {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else {
            throw AgentError("There's no file at \(path).")
        }
        guard size <= 8 * 1024 * 1024 else { throw AgentError("That picture is \(size / 1_048_576) MB. Make it smaller than 8 MB first.") }
        let data = try Data(contentsOf: url)
        let head = [UInt8](data.prefix(12))
        let kind: String? = if head.starts(with: [0xFF, 0xD8, 0xFF]) { "jpg" }
            else if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { "png" }
            else if head.starts(with: Array("GIF8".utf8)) { "gif" }
            else if head.count == 12, head.starts(with: Array("RIFF".utf8)), Array(head[8...]) == Array("WEBP".utf8) { "webp" }
            else if head.count == 12, Array(head[4..<8]) == Array("ftyp".utf8),
                    ["heic", "heix", "mif1", "msf1", "hevc"].contains(String(decoding: head[8...], as: UTF8.self)) { "heic" }
            else { nil }
        guard let kind else { throw AgentError("\(url.lastPathComponent) isn't a picture Perla can show. Send a JPEG, PNG, HEIC, GIF or WebP.") }
        return (data, kind)
    }

    /// A message's picture, as it was sent.
    func image(_ id: String, message: String) throws -> (name: String, data: Data) {
        _ = try entry(id)
        let files = BotFiles(id: id)
        guard let kind = files.messages(before: nil, limit: 500).first(where: { $0.id == message })?.image,
              let data = try? Data(contentsOf: files.image(message, kind)) else {
            throw AgentError("That picture isn't on the Mac any more.")
        }
        return (files.image(message, kind).lastPathComponent, data)
    }

    // MARK: Questions with answers to tap (on queue)

    /// The brain asks you something (`perla ask`). It ends its turn; your tap comes back as a message.
    func ask(_ id: String, text: String, choices: [String]) throws {
        _ = try entry(id)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AgentError("perla ask needs a question.") }
        var choices = choices.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if choices.isEmpty { choices = ["Yes", "No"] }
        guard (2...4).contains(choices.count), Set(choices).count == choices.count, choices.allSatisfy({ $0.count <= 40 }) else {
            throw AgentError("A question takes two to four different answers, each a few words. Put the rest in the question.")
        }
        entries[id]?.answerBy = nil
        try arrived(BotMessage(bot: id, from: .bot, text: text, choices: choices))
    }

    /// You tapped one of a question's answers. A plain question's answer goes to the brain; a
    /// command's yes runs it, and its no doesn't.
    func answer(_ id: String, message: String, choice: String) throws -> BotMessage {
        _ = try entry(id)
        let recent = BotFiles(id: id).messages(before: nil, limit: 500)
        guard let question = recent.first(where: { $0.id == message }), question.from == .bot,
              question.choices?.contains(choice) == true else {
            throw AgentError("That question isn't in the chat any more.")
        }
        guard !recent.contains(where: { $0.answers == message }) else { throw AgentError("That one was answered already.") }
        let mine = BotMessage(bot: id, from: .you, text: choice, answers: message)
        try record(mine)
        read(id)
        if isSuper(id) { BotFiles(id: id).decided(choice, to: question, person: person) }
        guard let command = question.command else {
            deliver(id, BotText.answer(choice, to: question.text, from: person), fromYou: true)
            return mine
        }
        // What runs is what was kept when it was asked. A chat that says otherwise was changed since.
        let kept = waiting[id]?[message]
        waiting[id]?[message] = nil
        Self.write(waiting[id] ?? [:], to: BotHome.waiting(id))
        guard let kept, kept.command == command, let words = BotCommand.words(kept.command) else {
            note(id, "That command is no longer waiting, so nothing ran.")
            deliver(id, BotText.refused(command, why: "It was no longer waiting for an answer. Ask again if it's still needed."), fromYou: false)
            return mine
        }
        guard choice == BotMessage.approve else {
            deliver(id, BotText.refused(command, why: "\(person) said no."), fromYou: false)
            return mine
        }
        if let project = kept.status {
            // Your yes to a status command keeps it, and shows the bot what it says.
            guard entries[id]?.settings.projects?.contains(project) == true else {
                note(id, "That project isn't its any more, so nothing was set.")
                deliver(id, BotText.refused(command, why: "That project isn't yours any more."), fromYou: false)
                return mine
            }
            entries[id]?.status[project] = kept.command
            BotHome.setStatus(id, entries[id]?.status ?? [:])
            log("bots: \(id) has a status command for \(project)")
            note(id, "Status command set for \((project as NSString).lastPathComponent).")
            let person = person
            DispatchQueue.global().async { [self] in
                let outcome = BotRunner.run(words, timeout: 30, folder: project)
                agent.queue.async { [self] in
                    deliver(id, BotText.statusSet(project: project, command: command, said: outcome.said, status: outcome.status, by: person), fromYou: false)
                }
            }
            return mine
        }
        // Your list may have changed since it asked.
        guard entries[id]?.settings.access == .operator, BotCommand.allows(entries[id]?.settings.asks ?? [], words) else {
            note(id, "That command isn't on its list any more, so nothing ran.")
            deliver(id, BotText.refused(command, why: "It isn't on your lists any more."), fromYou: false)
            return mine
        }
        log("bots: \(id) runs, approved: \(command)")
        let person = person
        DispatchQueue.global().async { [self] in
            let outcome = BotRunner.run(words, timeout: 15 * 60)
            agent.queue.async { [self] in
                guard entries[id] != nil else { return }
                note(id, outcome.status == 0 ? "Ran: \(command)" : "Ran and failed (status \(outcome.status)): \(command)")
                deliver(id, BotText.approved(command, said: outcome.said, status: outcome.status, by: person), fromYou: false)
            }
        }
        return mine
    }

    // MARK: An operator's commands (on queue)

    /// The brain asks for one of its commands (`perla run`). One it runs on its own is run now and
    /// answered with what it said. One that waits for your yes is put to you in the chat, exactly as
    /// it will run, and answered at once.
    func run(_ id: String, command: String, why: String?, reply: @escaping (Response) -> Void) {
        do {
            let entry = try entry(id)
            guard entry.settings.access == .operator else {
                throw AgentError(entry.settings.access == .readOnly
                                 ? "You're read-only, so there are no commands for you to run. Tell \(person) what should be run, and why."
                                 : "perla run is for a bot set to Operator. You run commands yourself.")
            }
            guard let words = BotCommand.words(command) else {
                throw AgentError("That isn't one plain command, so it wasn't run. perla run takes one command, word for word: no pipes, no &&, no variables, no wildcards, and quotes around a word with spaces.")
            }
            let runs = entry.settings.runs ?? [], asks = entry.settings.asks ?? []
            let line = BotCommand.line(words)
            if BotCommand.allows(runs, words) {
                log("bots: \(id) runs: \(line)")
                DispatchQueue.global().async { [self] in
                    let outcome = BotRunner.run(words, timeout: 100)
                    var said = outcome.said.isEmpty ? "(it printed nothing)" : outcome.said
                    if outcome.status != 0 { said += "\n(ended with status \(outcome.status))" }
                    agent.queue.async { reply(.text(said)) }
                }
                return
            }
            guard BotCommand.allows(asks, words) else {
                let list: ([String]) -> String = { $0.isEmpty ? "  (none)" : $0.map { "  \($0)" }.joined(separator: "\n") }
                throw AgentError("That command isn't on your lists, so it wasn't run.\nOn your own:\n\(list(runs))\nWith \(person)'s yes:\n\(list(asks))\nIf you need another, tell \(person) which and why.")
            }
            guard waiting[id]?.values.contains(where: { $0.command == line }) != true else {
                throw AgentError("That's already waiting for \(person)'s answer. You'll hear when they tap.")
            }
            let why = (why ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let message = BotMessage(bot: id, from: .bot, text: why, choices: [BotMessage.approve, BotMessage.refuse], command: line)
            waiting[id, default: [:]][message.id] = Waiting(command: line, date: Date())
            Self.write(waiting[id] ?? [:], to: BotHome.waiting(id))
            entries[id]?.answerBy = nil
            try arrived(message)
            reply(.text("Asked \(person). Nothing has run yet. Don't wait in this turn: you get <perla event=\"approved\"> with what it said once they tap Approve, or <perla event=\"refused\">."))
        } catch {
            reply(.error(String(describing: error)))
        }
    }

    // MARK: Wake-ups (on queue)

    /// `perla wake …`: sets one, lists them, or removes one. Answers in words for the brain.
    func wake(_ id: String, words: [String], check: String?, folder: String?) throws -> String {
        let entry = try entry(id)
        switch words.first?.lowercased() {
        case "ls"?, "list"?:
            let list = (wakes[id] ?? []).sorted { $0.next < $1.next }
            return list.isEmpty ? "No wake-ups set." : list.map { BotText.line($0) }.joined(separator: "\n")
        case "rm"?, "remove"?:
            guard words.count == 2, let number = Int(words[1]) else { throw AgentError("usage: perla wake rm <number>   (perla wake ls shows the numbers)") }
            _ = try removeWake(id, number)
            return "Removed wake-up \(number)."
        default:
            break
        }
        let now = Date()
        let parsed: (time: BotWakeTime, rest: [String])
        do { parsed = try BotWakeTime.parse(words, now: now) } catch { throw AgentError(String(describing: error)) }
        let note = parsed.rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let check = check?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let check {
            guard !check.isEmpty else { throw AgentError("--check needs a command.") }
            // A check is run by this Mac, so it's held to what the bot itself may run.
            switch entry.settings.access ?? .full {
            case .full: break
            case .readOnly: throw AgentError("A check runs a command, so it isn't for a read-only bot. Set the wake-up without --check and look yourself.")
            case .operator:
                guard let command = BotCommand.words(check), BotCommand.allows(entry.settings.runs ?? [], command) else {
                    throw AgentError("A check has to be one of the commands you run on your own, word for word. This one isn't.")
                }
            }
        } else if note.isEmpty {
            throw AgentError("Say what to do then, for a you that remembers nothing: perla wake \(words.prefix(2).joined(separator: " ")) \"…\"")
        } else if case .every(let seconds) = parsed.time, seconds < 300 {
            // Each of these rounds is a turn of its brain, which is your plan's to pay for.
            throw AgentError("A round that wakes you every time can't be closer than 5 minutes apart. To look more often, give it a check, which wakes you only when there's news: perla wake --check \"<command>\" every 1m \"…\"")
        }
        var list = wakes[id] ?? []
        guard list.count < 30 else { throw AgentError("You have 30 wake-ups already. Remove some first: perla wake ls, perla wake rm <number>.") }
        var next = now
        if case .once(let date) = parsed.time { next = date } else { next = parsed.time.next(after: now) ?? now }
        var isFolder: ObjCBool = false
        let stood = folder.flatMap { FileManager.default.fileExists(atPath: $0, isDirectory: &isFolder) && isFolder.boolValue ? $0 : nil }
        let wake = BotWake(id: (list.map(\.id).max() ?? 0) + 1, time: parsed.time, note: note, check: check,
                           folder: check == nil ? nil : stood, next: next)
        list.append(wake)
        wakes[id] = list
        Self.write(list, to: BotHome.wakes(id))
        log("bots: \(id) set wake-up \(wake.id): \(wake.time.words)")
        return "Set wake-up \(wake.id): \(wake.time.words), next \(BotText.minute(next))."
    }

    func wakeList(_ id: String) throws -> [BotWake] {
        _ = try entry(id)
        return (wakes[id] ?? []).sorted { $0.next < $1.next }
    }

    func removeWake(_ id: String, _ number: Int) throws -> [BotWake] {
        _ = try entry(id)
        guard let index = wakes[id]?.firstIndex(where: { $0.id == number }) else { throw AgentError("There's no wake-up \(number). perla wake ls shows them.") }
        wakes[id]?.remove(at: index)
        Self.write(wakes[id] ?? [], to: BotHome.wakes(id))
        return try wakeList(id)
    }

    /// Wakes whoever is due. One that was missed while the Mac slept comes once, not once for every round missed.
    private func tick() {
        let now = Date()
        for (id, list) in wakes where entries[id] != nil {
            var list = list, due: [BotWake] = []
            for index in list.indices.reversed() where list[index].next <= now {
                due.append(list[index])
                if let next = list[index].time.next(after: now) { list[index].next = next } else { list.remove(at: index) }
            }
            guard !due.isEmpty else { continue }
            wakes[id] = list
            Self.write(list, to: BotHome.wakes(id))
            for wake in due.reversed() {
                if wake.check == nil {
                    // It starts from how its projects stand now, not from what it remembers.
                    standing(id) { [self] said in deliver(id, BotText.woke(wake, standing: said), fromYou: false) }
                } else {
                    check(id, wake)
                }
            }
        }
    }

    /// Runs a wake-up's check off the queue. The bot hears when what it says changes: trouble that
    /// appears, changes, or clears.
    private func check(_ id: String, _ wake: BotWake) {
        let key = "\(id)/\(wake.id)"
        guard let entry = entries[id], let command = wake.check, checking.insert(key).inserted else { return }
        let access = entry.settings.access ?? .full, runs = entry.settings.runs ?? []
        let folder = wake.folder ?? BotFiles(id: id).folder.path
        DispatchQueue.global().async { [self] in
            let outcome: BotRunner.Outcome
            switch access {
            case .full:
                outcome = BotRunner.shell(command, folder: folder, timeout: 120)
            case .operator:
                // Your list may have changed since the wake-up was set.
                if let words = BotCommand.words(command), BotCommand.allows(runs, words) {
                    outcome = BotRunner.run(words, timeout: 120)
                } else {
                    outcome = .init(status: 126, said: "This check isn't one of your commands any more, so it wasn't run. Remove the wake-up, or ask for the command back.")
                }
            case .readOnly:
                outcome = .init(status: 126, said: "A read-only bot's wake-up can't run a check. Remove it and set one without --check.")
            }
            agent.queue.async { [self] in
                checking.remove(key)
                let news: String? = outcome.status == 0 && outcome.said.isEmpty ? nil : "\(outcome.status)\n\(outcome.said)"
                // One that was due only once is gone from the list by now.
                let index = wakes[id]?.firstIndex { $0.id == wake.id }
                let before = index.flatMap { wakes[id]?[$0].lastSaid } ?? wake.lastSaid
                guard news != before, entries[id] != nil else { return }
                if let index {
                    wakes[id]?[index].lastSaid = news
                    Self.write(wakes[id] ?? [], to: BotHome.wakes(id))
                }
                deliver(id, BotText.alarm(wake, said: news == nil ? nil : outcome.said, status: outcome.status), fromYou: false)
            }
        }
    }

    // MARK: Knowing its projects (on queue)

    /// It manages its projects. A normal bot only helps with them, so none of this is for it.
    private func isSuper(_ id: String) -> Bool { entries[id]?.settings.kind == .superBot }

    private func normal(_ entry: Entry) -> AgentError {
        AgentError("\(entry.settings.name) is a normal bot. Learning a project and status commands are for a super bot: \(person) chooses that on its page in Perla.")
    }

    /// Tells the bot to study a project and write what it knows, or to look again when it has.
    func learn(_ id: String, project: String) throws {
        let entry = try entry(id)
        guard isSuper(id) else { throw normal(entry) }
        let projects = entry.settings.projects ?? []
        let name = (project as NSString).lastPathComponent
        guard projects.contains(project), let key = BotProject.keys(projects)[project] else {
            throw AgentError("\(name) isn't one of \(entry.settings.name)'s projects.")
        }
        let files = BotFiles(id: id)
        let again = files.learned(projects)[project] != nil
        try? FileManager.default.createDirectory(at: files.knowledge(key), withIntermediateDirectories: true)
        lookAhead(id)
        note(id, again ? "\(entry.settings.name) is looking at \(name) again." : "\(entry.settings.name) is learning \(name), and will tell you what it knows.")
        deliver(id, BotText.learn(project: project, key: key, folder: files.folder.path, person: person, again: again,
                                  hasStatus: entry.status[project] != nil), fromYou: false)
    }

    /// A bot with a project looks two weeks ahead once a week. Set once, with its first project; it's
    /// the bot's and yours to change or remove after that.
    private func lookAhead(_ id: String) {
        guard var entry = entries[id], entry.state.lookAhead != true else { return }
        var list = wakes[id] ?? []
        guard list.count < 30 else { return }
        // The first morning of the week, as this Mac counts weeks.
        let time = BotWakeTime.daily(hour: 9, minute: 0, weekday: Calendar.current.firstWeekday)
        let now = Date()
        list.append(BotWake(id: (list.map(\.id).max() ?? 0) + 1, time: time, note: BotText.lookAhead(person: person), next: time.next(after: now) ?? now))
        wakes[id] = list
        Self.write(list, to: BotHome.wakes(id))
        entry.state.lookAhead = true
        entries[id] = entry
        BotFiles(id: id).save(entry.state)
    }

    /// A bot that's normal again loses the look ahead Perla set for it, and gets it back as a super bot.
    private func forgetLookAhead(_ id: String) {
        guard var entry = entries[id], entry.state.lookAhead == true else { return }
        let ours = BotText.lookAhead(person: person)
        wakes[id]?.removeAll { $0.note == ours && $0.check == nil }
        Self.write(wakes[id] ?? [], to: BotHome.wakes(id))
        entry.state.lookAhead = nil
        entries[id] = entry
        BotFiles(id: id).save(entry.state)
    }

    /// Runs each project's status command, off the queue, and comes back on it with what they said.
    /// Empty when no project has one, and for a normal bot.
    private func standing(_ id: String, _ then: @escaping (String) -> Void) {
        guard let entry = entries[id] else { return }
        let commands = !isSuper(id) ? [] : (entry.settings.projects ?? []).compactMap { project in entry.status[project].map { (project: project, command: $0) } }
        guard !commands.isEmpty else { return then("") }
        DispatchQueue.global().async { [self] in
            let said = commands.map { each -> String in
                guard let words = BotCommand.words(each.command) else {
                    return BotText.standing(project: each.project, command: each.command, said: "It isn't one plain command, so it wasn't run.", status: 126)
                }
                let outcome = BotRunner.run(words, timeout: 30, folder: each.project)
                // It rides on top of every wake-up, so a long one is cut.
                var said = outcome.said
                if said.count > 4_000 { said = said.prefix(3_000) + "\n… (\(said.count - 3_900) characters left out) …\n" + said.suffix(900) }
                return BotText.standing(project: each.project, command: each.command, said: said, status: outcome.status)
            }.joined(separator: "\n\n")
            agent.queue.async { then(said) }
        }
    }

    /// The brain asks how its projects stand (`perla status`).
    func status(_ id: String, reply: @escaping (Response) -> Void) {
        guard let entry = entries[id] else { return reply(.error("There's no bot called \(id) on this Mac.")) }
        guard isSuper(id) else { return reply(.error(String(describing: normal(entry)))) }
        let projects = entry.settings.projects ?? []
        guard !projects.isEmpty else { return reply(.error("You have no projects, so there's nothing to show.")) }
        let without = projects.filter { entry.status[$0] == nil }.map { ($0 as NSString).lastPathComponent }
        let missing = without.isEmpty ? "" : "No status command yet for: \(without.joined(separator: ", ")). Propose one read-only command that prints how such a project stands: perla status set <project> <command>"
        standing(id) { said in
            reply(.text([said, missing].filter { !$0.isEmpty }.joined(separator: "\n\n")))
        }
    }

    /// The brain proposes a project's status command (`perla status set`). It's put to you exactly as
    /// it will run, and kept only on your yes: from then on this Mac runs it by itself.
    func statusSet(_ id: String, project word: String, command: String) throws -> String {
        let entry = try entry(id)
        guard isSuper(id) else { throw normal(entry) }
        let projects = entry.settings.projects ?? []
        guard let project = BotProject.named(word, among: projects) else {
            throw AgentError(projects.isEmpty ? "You have no projects to set a status command for."
                             : "\(word) isn't one of your projects. They are: \(projects.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")).\nusage: perla status set <project> <command>")
        }
        guard let line = try Self.commands([command], bot: BotFiles(id: id).folder).first else {
            throw AgentError("usage: perla status set <project> <command>")
        }
        let name = (project as NSString).lastPathComponent
        guard entry.status[project] != line else { return "That is \(name)'s status command already." }
        guard waiting[id]?.values.contains(where: { $0.command == line && $0.status == project }) != true else {
            throw AgentError("That's already waiting for \(person)'s answer. You'll hear when they tap.")
        }
        let why = "A status command for \(name). The Mac would run it before each of my wake-ups, and when I check how things stand, so I start from what is true now."
        let message = BotMessage(bot: id, from: .bot, text: why, choices: [BotMessage.approve, BotMessage.refuse], command: line)
        waiting[id, default: [:]][message.id] = Waiting(command: line, date: Date(), status: project)
        Self.write(waiting[id] ?? [:], to: BotHome.waiting(id))
        entries[id]?.answerBy = nil
        try arrived(message)
        return "Asked \(person). It isn't set yet. Don't wait in this turn: you get <perla event=\"approved\"> with what it says once they tap Approve, or <perla event=\"refused\">."
    }

    /// The brain asks what happened in its projects, or in one, since it last asked (`perla changes`).
    func changes(_ id: String, project word: String?, reply: @escaping (Response) -> Void) {
        do {
            var entry = try entry(id)
            let projects = entry.settings.projects ?? []
            guard !projects.isEmpty else { throw AgentError("You have no projects, so there's nothing to look at.") }
            var chosen = projects
            if let word, !word.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let project = BotProject.named(word, among: projects) else {
                    throw AgentError("\(word) isn't one of your projects. They are: \(projects.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")).")
                }
                chosen = [project]
            }
            let now = Date(), looked = entry.state.looked ?? [:]
            var next = looked.filter { projects.contains($0.key) }
            for project in chosen { next[project] = now }
            entry.state.looked = next
            entries[id] = entry
            BotFiles(id: id).save(entry.state)
            DispatchQueue.global().async { [self] in
                let said = chosen.map { project in
                    ProjectChanges.report(project, since: looked[project] ?? now.addingTimeInterval(-7 * 86_400), first: looked[project] == nil)
                }.joined(separator: "\n\n")
                agent.queue.async { reply(.text(said)) }
            }
        } catch {
            reply(.error(String(describing: error)))
        }
    }

    // MARK: Calls (on queue)

    /// How a bot leaves word after a call you didn't take: aloud, unless it's set to write.
    func leavesVoice(_ id: String) -> Bool { entries[id]?.settings.answers != .text }

    func name(_ id: String) -> String? { entries[id]?.settings.name }

    /// A line of Perla's own in the chat, such as a call you missed.
    func remark(_ id: String, _ text: String) { note(id, text) }

    /// What the voice on a call needs to be this bot: its name and voice, who it is, what it
    /// remembers, and the last of your chat.
    func callContext(_ id: String) throws -> (name: String, voice: BotVoiceChoice?, soul: String, memory: String, recent: [BotMessage]) {
        let entry = try entry(id)
        let files = BotFiles(id: id)
        let read: (String) -> String = { name in
            (try? String(contentsOf: files.folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        return (entry.settings.name, entry.settings.voice, read("SOUL.md"), read("MEMORY.md"), files.messages(before: nil, limit: 12))
    }

    /// The voice on a call asks the brain something. Its answer comes back through `say`.
    func ask(_ id: String, _ text: String) {
        guard entries[id] != nil else { return }
        deliver(id, BotText.callQuestion(text, from: person), fromYou: true, forCall: true)
    }

    /// A line of a call as it was said, kept in the chat like any other, already read.
    func spoken(_ id: String, by sender: BotMessage.Sender, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard entries[id] != nil, !text.isEmpty else { return }
        try? record(BotMessage(bot: id, from: sender, text: text))
        read(id)
    }

    /// The call is over: the chat says there was one, and for how long.
    func callEnded(_ id: String, seconds: TimeInterval) {
        let minutes = Int((seconds / 60).rounded(.up))
        note(id, "Voice call · \(minutes) min")
        read(id)
    }

    // MARK: The brain

    private func worker(_ id: String) -> DispatchQueue {
        if let queue = workers[id] { return queue }
        let queue = DispatchQueue(label: "perladev.bot.\(id)")
        workers[id] = queue
        return queue
    }

    /// Types `text` into the brain's terminal, starting the brain first if it isn't running. On queue.
    private func deliver(_ id: String, _ text: String, fromYou: Bool, forCall: Bool = false) {
        guard var entry = entries[id] else { return }
        var text = text
        let today = BotText.day(Date())
        if let last = entry.state.day, last != today { text = BotText.newDay(today: Date(), last: last) + "\n" + text }
        if entry.state.day != today {
            entry.state.day = today
            BotFiles(id: id).save(entry.state)
        }
        let asleep = entry.terminal == nil
        if asleep { entry.waking = true }
        entries[id] = entry
        if asleep { changed() }

        let settings = entry.settings, status = entry.status, fresh = entry.state.fresh == true
        let roots = agent.config.projectRoots, person = person
        worker(id).async { [self] in
            var failure: String?
            // Where its brain stands as this is typed, asked of the engine itself: what the agent
            // has heard about it can be a moment old.
            var turn = 0, busy = false
            do {
                if try Self.wake(id, settings, status: status, fresh: fresh, person: person, projectRoots: roots) {
                    log("bots: started \(id) (\(settings.brain))")
                }
                let now = Self.record(BotText.terminalName(id))
                turn = now?["turn"].int ?? 0
                busy = now?["status"]["state"].string == "working"
                try Self.hc(["send", BotText.terminalName(id), text], timeout: 90)
            } catch {
                failure = String(describing: error)
            }
            agent.queue.async { [self] in
                guard var entry = entries[id] else { return }
                entry.waking = false
                // Typed while it works, a message waits for that turn to end, so the turn after is its answer's.
                if failure == nil, fromYou { entry.answerBy = turn + (busy ? 2 : 1) }
                if failure == nil, forCall { agent.calls.asked(id, brainWasIdle: !busy) }
                if failure == nil, fresh {
                    entry.state.fresh = nil
                    BotFiles(id: id).save(entry.state)
                }
                entries[id] = entry
                if let failure { undelivered(id, text, why: failure) } else { changed() }
            }
        }
    }

    /// On queue. A brain stuck on a question takes nothing typed, so the message waits for the answer.
    private func undelivered(_ id: String, _ text: String, why: String) {
        guard var entry = entries[id] else { return }
        let name = entry.settings.name
        if entry.terminal?.status == .blocked || entry.terminal?.status == .error {
            let first = entry.undelivered.isEmpty
            entry.undelivered.append(text)
            entries[id] = entry
            if first { note(id, "\(name) is waiting on a question in the terminal. This goes through once it's answered.") }
        } else {
            entry.answerBy = nil
            entries[id] = entry
            log("bots: couldn't reach \(id): \(why)")
            note(id, "That didn't reach \(name). \(why)")
        }
    }

    /// Ends the brain's terminal. On queue; the work happens on the bot's own queue.
    private func end(_ id: String) {
        entries[id]?.answerBy = nil
        entries[id]?.undelivered = []
        worker(id).async {
            _ = try? Self.hc(["kill", BotText.terminalName(id)], timeout: 20)
            _ = try? Self.hc(["rm", BotText.terminalName(id)], timeout: 20)
        }
    }

    func control(_ id: String, _ action: BotAction) throws {
        var entry = try entry(id)
        switch action {
        case .interrupt:
            worker(id).async { _ = try? Self.hc(["interrupt", BotText.terminalName(id)], timeout: 20) }
        case .sleep:
            end(id)
        case .fresh:
            entry.state.fresh = true
            entries[id] = entry
            BotFiles(id: id).save(entry.state)
            end(id)
        }
    }

    // MARK: What the engine says (on queue)

    /// Every bot's terminal as it is now, from the watcher.
    func terminalsChanged(_ live: [String: BotTerminal]) {
        var changedAny = false
        for (id, old) in entries {
            var entry = old
            let before = old.terminal, now = live[id]
            guard before != now else { continue }
            entry.terminal = now
            if let now, let turn = entry.answerBy, now.turn >= turn {
                // The turn your message was for ended and you heard nothing: remind it once how to reach you.
                entry.answerBy = nil
                worker(id).async { [person] in
                    _ = try? Self.hc(["send", BotText.terminalName(id), BotText.nudge(person: person)], timeout: 60)
                }
            }
            if now == nil { entry.answerBy = nil }
            let wasStuck = before?.status == .blocked || before?.status == .error
            let isStuck = now?.status == .blocked || now?.status == .error
            let waiting = wasStuck && !isStuck && now != nil ? entry.undelivered : []
            if !waiting.isEmpty || now == nil { entry.undelivered = [] }
            entries[id] = entry
            changedAny = true
            for text in waiting { deliver(id, text, fromYou: false) }
        }
        if changedAny { changed() }
    }

    /// An agent on this Mac needs someone or finished. Bots that watch hear about it, unless it's theirs:
    /// what a bot started reports to it through `hc` already.
    func agentAlert(_ line: String, about address: String, in folder: String, startedBy ancestors: [String]) {
        let folder = Self.plain(folder)
        for (id, entry) in entries where entry.settings.watches {
            if let own = entry.terminal?.address, own == address || ancestors.contains(own) { continue }
            // Hired for projects, it hears about those and nothing else.
            if let projects = entry.settings.projects, !projects.isEmpty,
               !projects.map(Self.plain).contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }) { continue }
            entries[id]?.notes.append(line)
            // Several at once make one message.
            guard entry.notes.isEmpty else { continue }
            agent.queue.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, let notes = entries[id]?.notes, !notes.isEmpty else { return }
                entries[id]?.notes = []
                deliver(id, BotText.note(notes.joined(separator: "\n"), event: "agents"), fromYou: false)
            }
        }
    }

    /// A folder as both the engine and a project list would write it, whichever way a link in it points.
    private static func plain(_ folder: String) -> String {
        URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
    }

    // MARK: hc (off queue)

    /// Runs `hc` and gives what it printed. Throws with its own words when it fails.
    @discardableResult
    private static func hc(_ arguments: [String], timeout: TimeInterval) throws -> String {
        // Run from inside a terminal of the engine (a test), hc would sign what's typed as that terminal's.
        var environment = Shell.environment
        environment.removeValue(forKey: "HC_TERMINAL_ID")
        let result = try Shell.run("hc", arguments, timeout: timeout, environment: environment)
        guard result.ok else {
            let said = JSON.parse(Data(result.stdout.utf8))?["error"].string ?? result.combined
            throw AgentError(said.isEmpty ? "hc \(arguments.first ?? "") failed (\(result.status))" : said)
        }
        return result.stdout
    }

    private static func record(_ name: String) -> JSON? {
        (try? hc(["get", name, "--json"], timeout: 20)).flatMap { JSON.parse(Data($0.utf8)) }
    }

    /// Makes sure the brain runs. Answers whether it had to be started.
    private static func wake(_ id: String, _ settings: BotFiles.Settings, status: [String: String], fresh: Bool, person: String, projectRoots: [String]) throws -> Bool {
        let name = BotText.terminalName(id)
        // A project that was moved or deleted would stop the brain from starting.
        let projects = (settings.projects ?? []).filter { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
        }
        if record(name)?["state"].string == "live" {
            // Running, but perhaps still on a question from when it started.
            try settle(name, projects: projects)
            return false
        }
        guard let program = AgentPrograms.command(for: settings.brain) else {
            throw AgentError("\(settings.name)'s brain, \(settings.brain), isn't an agent this Mac knows.")
        }
        let files = BotFiles(id: id)
        var rules: URL?
        if let access = settings.access, access.isHeld {
            // Never started wider than it was set: without the rules in place, it doesn't start.
            guard settings.brain == "claude" else {
                throw AgentError("\(settings.name) is \(access == .operator ? "an operator" : "read-only"), which needs Claude Code as its brain.")
            }
            let url = BotHome.readOnlySettings(id)
            let folder = files.folder.resolvingSymlinksInPath().path
            let held = BotHome.readOnlyRules(folder: folder, projects: projects.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                                             operates: access == .operator)
            try JSONSerialization.data(withJSONObject: held, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: url, options: .atomic)
            rules = url
        }
        let brain = BotBrain.of(settings.brain, projects: projects, model: settings.model, readOnly: rules)
        try files.writeInstructions(settings, status: status, person: person, projectRoots: projectRoots, imports: brain.imports)
        // One that ended keeps its name until it's removed.
        _ = try? hc(["rm", name], timeout: 20)
        let command = launch(program.run + brain.extra, resume: fresh ? [] : brain.resume, bot: id, shell: program.shell,
                             readOnly: rules != nil)
        try hc(["run", "--bg", "--json", "--name", name, "--cwd", files.folder.path, "--no-parent",
                "--label", "\(HerdrTerminal.botLabel)=\(id)", "--"] + command, timeout: 60)
        try settle(name, projects: projects)
        guard record(name)?["state"].string == "live" else {
            let screen = (try? hc(["read", name, "--lines", "20"], timeout: 20)) ?? ""
            let last = screen.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
            throw AgentError("\(program.name) ended as soon as it started." + (last.map { " It said: \($0)" } ?? ""))
        }
        return true
    }

    /// Waits until the brain is ready for typing, or gave up. Claude Code asks about each folder it's
    /// let into ("Adding a new directory"), every time it starts; you chose those folders for this bot,
    /// so that's answered yes here. Anything else it asks is yours to answer, in its terminal.
    private static func settle(_ name: String, projects: [String]) throws {
        let chosen = Set(projects.map(plain))
        for _ in 0..<40 {
            guard let record = record(name), record["state"].string == "live" else { return }
            // An agent that says what it's doing is up.
            if record["status"]["state"].string != nil { return }
            let screen = (try? hc(["read", name, "--lines", "0"], timeout: 20)) ?? ""
            let lines = screen.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if lines.contains(where: { $0.hasPrefix("Adding a new directory") }), lines.contains(where: { $0.hasSuffix("Yes, add it") }) {
                guard let asked = lines.first(where: { $0.hasPrefix("/") }), chosen.contains(plain(asked)) else {
                    throw AgentError("It's asking about a folder that isn't one of its projects. Open its terminal to answer.")
                }
                // The arrow marks the answer Return would give.
                let onYes = lines.contains { $0.hasPrefix("❯") && $0.hasSuffix("Yes, add it") }
                _ = try? hc(["keys", name] + (onYes ? ["enter"] : ["down", "enter"]), timeout: 20)
            } else if lines.contains(where: { $0.hasPrefix("Enter to confirm") }) {
                throw AgentError("It's asking something in its terminal before it can start. Open the terminal to answer.")
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// The brain in the person's login shell, so it finds what their terminal finds, with `perla` on
    /// its PATH and the bot's name in its environment. With `resume`, the last conversation is tried
    /// first; a folder that has none starts a new one.
    private static func launch(_ run: [String], resume: [String], bot: String, shell: String, readOnly: Bool = false) -> [String] {
        let isFish = (shell as NSString).lastPathComponent == "fish"
        let bin = Shell.quote(BotHome.bin.path)
        let more = resume.map(Shell.quote).joined(separator: " ")
        // A home the tests moved has to be the brain's too, or `perla` would look for another agent.
        let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"].map(Shell.quote)
        let script: String
        if isFish {
            let start = resume.isEmpty ? "exec $argv[2..]" : "command $argv[2..] \(more); or exec $argv[2..]"
            script = "set -e CLAUDE_CODE_CHILD_SESSION; set -x PERLA_BOT \(bot); \(readOnly ? "set -x PERLA_READONLY 1; " : "")set -x PATH \(bin) $PATH; "
                + (home.map { "set -x CFFIXED_USER_HOME \($0); " } ?? "") + start
        } else {
            let start = resume.isEmpty ? "exec \"$@\"" : "\"$@\" \(more) || exec \"$@\""
            // A brain started from inside another Claude session wouldn't save its conversation.
            script = "unset CLAUDE_CODE_CHILD_SESSION; export PERLA_BOT=\(bot); \(readOnly ? "export PERLA_READONLY=1; " : "")export PATH=\(bin):\"$PATH\"; "
                + (home.map { "export CFFIXED_USER_HOME=\($0); " } ?? "") + start
        }
        return [shell, "-lic", script, shell] + run
    }
}
