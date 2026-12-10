import Foundation

// Wire protocol between the iPhone app and the Mac agent.
//
// Text WebSocket frames carry JSON: the phone sends `ClientFrame`s, the agent
// answers with `ServerFrame.response` (same id) and pushes `ServerFrame.event`s.
// Binary frames carry raw terminal bytes, see `TerminalFrame`.

public enum PDProtocol {
    public static let version = 1
    public static let defaultPort: UInt16 = 7878
    public static let urlScheme = "perladev"

    // The same words on all three ports, so a phone can tell these apart from a network failure.
    public static let notPairedMessage = "This device isn't paired with this Mac."
    public static let phoneAccessOffMessage = "Phone access is turned off on this Mac."

    public static let encoder = JSONEncoder()
    public static let decoder = JSONDecoder()
}

public struct ClientFrame: Codable, Sendable {
    public var id: Int
    public var request: Request

    public init(id: Int, request: Request) {
        self.id = id
        self.request = request
    }
}

public enum ServerFrame: Codable, Sendable {
    case response(id: Int, result: Response)
    case event(Event)
}

public enum ClientRole: String, Codable, Sendable {
    case phone, hook
    /// The home screen widget asking for the agents at a glance.
    case widget
}

public enum Request: Codable, Sendable {
    case hello(token: String, role: ClientRole, version: Int)
    /// Unpaired phone: trade the 6-digit code shown by `perladev-agent pair` for the token.
    case pairWithCode(code: String)
    /// Paired client: make a new 6-digit code (valid 5 minutes, one use).
    case pairingCodeCreate
    case status
    /// Which devices are connected, for the Mac app's own window.
    case devices
    /// Ends the screen stream from the Mac. The phone hears `screenStop` with "hostStopped".
    case stopStream
    /// The macOS privacy permissions the agent depends on. Asked of the running
    /// agent because macOS attributes permissions to the process that uses them.
    case permissions
    /// Shows the system prompt for one of `permissions`. Loopback only.
    case permissionRequest(id: String)
    /// Opens System Settings on this Mac at one of `permissions`, so a phone can turn it on
    /// through the screen stream. Agent 0.9.3 and later.
    case permissionSettings(id: String)
    /// Turns phone access on or off, saved in the config. Loopback only.
    case setPhoneAccess(allowed: Bool)
    /// Replaces the pairing token and drops every phone. Loopback only.
    case unpairAll
    /// Ends the running agent, so an updated one can start. Loopback only.
    case quit
    case macAction(MacAction)
    /// Windows open on the Mac's screen, with previews.
    case windows

    // Control of the Mac itself.
    case setVolume(Int)
    /// Memory breakdown, drives, battery health, network speed.
    case macDetails
    case apps
    case installedApps
    case appAction(pid: Int32, action: AppAction)
    case appLaunch(path: String)
    case processes
    /// Where each process is now, such as Herdr's shells. Pids not found are left out.
    case processFolders(pids: [Int32])
    case processKill(pid: Int32, force: Bool)
    case clipboardGet
    case clipboardSet(Clipboard)
    /// Saves into `folder` (default ~/Desktop) under a free name; answers with the path.
    case fileUpload(name: String, data: Data, folder: String?)
    case fileDownload(path: String)
    case shortcuts
    case shortcutRun(name: String)
    /// Listening TCP ports (dev servers).
    case ports
    /// Makes a local-only port reachable from this phone; answers `.forward`.
    case portForward(port: Int)
    /// Runs a command in a new terminal, optionally notifying the phone when it ends.
    case run(command: String, cwd: String?, title: String?, notify: Bool)
    /// From `perladev-agent notify`: pushed to phones as `.notification`.
    case notify(title: String, body: String)
    case xcodeInfo(project: String)
    case projects
    /// The agents this Mac can start from a menu, and which are installed. Answers `.agentPrograms`.
    case agentPrograms

    // Terminals are owned by the agent and keep running while the phone is away.
    // `terminalAttach` returns a channel id used by binary frames.
    case terminals
    case terminalCreate(kind: TerminalKind, cwd: String?)
    case terminalAttach(id: String, cols: Int, rows: Int)
    case terminalResize(terminal: UInt32, cols: Int, rows: Int)
    case terminalDetach(terminal: UInt32)
    case terminalKill(id: String)
    case herdrSessions

    // Claude Code running in an agent terminal.
    case claudeStart(project: String)
    case claudeSessions
    case sessionHistory(provider: SessionProvider, pid: Int32, hint: UUID?, cursor: SessionCursor?, older: Bool)
    /// The newest conversations agents had in a folder, to pick one up again. Agent 0.9.4.
    case sessionList(folder: String, limit: Int)
    case claudeWatch(session: String)
    case claudeUnwatch(session: String)
    case claudeSend(session: String, text: String)
    case claudeInterrupt(session: String)
    case approvalResolve(id: String, decision: ApprovalDecision)

    case gitStatus(repo: String)
    case gitDiff(repo: String, path: String?, staged: Bool, untracked: Bool)
    case gitLog(repo: String, limit: Int)
    case gitBranches(repo: String)
    case gitStage(repo: String, paths: [String])
    case gitUnstage(repo: String, paths: [String])
    case gitDiscard(repo: String, paths: [String])
    case gitCommit(repo: String, message: String)
    case gitCheckout(repo: String, branch: String)
    case gitPush(repo: String)
    case gitPull(repo: String)

    case fileList(path: String)
    case fileRead(path: String)
    case fileWrite(path: String, content: String)

    /// Sent by `perladev-agent hook` when Claude Code fires a hook.
    /// `payload` is the hook's raw stdin JSON.
    case hook(event: String, session: String, payload: String)

    // Telling the phone about its agents while the app is closed.
    /// Where to push to this phone. Replaces what it said before. Answers `.text("on")` when this Mac
    /// can push, `.text("off")` when it has no APNs key yet.
    case pushRegister(PushRegistration)
    /// Forgets a phone's push tokens, such as when it removes this Mac.
    case pushUnregister(device: String)
    /// The app came to the front or left it. While it's in front the phone shows its own banner, so the Mac doesn't push.
    case appState(device: String, foreground: Bool)
    /// The agents on this Mac at a glance, for a widget. Answers `.agentBoard`.
    case agentBoard
    /// The same with more of the agents listed, for the widget sizes with room for a list. Answers `.agentBoard`.
    case agentRoster

    // Bots: agents with their own folder, personality and memory, which you talk to like people.
    /// Every bot on this Mac. Answers `.bots`.
    case bots
    /// Makes a bot and its folder. Answers `.bot`.
    case botCreate(BotDraft)
    /// Changes a bot's name, line, brain or what it hears. Answers `.bot`.
    case botUpdate(bot: String, draft: BotDraft)
    /// Ends the bot's brain and moves its folder to the Trash.
    case botDelete(bot: String)
    /// The chat's last `limit` messages before a date (nil: the newest), oldest first. Answers `.botMessages`.
    case botMessages(bot: String, before: Date?, limit: Int)
    /// Says something to a bot, starting its brain if needed. `voice` is the recording it was said in,
    /// kept beside the message. Answers `.botMessage` with the message as saved.
    case botSend(bot: String, text: String, voice: Data?, seconds: Double?)
    /// A message as audio: your voice note, or a bot's message said in its voice, which the Mac makes
    /// the first time it's asked for. Answers `.fileData`.
    case botVoice(bot: String, message: String)
    /// Gives a bot a voice, or with nil takes it away. Answers `.bot`.
    case botSetVoice(bot: String, voice: BotVoiceChoice?)

    // Voices: providers reached with your API key, which stays on the Mac.
    /// The voice providers this Mac knows, and which have a key. Answers `.voiceProviders`.
    case voiceProviders
    /// Saves a provider's key, where its API is, and its model. A nil field stays as it is; an empty
    /// key removes the key. Answers `.voiceProviders`.
    case voiceProviderSet(provider: String, key: String?, baseURL: String?, model: String?)
    /// The voices a provider offers. Answers `.voices`.
    case voices(provider: String)
    /// The speech models a provider offers today, asked of the provider itself. Empty for one with
    /// no model to choose. Answers `.voices`, each one a model.
    case voiceModels(provider: String)
    /// A few words in a voice, to hear it before choosing. Answers `.fileData`.
    case voiceSample(voice: BotVoiceChoice, text: String)

    // A live call with a bot. Its sound travels as binary frames on `CallAudio.channel`.
    /// Starts a call with a bot from this phone. Answers `.ok` at once; `.call` events say how it goes.
    case callStart(bot: String)
    /// Hangs up this phone's call.
    case callEnd
    /// Picks up a bot's call on this phone, or declines it, which leaves what it had to say as a message.
    case ringAnswer(bot: String, accept: Bool)
    /// You've read the chat up to now.
    case botRead(bot: String)
    case botControl(bot: String, action: BotAction)
    /// From `perla say`, run by a bot's brain: a message to you. `call` marks it as the answer to a
    /// question from a call (`perla say --call`), `voice` asks for it to be a voice message
    /// (`perla say --voice`). Loopback only.
    case botSay(bot: String, text: String, call: Bool?, voice: Bool?, image: String? = nil)
    /// From `perla call`, run by a bot's brain: ring your phones with this to tell you. Loopback only.
    case botRing(bot: String, text: String)
    /// From `perla ask`, run by a bot's brain: a question with answers to tap. Loopback only.
    case botAsk(bot: String, text: String, choices: [String])
    /// From `perla wake`, run by a bot's brain: sets, lists or removes its wake-ups. `check` is a
    /// command the Mac runs first, `folder` where the brain stood. Answers `.text`. Loopback only.
    case botWake(bot: String, words: [String], check: String?, folder: String?)
    /// From `perla run`, run by an operator bot's brain: one of its listed commands. One it runs on
    /// its own answers `.text` with what it said; one that waits for you is asked in the chat and
    /// answers `.text` at once. Loopback only.
    case botRun(bot: String, command: String, why: String?, folder: String?)
    /// Your tap on one of a question's answers. Answers `.botMessage` with your answer as saved.
    case botAnswer(bot: String, message: String, choice: String)
    /// A message's picture. Answers `.fileData`.
    case botImage(bot: String, message: String)
    /// A bot's wake-ups, soonest first. Answers `.botWakes`.
    case botWakes(bot: String)
    /// Removes one of a bot's wake-ups. Answers `.botWakes` with what's left.
    case botWakeRemove(bot: String, wake: Int)
    /// Tells a bot to study one of its projects, or to look at it again, and write what it knows.
    case botLearn(bot: String, project: String)
    /// From `perla status`, run by a bot's brain: how its projects stand now, from their status
    /// commands, which this Mac runs. Answers `.text`. Loopback only.
    case botStatus(bot: String)
    /// From `perla status set`, run by a bot's brain: proposes a project's status command, which is
    /// put to you in the chat and kept on your yes. Answers `.text` at once. Loopback only.
    case botStatusSet(bot: String, project: String, command: String)
    /// From `perla changes`, run by a bot's brain: what happened in its projects, or in one, since
    /// it last looked. Answers `.text`. Loopback only.
    case botChanges(bot: String, project: String?)
}

/// Things the phone can ask the Mac itself to do.
public enum MacAction: String, Codable, Sendable {
    case sleepDisplay
    case keepAwakeOn
    case keepAwakeOff
    case lock
    case sleep
    case restart
    case shutDown
    case mute
    case unmute
    case playPause
    case nextTrack
    case previousTrack
}

public enum AppAction: String, Codable, Sendable {
    case activate, hide, quit, forceQuit
}

public enum Response: Codable, Sendable {
    case ok
    case error(String)
    case hello(HelloInfo)
    case pairingCode(code: String, expires: Date)
    case token(String)
    case status(MacStatus)
    case devices(ConnectedDevices)
    case permissions([MacPermission])
    case permissionGranted(Bool)
    case windows(WindowList)
    case macDetails(MacDetails)
    case apps([RunningApp])
    case installedApps([InstalledApp])
    case processes([ProcessItem])
    /// Pid, as text, to folder.
    case processFolders([String: String])
    case clipboard(Clipboard)
    case fileData(name: String, data: Data)
    case shortcuts([String])
    case ports([ListeningPort])
    case forward(host: String, port: Int)
    case xcodeInfo(XcodeInfo?)
    case projects([Project])
    case agentPrograms([AgentProgram])
    case terminals([TerminalInfo])
    case terminalInfo(TerminalInfo)
    case terminal(id: UInt32)
    case herdrSessions([HerdrSession])
    case claudeSession(ClaudeSession)
    case claudeSessions([ClaudeSession])
    case sessionHistory(SessionPage?)
    case pastSessions([PastSession])
    case claudeTranscript([ChatItem])
    case gitStatus(GitStatus)
    case gitLog([GitCommit])
    case gitBranches([GitBranch])
    /// Diffs and command output (push/pull/commit).
    case text(String)
    case files([FileEntry])
    case file(FileContent)
    /// What the hook process should print to stdout (nil = print nothing).
    case hookOutput(String?)
    case agentBoard(AgentBoard)
    case bots([Bot])
    case bot(Bot)
    case botMessages([BotMessage])
    case botMessage(BotMessage)
    case botWakes([BotWake])
    case voiceProviders([VoiceProvider])
    case voices([VoiceInfo])
}

public enum Event: Codable, Sendable {
    case terminalExited(id: UInt32)
    /// The full list of live terminals, sent whenever one starts or exits.
    case terminalsChanged([TerminalInfo])
    /// New transcript items. `reset` means the transcript was replaced
    /// (e.g. `/clear`) and `items` is the full new list.
    case claudeItems(session: String, items: [ChatItem], reset: Bool)
    case claudeState(ClaudeSession)
    /// The full list of pending approvals, sent whenever it changes.
    case approvals([Approval])
    /// Something worth a phone notification (a command finished, …).
    case notification(title: String, body: String)
    /// A new line in a chat with a bot, from either side.
    case botMessage(BotMessage)
    /// The full list of bots, sent whenever one changes: what it's doing, its unread count, its last message.
    case botsChanged([Bot])
    /// This phone's call connected, ended, or its bot went to get an answer.
    case call(CallUpdate)
    /// You started talking over the bot: stop playing what it was saying.
    case callFlush
    /// A bot is calling, or stopped calling: it was answered somewhere, declined, or rang out.
    case ring(Ring)
}

// MARK: - Terminal binary frames

/// Binary frame layout: 4-byte big-endian terminal id, then raw bytes.
public enum TerminalFrame {
    public static func encode(id: UInt32, bytes: some Collection<UInt8>) -> Data {
        var data = Data(capacity: 4 + bytes.count)
        withUnsafeBytes(of: id.bigEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: bytes)
        return data
    }

    public static func decode(_ data: Data) -> (id: UInt32, payload: Data)? {
        guard data.count >= 4 else { return nil }
        let id = data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return (id, data.dropFirst(4))
    }
}

// MARK: - Pairing

public struct Pairing: Codable, Sendable, Equatable {
    public var host: String
    public var port: UInt16
    public var token: String

    public init(host: String, port: UInt16, token: String) {
        self.host = host
        self.port = port
        self.token = token
    }

    /// `perladev://pair?host=…&port=…&token=…`
    public var url: URL {
        var c = URLComponents()
        c.scheme = PDProtocol.urlScheme
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "token", value: token),
        ]
        return c.url!
    }

    public init?(url: URL) {
        guard url.scheme == PDProtocol.urlScheme, url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let host = items.first(where: { $0.name == "host" })?.value,
              let token = items.first(where: { $0.name == "token" })?.value
        else { return nil }
        let port = items.first(where: { $0.name == "port" })?.value.flatMap(UInt16.init)
        self.init(host: host, port: port ?? PDProtocol.defaultPort, token: token)
    }
}
