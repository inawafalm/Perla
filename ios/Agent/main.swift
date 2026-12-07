import AppKit
import CoreImage
import Foundation
import PerlaKit
import PerlaScreenHost

// perladev-agent            run the server; in a terminal it also shows a pairing code
// perladev-agent pair       print a 6-digit pairing code (and a QR code) for the iPhone
// perladev-agent hook       Claude Code hook bridge (called by Claude, not by you)
// perladev-agent notify     tell the phone something finished: [--status N] [--title T] [message]
// perladev-agent apns-key   let this Mac push to the phone: <AuthKey_KEYID.p8> [key ID] [team ID], or `off`
// perla say                 a bot's brain telling you something (`perla` is this program under another name)
// perla call                a bot's brain ringing your phones with something to tell you
// perla ask                 a bot's brain asking you something, with answers to tap
// perla wake                a bot's brain setting itself a wake-up: in a while, at a time, or again and again
// perla run                 an operator bot's brain asking for one of its listed commands
// perla status              a bot's brain asking how its projects stand, or proposing a project's status command
// perla changes             a bot's brain asking what happened in its projects since it last looked
// perladev-agent voice-key  give bots voices: <elevenlabs|openai|xai|custom> <API key> [API address] [model], or <provider> off
//
// For the Mac app's own window, each printing one JSON object:
// perladev-agent snapshot | live | stop-stream | phone-settings | pair-info |
//     permissions | permission-request <id> | set-allowed on|off | unpair-all |
//     agents | build | quit | bots | bot-chat <bot> | bot-send <bot> <words> |
//     bot-read <bot> | bot-new <name>

signal(SIGPIPE, SIG_IGN)
let arguments = Array(CommandLine.arguments.dropFirst())

switch arguments.first {
case "hook":
    await HookCommand.run()
    exit(0)

case "notify":
    // `make build; perladev-agent notify --status $? --title Build`
    var status: Int?, title = "Done", words: [String] = []
    var rest = arguments.dropFirst().makeIterator()
    while let word = rest.next() {
        switch word {
        case "--status": status = rest.next().flatMap { Int($0) }
        case "--title": title = rest.next() ?? title
        default: words.append(word)
        }
    }
    var body = words.joined(separator: " ")
    if let status { body = status == 0 ? (body.isEmpty ? "Finished" : body) : "Failed (exit \(status))" + (body.isEmpty ? "" : ": \(body)") }
    if let config = try? AgentConfig.loadOrCreate() {
        _ = await LocalAgent.request(.notify(title: title, body: body.isEmpty ? "Finished" : body), config: config, timeout: 5)
    }
    exit(0)

case "say":
    // `perla say "Done, the tests pass"`, or the message piped in. Which bot is in PERLA_BOT, set where its brain runs.
    //   --voice   as a voice message, said in the bot's voice
    //   --call    the answer to a question from a call, said aloud there
    //   --image   a picture, with the message under it
    let usage = "usage: perla say [--voice] [--call] [--image <file>] \"your message\"   (or pipe the message in)\n  --voice  send it as a voice message, said in your voice\n  --call   your answer to a question from a call, said aloud there\n  --image  send a picture (JPEG, PNG, HEIC, GIF or WebP), with your message under it"
    var words = Array(arguments.dropFirst())
    var bot = ProcessInfo.processInfo.environment["PERLA_BOT"] ?? ""
    var forCall = false, asVoice = false, image: String?
    // Options come first; anything else that looks like one is a slip, not a message.
    while let first = words.first, first.hasPrefix("-"), first != "-" {
        switch first {
        case "--as" where words.count > 1:
            bot = words[1]
            words.removeFirst()
        case "--call": forCall = true
        case "--voice": asVoice = true
        case "--image" where words.count > 1:
            // The agent reads the file, so it's named from the root.
            image = URL(fileURLWithPath: (words[1] as NSString).expandingTildeInPath).standardizedFileURL.path
            words.removeFirst()
        case "--": break
        default:
            print(first == "--help" || first == "-h" ? usage : "perla say: there's no option \(first).\n\(usage)")
            exit(first == "--help" || first == "-h" ? 0 : 2)
        }
        let wasEnd = first == "--"
        words.removeFirst()
        if wasEnd { break }
    }
    var text = words.joined(separator: " ")
    if text.isEmpty, image == nil, isatty(STDIN_FILENO) == 0 {
        text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    }
    guard !bot.isEmpty else {
        print("perla say: this isn't a bot's terminal (PERLA_BOT isn't set).")
        exit(2)
    }
    guard image != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        print(usage)
        exit(2)
    }
    let config = botConfig("say")
    let said = Request.botSay(bot: bot, text: text, call: forCall ? true : nil, voice: asVoice ? true : nil, image: image)
    switch await LocalAgent.request(said, config: config, timeout: 15) {
    case .ok?: print(image != nil ? "Sent the picture." : asVoice ? "Sent as a voice message." : "Sent.")
    case .error(let reason)?:
        print("perla say: \(reason)")
        exit(1)
    default:
        // A read-only brain's commands run in the system's sandbox, which only a plain `perla say "…"` is let out of.
        print(ProcessInfo.processInfo.environment["PERLA_READONLY"] == "1"
              ? "perla say: the message wasn't sent. Your commands run in a sandbox, so send it as one command with the whole message in quotes: perla say \"…\". Line breaks inside the quotes are fine; a heredoc or a pipe can't get out."
              : "perla say: Perla isn't running on this Mac, so the message wasn't sent.")
        exit(1)
    }
    exit(0)

case "call":
    // `perla call "The release build failed, I need a decision"`: rings your phones. Unanswered, the words are left as a message.
    let words = Array(arguments.dropFirst())
    let bot = ProcessInfo.processInfo.environment["PERLA_BOT"] ?? ""
    let text = words.joined(separator: " ")
    guard !bot.isEmpty else {
        print("perla call: this isn't a bot's terminal (PERLA_BOT isn't set).")
        exit(2)
    }
    guard !words.isEmpty, words.first?.hasPrefix("-") != true, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
        print("usage: perla call \"what you want to tell them\"\n  Rings their phone. If they don't pick up, what you wrote is left for them as a message.")
        exit(words.first == "--help" || words.first == "-h" ? 0 : 2)
    }
    let config = botConfig("call")
    switch await LocalAgent.request(.botRing(bot: bot, text: text), config: config, timeout: 15) {
    case .text(let outcome)?: print(outcome)
    case .error(let reason)?:
        print("perla call: \(reason)")
        exit(1)
    default:
        print(ProcessInfo.processInfo.environment["PERLA_READONLY"] == "1"
              ? "perla call: nobody was called. Your commands run in a sandbox, so write it as one command with the words in quotes: perla call \"…\"."
              : "perla call: Perla isn't running on this Mac, so nobody was called.")
        exit(1)
    }
    exit(0)

case "ask":
    // `perla ask "Publish the flyer tonight?" --choices "Publish" "Change it" "Not now"`: a question with answers to tap.
    let usage = "usage: perla ask \"your question\" [--choices \"One\" \"Two\" …]\n  Shows the question in the chat with a button for each answer (Yes and No when you give none).\n  It ends at once; their tap arrives later as a message."
    let words = Array(arguments.dropFirst())
    let bot = ProcessInfo.processInfo.environment["PERLA_BOT"] ?? ""
    let cut = words.firstIndex(of: "--choices") ?? words.count
    let question = words[..<cut].joined(separator: " ")
    let choices = Array(words[min(cut + 1, words.count)...])
    guard !bot.isEmpty else {
        print("perla ask: this isn't a bot's terminal (PERLA_BOT isn't set).")
        exit(2)
    }
    guard words.first?.hasPrefix("-") != true, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        print(usage)
        exit(words.first == "--help" || words.first == "-h" ? 0 : 2)
    }
    let config = botConfig("ask")
    switch await LocalAgent.request(.botAsk(bot: bot, text: question, choices: choices), config: config, timeout: 15) {
    case .ok?: print("Asked. Their answer arrives as a message; don't wait for it in this turn.")
    case .error(let reason)?:
        print("perla ask: \(reason)")
        exit(1)
    default:
        print("perla ask: Perla isn't running on this Mac, so nothing was asked.")
        exit(1)
    }
    exit(0)

case "wake":
    // `perla wake in 15m "see whether the build finished"`, `perla wake ls`, `perla wake rm 3`.
    //   --check "command"   the Mac runs it first, and wakes the bot only when it prints something or fails
    var words = Array(arguments.dropFirst())
    let bot = ProcessInfo.processInfo.environment["PERLA_BOT"] ?? ""
    var check: String?
    while let first = words.first, first.hasPrefix("-") {
        if first == "--check", words.count > 1 {
            check = words[1]
            words.removeFirst(2)
        } else {
            print(BotWakeTime.usage)
            exit(first == "--help" || first == "-h" ? 0 : 2)
        }
    }
    guard !bot.isEmpty else {
        print("perla wake: this isn't a bot's terminal (PERLA_BOT isn't set).")
        exit(2)
    }
    guard !words.isEmpty else {
        print(BotWakeTime.usage)
        exit(2)
    }
    let config = botConfig("wake")
    let wake = Request.botWake(bot: bot, words: words, check: check, folder: FileManager.default.currentDirectoryPath)
    switch await LocalAgent.request(wake, config: config, timeout: 15) {
    case .text(let outcome)?: print(outcome)
    case .error(let reason)?:
        print("perla wake: \(reason)")
        exit(1)
    default:
        print("perla wake: Perla isn't running on this Mac, so nothing was set.")
        exit(1)
    }
    exit(0)

case "run":
    // `perla run /Users/n/game/admin.sh cpu 6`: one of an operator's listed commands, run by the agent.
    //   --why "…"   said with the question, for a command that waits for a yes
    let usage = "usage: perla run [--why \"what it does and why now\"] <command, word for word>\n  Runs one of the commands on your list. One that needs a yes is asked in the chat first, and this ends at once."
    var words = Array(arguments.dropFirst())
    let bot = ProcessInfo.processInfo.environment["PERLA_BOT"] ?? ""
    var why: String?
    if words.first == "--why", words.count > 1 {
        why = words[1]
        words.removeFirst(2)
    }
    guard !bot.isEmpty else {
        print("perla run: this isn't a bot's terminal (PERLA_BOT isn't set).")
        exit(2)
    }
    guard let first = words.first, first != "--help", first != "-h" else {
        print(usage)
        exit(words.isEmpty ? 2 : 0)
    }
    // Written as one quoted line, it's taken as it is; as separate words, each word is kept whole.
    let command = words.count == 1 ? first : BotCommand.line(words)
    let config = botConfig("run")
    let run = Request.botRun(bot: bot, command: command, why: why, folder: FileManager.default.currentDirectoryPath)
    switch await LocalAgent.request(run, config: config, timeout: 120) {
    case .text(let outcome)?: print(outcome)
    case .error(let reason)?:
        print("perla run: \(reason)")
        exit(1)
    default:
        print("perla run: Perla isn't running on this Mac, or the command took longer than two minutes, so there's nothing to show.")
        exit(1)
    }
    exit(0)

case "status":
    // `perla status`: how the bot's projects stand now, from their status commands, which the agent runs.
    // `perla status set game /Users/n/game/admin.sh state`: proposes a project's status command; you approve it in the chat.
    let usage = "usage: perla status                              how your projects stand right now\n       perla status set <project> <command>     propose a project's status command: one read-only command that\n                                                prints how it stands. It's asked in the chat, and this ends at once."
    let words = Array(arguments.dropFirst())
    let bot = ProcessInfo.processInfo.environment["PERLA_BOT"] ?? ""
    guard !bot.isEmpty else {
        print("perla status: this isn't a bot's terminal (PERLA_BOT isn't set).")
        exit(2)
    }
    let request: Request
    if words.isEmpty {
        request = .botStatus(bot: bot)
    } else if words[0] == "set", words.count >= 3 {
        // Written as one quoted line, the command is taken as it is; as separate words, each word is kept whole.
        request = .botStatusSet(bot: bot, project: words[1], command: words.count == 3 ? words[2] : BotCommand.line(Array(words[2...])))
    } else {
        print(usage)
        exit(words[0] == "--help" || words[0] == "-h" ? 0 : 2)
    }
    let config = botConfig("status")
    switch await LocalAgent.request(request, config: config, timeout: 120) {
    case .text(let outcome)?: print(outcome)
    case .error(let reason)?:
        print("perla status: \(reason)")
        exit(1)
    default:
        print("perla status: Perla isn't running on this Mac, so there's nothing to show.")
        exit(1)
    }
    exit(0)

case "changes":
    // `perla changes [project]`: what happened in the bot's projects since it last asked.
    let words = Array(arguments.dropFirst())
    let bot = ProcessInfo.processInfo.environment["PERLA_BOT"] ?? ""
    guard !bot.isEmpty else {
        print("perla changes: this isn't a bot's terminal (PERLA_BOT isn't set).")
        exit(2)
    }
    guard words.count <= 1, words.first?.hasPrefix("-") != true else {
        print("usage: perla changes [project]\n  What happened in your projects, or in one, since you last asked: commits, work not yet committed, and files that changed.")
        exit(words.first == "--help" || words.first == "-h" ? 0 : 2)
    }
    let config = botConfig("changes")
    switch await LocalAgent.request(.botChanges(bot: bot, project: words.first), config: config, timeout: 120) {
    case .text(let outcome)?: print(outcome)
    case .error(let reason)?:
        print("perla changes: \(reason)")
        exit(1)
    default:
        print("perla changes: Perla isn't running on this Mac, so there's nothing to show.")
        exit(1)
    }
    exit(0)

case "bots":
    // The bots on this Mac, as the running agent sees them. Dates are seconds since 1970, here and below.
    guard let config = try? AgentConfig.loadOrCreate(),
          case .bots(let bots)? = await LocalAgent.request(.bots, config: config, timeout: 10)
    else { exit(1) }
    printJSON(["bots": bots], dates: .secondsSince1970)
    exit(0)

case "bot-chat":
    // A chat's last messages, oldest first: perladev-agent bot-chat <bot> [how many]
    let words = Array(arguments.dropFirst())
    guard let bot = words.first, let config = try? AgentConfig.loadOrCreate() else { exit(2) }
    let limit = words.count > 1 ? Int(words[1]) ?? 60 : 60
    switch await LocalAgent.request(.botMessages(bot: bot, before: nil, limit: limit), config: config, timeout: 10) {
    case .botMessages(let messages)?: printJSON(["messages": messages], dates: .secondsSince1970)
    case .error(let reason)?:
        printJSON(["error": reason])
        exit(1)
    default: exit(1)
    }
    exit(0)

case "bot-send", "bot-read", "bot-new":
    // From the Mac's own window: say something to a bot (the words, or piped in), mark its chat read, or make one by name.
    let words = Array(arguments.dropFirst())
    guard let first = words.first, let config = try? AgentConfig.loadOrCreate() else { exit(2) }
    let request: Request
    switch arguments.first {
    case "bot-send":
        var text = words.dropFirst().joined(separator: " ")
        if text.isEmpty, isatty(STDIN_FILENO) == 0 {
            text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        }
        request = .botSend(bot: first, text: text, voice: nil, seconds: nil)
    case "bot-read": request = .botRead(bot: first)
    default: request = .botCreate(BotDraft(name: words.joined(separator: " ")))
    }
    switch await LocalAgent.request(request, config: config, timeout: 60) {
    case .error(let reason)?:
        printJSON(["error": reason])
        exit(1)
    case .bot(let bot)?: printJSON(["bot": bot], dates: .secondsSince1970)
    case .some: printJSON(["ok": true])
    case nil: exit(1)
    }
    exit(0)

case "voices":
    // The voice providers this Mac knows and which have a key. Never the keys themselves.
    guard let config = try? AgentConfig.loadOrCreate(),
          case .voiceProviders(let providers)? = await LocalAgent.request(.voiceProviders, config: config, timeout: 10)
    else { exit(1) }
    printJSON(["providers": providers])
    exit(0)

case "voice-key":
    // perladev-agent voice-key <elevenlabs|openai|xai|custom> <API key> [where its API is] [model]   or   … <provider> off
    let words = Array(arguments.dropFirst())
    guard words.count >= 2, let config = try? AgentConfig.loadOrCreate() else {
        print("usage: perladev-agent voice-key <elevenlabs|openai|xai|custom> <API key> [API address] [model]   or   perladev-agent voice-key <provider> off")
        exit(2)
    }
    let key = words[1] == "off" ? "" : words[1]
    let request = Request.voiceProviderSet(provider: words[0], key: key, baseURL: words.count > 2 ? words[2] : nil,
                                           model: words.count > 3 ? words[3] : nil)
    switch await LocalAgent.request(request, config: config, timeout: 10) {
    case .voiceProviders(let providers)?: printJSON(["providers": providers])
    case .error(let reason)?:
        print(reason)
        exit(1)
    default:
        print("Perla isn't running on this Mac.")
        exit(1)
    }
    exit(0)

case "snapshot":
    // What the Mac app's own window shows: this Mac at a glance, as one JSON object.
    struct Snapshot: Encodable {
        var status: MacStatus?
        var devices: ConnectedDevices?
        var processes: [ProcessItem] = []
        var apps: [RunningApp] = []
        var ports: [ListeningPort] = []
    }
    var snapshot = Snapshot()
    if let config = try? AgentConfig.loadOrCreate() {
        let answers = await LocalAgent.requests([.status, .devices, .processes, .apps, .ports], config: config, timeout: 10)
        for answer in answers {
            switch answer {
            case .status(let status): snapshot.status = status
            case .devices(let devices): snapshot.devices = devices
            case .processes(let items): snapshot.processes = Array(items.prefix(8))
            // Icons are large and the window draws its own.
            case .apps(let apps): snapshot.apps = apps.map { var app = $0; app.icon = nil; return app }
            case .ports(let ports): snapshot.ports = ports
            default: break
            }
        }
    }
    printJSON(snapshot)
    exit(snapshot.status == nil ? 1 : 0)

case "live":
    // Polled every few seconds, so it asks for this one thing and gives up quickly.
    guard let config = try? AgentConfig.loadOrCreate(),
          case .devices(let devices)? = await LocalAgent.request(.devices, config: config, timeout: 2.5)
    else { exit(1) }
    printJSON(devices)
    exit(0)

case "stop-stream":
    guard let config = try? AgentConfig.loadOrCreate(),
          case .ok? = await LocalAgent.request(.stopStream, config: config, timeout: 5)
    else { exit(1) }
    printJSON(["ok": true])
    exit(0)

case "phone-settings":
    // Needs no running agent. `build` is this binary's, so comparing it with
    // the one from `live` shows whether the running agent is out of date.
    struct PhoneSettings: Encodable {
        var allowed: Bool
        var host: String
        var tailscale: Bool
        var port: UInt16
        var build: String
    }
    guard let config = try? AgentConfig.loadOrCreate() else { exit(1) }
    let status = SystemInfo.tailscaleStatus()
    printJSON(PhoneSettings(allowed: config.isPhoneAccessOn, host: status?.dnsName ?? SystemInfo.hostname,
                            tailscale: status?.connected ?? false, port: config.port, build: agentBuild))
    exit(0)

case "pair-info":
    struct PairInfo: Encodable {
        var host: String
        var port: UInt16
        var code: String
        var expires: TimeInterval
        var url: String
        var qr: [String]
    }
    guard let config = try? AgentConfig.loadOrCreate(),
          case .pairingCode(let code, let expires)? = await LocalAgent.request(.pairingCodeCreate, config: config, timeout: 5)
    else { exit(1) }
    let host = PairingBanner.host
    let url = Pairing(host: host, port: config.port, token: config.token).url.absoluteString
    guard let qr = QRCode.matrix(url) else { exit(1) }
    printJSON(PairInfo(host: host, port: config.port, code: code, expires: expires.timeIntervalSince1970, url: url, qr: qr))
    exit(0)

case "permissions":
    guard let config = try? AgentConfig.loadOrCreate(),
          case .permissions(let permissions)? = await LocalAgent.request(.permissions, config: config, timeout: 10)
    else { exit(1) }
    printJSON(["permissions": permissions])
    exit(0)

case "agents":
    // The agents the phone is offered to start, as the running agent sees them.
    guard let config = try? AgentConfig.loadOrCreate(),
          case .agentPrograms(let programs)? = await LocalAgent.request(.agentPrograms, config: config, timeout: 20)
    else { exit(1) }
    printJSON(["agents": programs])
    exit(0)

case "permission-request":
    // Stays open while a system prompt waits for an answer.
    guard let id = arguments.dropFirst().first, let config = try? AgentConfig.loadOrCreate() else { exit(2) }
    guard case .permissionGranted(let granted)? = await LocalAgent.request(.permissionRequest(id: id), config: config, timeout: 180)
    else { exit(1) }
    printJSON(["granted": granted])
    exit(0)

case "set-allowed":
    guard let word = arguments.dropFirst().first, ["on", "off"].contains(word),
          let config = try? AgentConfig.loadOrCreate()
    else { exit(2) }
    guard case .ok? = await LocalAgent.request(.setPhoneAccess(allowed: word == "on"), config: config, timeout: 5)
    else { exit(1) }
    printJSON(["allowed": word == "on"])
    exit(0)

case "unpair-all":
    guard let config = try? AgentConfig.loadOrCreate(),
          case .ok? = await LocalAgent.request(.unpairAll, config: config, timeout: 5)
    else { exit(1) }
    printJSON(["ok": true])
    exit(0)

case "apns-key":
    // The key from developer.apple.com (Keys, with Apple Push Notifications service). It's copied next to
    // the config, readable only by you; the running agent picks it up with its next push.
    let words = Array(arguments.dropFirst())
    guard let source = words.first else {
        print("usage: perladev-agent apns-key <AuthKey_KEYID.p8> [key ID] [team ID]   or   perladev-agent apns-key off")
        exit(2)
    }
    if source == "off" {
        guard let old = try? AgentConfig.loadOrCreate().apns else { exit(0) }
        try? FileManager.default.removeItem(atPath: old.path)
        do { try AgentConfig.update { $0.apns = nil } } catch { print("error: \(error)"); exit(1) }
        printJSON(["ok": true])
        exit(0)
    }
    let path = (source as NSString).expandingTildeInPath
    let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    // Apple names the file AuthKey_<key ID>.p8.
    let keyID = words.count > 1 ? words[1] : fileName.hasPrefix("AuthKey_") ? String(fileName.dropFirst(8)) : ""
    let teamID = words.count > 2 ? words[2] : ""
    guard !teamID.isEmpty else { print("Which team is it? Add your Apple team ID: perladev-agent apns-key <file.p8> <key ID> <team ID>"); exit(2) }
    guard !keyID.isEmpty else { print("Which key is it? Add its key ID: perladev-agent apns-key <file.p8> <key ID>"); exit(2) }
    guard let pem = try? String(contentsOfFile: path, encoding: .utf8) else { print("Can't read \(path)."); exit(1) }
    guard (try? APNs.Credentials(pem: pem, keyID: keyID, teamID: teamID)) != nil else {
        print("That isn't an APNs key (.p8) file.")
        exit(1)
    }
    let saved = AgentConfig.directory.appendingPathComponent("apns-\(keyID).p8")
    do {
        _ = try AgentConfig.loadOrCreate()
        try Data(pem.utf8).write(to: saved, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: saved.path)
        try AgentConfig.update { $0.apns = .init(path: saved.path, keyID: keyID, teamID: teamID) }
    } catch {
        print("error: \(error)")
        exit(1)
    }
    struct KeySaved: Encodable { var ok = true; var keyID: String; var teamID: String }
    printJSON(KeySaved(keyID: keyID, teamID: teamID))
    exit(0)

case "build":
    // This binary's own id, without asking the running agent.
    printJSON(["build": agentBuild])
    exit(0)

case "quit":
    guard let config = try? AgentConfig.loadOrCreate(),
          case .ok? = await LocalAgent.request(.quit, config: config, timeout: 5)
    else { exit(1) }
    printJSON(["ok": true])
    exit(0)

case "pair":
    do {
        let config = try AgentConfig.loadOrCreate()
        var code: String?
        if case .pairingCode(let c, _)? = await LocalAgent.request(.pairingCodeCreate, config: config, timeout: 5) { code = c }
        PairingBanner.show(config: config, code: code)
    } catch {
        print("error: \(error)")
        exit(1)
    }

case nil, "serve":
    do {
        let config = try AgentConfig.loadOrCreate()
        let agent = Agent(config: config)
        try agent.start()
        // If anything ever runs away, quit so Perla starts a fresh agent (it checks every 10 s).
        Health.watch()
        // Screen sharing on the next port (raw TCP, tuned for video).
        let screen = PerlaScreenServer(port: config.port + 1, token: { agent.access.token },
                                       isAllowed: agent.isAllowed, refusal: agent.refusal(for:))
        try screen.start()
        // Herdr's engine on the port after that, for the Herdr mode in Perla Dev.
        let core = CoreRelay(port: config.port + 2, token: { agent.access.token },
                             isAllowed: agent.isAllowed, refusal: agent.refusal(for:))
        try core.start()
        agent.presence = {
            (DispatchQueue.main.sync { MainActor.assumeIsolated { screen.viewer } }, core.linkedAddresses)
        }
        agent.stopStream = {
            DispatchQueue.main.sync { MainActor.assumeIsolated { screen.stopStreaming() } }
        }
        // Tells phones about their agents while Perla is closed, from this Mac's own view of Herdr's engine.
        let sender = PushSender()
        agent.canPush = { sender.isConfigured }
        let watch = Shell.which("hc").map {
            PushWatch(hc: $0, sender: sender, devices: agent.pushDevices, foreground: agent.foregroundPhones)
        }
        if let watch {
            watch.start()
            agent.board = { DispatchQueue.main.sync { MainActor.assumeIsolated { watch.currentBoard } } }
            agent.roster = { DispatchQueue.main.sync { MainActor.assumeIsolated { watch.currentRoster } } }
            agent.pushDevicesChanged = { DispatchQueue.main.async { MainActor.assumeIsolated { watch.devicesChanged() } } }
            watch.botsChanged = { terminals in agent.queue.async { agent.bots.terminalsChanged(terminals) } }
            watch.agentAlerted = { line, address, folder, ancestors in
                agent.queue.async { agent.bots.agentAlert(line, about: address, in: folder, startedBy: ancestors) }
            }
        } else {
            log("Herdr's engine (hc) isn't installed, so there are no agent alerts")
        }
        // A bot's message reaches phones that don't have Perla in front, as an agent's alert does.
        let pushDevices = agent.pushDevices, foregroundPhones = agent.foregroundPhones
        agent.queue.sync {
            agent.bots.push = { bot, message in
                for device in pushDevices.all {
                    guard let token = device.alertToken, !foregroundPhones.contains(device.device) else { continue }
                    let words = message.summary
                    let body = words.count > 400 ? String(words.prefix(399)) + "…" : words
                    let payload = APNs.alert(title: bot.name, body: body, thread: "bot-\(bot.id)", timeSensitive: false,
                                             info: ["mac": device.macID, "bot": bot.id])
                    let push = APNs.Push(type: .alert, deviceToken: token, environment: device.environment, payload: payload,
                                         priority: 10, expiration: Date().addingTimeInterval(24 * 3600))
                    Task.detached {
                        if case .badToken = await sender.send(push) { pushDevices.drop(token: token) }
                    }
                }
            }
        }
        // A bot ringing reaches phones that are away as a notification that opens its chat.
        agent.queue.sync {
            agent.calls.ringPush = { ring in
                for device in pushDevices.all {
                    guard let token = device.alertToken, !foregroundPhones.contains(device.device) else { continue }
                    let payload = APNs.alert(title: "\(ring.name) is calling", body: ring.text, thread: "bot-\(ring.bot)", timeSensitive: true,
                                             info: ["mac": device.macID, "bot": ring.bot])
                    let push = APNs.Push(type: .alert, deviceToken: token, environment: device.environment, payload: payload,
                                         priority: 10, expiration: Date().addingTimeInterval(60))
                    Task.detached {
                        if case .badToken = await sender.send(push) { pushDevices.drop(token: token) }
                    }
                }
            }
        }
        agent.dropListeners = { keepingLoopback in
            DispatchQueue.main.async { MainActor.assumeIsolated { screen.dropConnections(keepingLoopback: keepingLoopback) } }
            core.dropConnections(keepingLoopback: keepingLoopback)
        }
        log("Perla Dev agent \(agentVersion) — run `perladev-agent pair` to connect your iPhone")
        // Run by hand: show the pairing code right away; Enter makes a new one.
        if isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 {
            PairingBanner.show(config: config, code: agent.queue.sync { agent.newPairingCode() })
            print("Press Enter for a new code.\n")
            Thread.detachNewThread {
                while readLine() != nil {
                    PairingBanner.show(config: config, code: agent.queue.sync { agent.newPairingCode() }, qr: false)
                }
            }
        }
        // Keep the real main thread serving the main queue: the screen code is
        // MainActor-isolated, and dispatchMain() would drain .main on a worker thread.
        // A real app loop, not a bare run loop: without it the process never hears
        // about display changes, so a virtual screen has no mode. No Dock icon.
        NSApplication.shared.setActivationPolicy(.prohibited)
        withExtendedLifetime((agent, screen, core, watch)) { NSApplication.shared.run() }
    } catch {
        log("failed to start: \(error)")
        exit(1)
    }

default:
    print("usage: perladev-agent [serve|pair|hook|say]")
    exit(2)
}

/// The agent's settings, for one of a bot's own commands. A held brain's command that isn't one plain
/// `perla …` runs inside the sandbox, where they can't be read, so this is where it's told why.
func botConfig(_ verb: String) -> AgentConfig {
    if let config = try? AgentConfig.loadOrCreate() { return config }
    print(ProcessInfo.processInfo.environment["PERLA_READONLY"] == "1"
          ? "perla \(verb): this didn't get out of the sandbox your commands run in, so nothing happened. Write it as one plain command with the words in quotes, and leave out backticks, $ and anything else a shell would act on."
          : "perla \(verb): Perla's settings on this Mac can't be read, so nothing happened.")
    exit(1)
}

/// One JSON object on one line, for the Mac app to parse.
func printJSON<T: Encodable>(_ value: T, dates: JSONEncoder.DateEncodingStrategy = .deferredToDate) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = dates
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: (try? encoder.encode(value)) ?? Data("{}".utf8), as: UTF8.self))
}

enum PairingBanner {
    /// The name a phone should use to reach this Mac.
    static var host: String {
        SystemInfo.tailscaleDNSName() ?? SystemInfo.tailscaleIP() ?? SystemInfo.hostname
    }

    static func show(config: AgentConfig, code: String?, qr: Bool = true) {
        let host = self.host
        if qr {
            let pairing = Pairing(host: host, port: config.port, token: config.token)
            print(QRCode.render(pairing.url.absoluteString) ?? "")
            print("Scan with the iPhone camera, or in Perla Dev enter:\n")
        }
        print("  Mac:   \(host)")
        if let code {
            print("  Code:  \(code.prefix(3)) \(code.suffix(3))   (valid 5 minutes, one use)")
        } else {
            print("  Code:  unavailable, the agent isn't running. Start it, or scan the QR code.")
        }
        if config.port != PDProtocol.defaultPort { print("  Port:  \(config.port)") }
        print("")
        fflush(stdout)
    }
}

enum HookCommand {
    /// Forwards a Claude Code hook event to the agent and prints its answer.
    /// Any failure exits quietly so Claude falls back to its normal behavior.
    static func run() async {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let session = ProcessInfo.processInfo.environment["PERLADEV_SESSION"],
              let config = try? JSONDecoder().decode(AgentConfig.self, from: Data(contentsOf: AgentConfig.fileURL)),
              let json = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let event = json["hook_event_name"] as? String
        else { return }

        let request = Request.hook(event: event, session: session, payload: String(decoding: input, as: UTF8.self))
        if case .hookOutput(let output?)? = await LocalAgent.request(request, config: config) { print(output) }
    }
}

/// One request to the running agent over localhost, authenticated with the config token.
enum LocalAgent {
    static func request(_ request: Request, config: AgentConfig, timeout: Double = 900) async -> Response? {
        await requests([request], config: config, timeout: timeout).first
    }

    /// Several requests over one connection. Answers come back in order; a failure ends the list early.
    static func requests(_ requests: [Request], config: AgentConfig, timeout: Double = 900) async -> [Response] {
        guard let url = URL(string: "ws://127.0.0.1:\(config.port)") else { return [] }
        let task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()
        // A dropped connection doesn't always fail receive(); cancelling does.
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(timeout))
            task.cancel(with: .goingAway, reason: nil)
        }
        defer {
            watchdog.cancel()
            task.cancel(with: .normalClosure, reason: nil)
        }

        do {
            try await send(task, ClientFrame(id: 1, request: .hello(token: config.token, role: .hook, version: PDProtocol.version)))
            for (index, request) in requests.enumerated() {
                try await send(task, ClientFrame(id: index + 2, request: request))
            }
            var answers: [Int: Response] = [:]
            while answers.count < requests.count {
                guard case .string(let text) = try await task.receive(),
                      let frame = try? PDProtocol.decoder.decode(ServerFrame.self, from: Data(text.utf8)),
                      case .response(let id, let result) = frame
                else { continue }
                if id == 1, case .error = result { return [] }
                if id >= 2 { answers[id] = result }
            }
            return requests.indices.compactMap { answers[$0 + 2] }
        } catch {
            return []
        }
    }

    private static func send(_ task: URLSessionWebSocketTask, _ frame: ClientFrame) async throws {
        let data = try PDProtocol.encoder.encode(frame)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }
}

enum QRCode {
    /// The generator's modules, row by row, true for dark. Includes its own margin.
    private static func modules(_ text: String) -> [[Bool]]? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("L", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { return nil }
        let context = CIContext()
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var pixels = [UInt8](repeating: 0, count: w * h)
        context.render(image, toBitmap: &pixels, rowBytes: w, bounds: image.extent, format: .L8, colorSpace: nil)
        return (0..<h).map { y in (0..<w).map { x in pixels[y * w + x] < 128 } }
    }

    /// Equal-length rows of 0 and 1, with no quiet zone: cut to the finder patterns,
    /// which reach all four edges of the symbol.
    static func matrix(_ text: String) -> [String]? {
        guard let rows = modules(text),
              let top = rows.firstIndex(where: { $0.contains(true) }),
              let bottom = rows.lastIndex(where: { $0.contains(true) }),
              let left = rows.compactMap({ $0.firstIndex(of: true) }).min(),
              let right = rows.compactMap({ $0.lastIndex(of: true) }).max()
        else { return nil }
        return rows[top...bottom].map { row in String(row[left...right].map { $0 ? "1" : "0" }) }
    }

    /// Renders a QR code with Unicode half blocks, two modules per character row.
    static func render(_ text: String) -> String? {
        guard let rows = modules(text), let w = rows.first?.count else { return nil }
        let h = rows.count

        // Dark module = true. Add a 2-module quiet zone.
        let pad = 2
        func dark(_ x: Int, _ y: Int) -> Bool {
            let px = x - pad, py = y - pad
            guard px >= 0, py >= 0, px < w, py < h else { return false }
            return rows[py][px]
        }
        var out = ""
        for y in stride(from: 0, to: h + pad * 2, by: 2) {
            for x in 0..<(w + pad * 2) {
                // Light-on-dark terminals: print light where modules are light.
                switch (dark(x, y), dark(x, y + 1)) {
                case (false, false): out += "█"
                case (false, true): out += "▀"
                case (true, false): out += "▄"
                case (true, true): out += " "
                }
            }
            out += "\n"
        }
        return out
    }
}
