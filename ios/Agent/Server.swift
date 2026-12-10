import Foundation
import Network
import PerlaKit

/// One connected WebSocket peer (the phone, or a short-lived hook process).
final class Client {
    let connection: NWConnection
    var role: ClientRole?
    var terminals = Set<UInt32>()
    var watching = Set<String>()
    /// The phone's own id, once it says (`appState`).
    var device: String?
    /// Perla is open in front on that phone.
    var foreground = false

    init(connection: NWConnection) { self.connection = connection }

    var isPhone: Bool { role == .phone }
    var address: String? { peerAddress(connection.endpoint) }
    var isLoopback: Bool { address.map(PeerAddress.isLoopback) ?? false }

    func send(_ frame: ServerFrame) {
        guard let data = try? PDProtocol.encoder.encode(frame) else { return }
        send(data, opcode: .text)
    }

    func sendTerminal(id: UInt32, bytes: Data) {
        send(TerminalFrame.encode(id: id, bytes: bytes), opcode: .binary)
    }

    private func send(_ data: Data, opcode: NWProtocolWebSocket.Opcode) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}

/// The agent: a WebSocket server plus the services behind it. All mutable state
/// is confined to `queue`; slow stateless work (git, files) runs on a global
/// queue and hops back to reply.
final class Agent {
    let config: AgentConfig
    let queue = DispatchQueue(label: "perladev.agent")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    /// The screen's viewer and the addresses of Herdr connections. Blocks on other queues.
    var presence: () -> (viewer: (address: String, since: TimeInterval)?, herdrLinks: [String]) = { (nil, []) }
    /// Ends the screen stream. Blocks on the main queue.
    var stopStream: () -> Void = {}
    /// Tells the screen and Herdr listeners to drop connections.
    var dropListeners: (_ keepingLoopback: Bool) -> Void = { _ in }
    private let names = PeerNames()
    /// Where to push to each paired phone, and which ones have Perla open right now.
    let pushDevices = PushDevices()
    let foregroundPhones = ForegroundPhones()
    /// This Mac's agents at a glance, nil without Herdr's engine. Blocks on the main queue.
    var board: () -> AgentBoard? = { nil }
    /// The same with more of the agents listed.
    var roster: () -> AgentBoard? = { nil }
    /// A phone changed where to push. Called on the agent queue.
    var pushDevicesChanged: () -> Void = {}
    /// This Mac has an APNs key, so pushes can go out.
    var canPush: () -> Bool = { false }

    private(set) lazy var terminals = TerminalManager(agent: self)
    private(set) lazy var claude = ClaudeManager(agent: self)
    private(set) lazy var bots = BotManager(agent: self)
    private(set) lazy var calls = CallManager(agent: self)

    /// The token and phone-access switch as they are now. Every listener's queue reads these.
    let access: AgentAccess

    init(config: AgentConfig) {
        self.config = config
        access = AgentAccess(token: config.token, phonesAllowed: config.isPhoneAccessOn)
    }

    var phones: [Client] { clients.values.filter(\.isPhone) }

    func broadcast(_ event: Event) {
        for phone in phones { phone.send(.event(event)) }
    }

    // MARK: Listening

    func start() throws {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 32 * 1024 * 1024
        // A phone that vanishes without saying goodbye is gone within about 80 s.
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 6
        let params = NWParameters(tls: nil, tcp: tcp)
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: config.port)!)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: log("listening on port \(self.config.port)")
            case .failed(let error):
                log("listener failed: \(error)")
                exit(1)
            default: break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
        names.refresh()
        claude.start()
        bots.start()
        terminals.onExit = { [weak self] session in self?.claude.terminalExited(session.id) }
    }

    private func accept(_ connection: NWConnection) {
        guard isAllowed(connection.endpoint) else {
            log("rejected connection from \(connection.endpoint)")
            connection.cancel()
            return
        }
        let client = Client(connection: connection)
        clients[ObjectIdentifier(client)] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
            switch state {
            case .failed, .cancelled: self.disconnect(client)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(client)
        // Refused peers get their answer on hello; one that never says hello doesn't stay.
        if refusal(for: connection.endpoint) != nil {
            queue.asyncAfter(deadline: .now() + 10) { [weak client] in
                if let client, client.role == nil { client.connection.cancel() }
            }
        }
    }

    /// Why a peer may not pair right now, or nil if it may. Loopback never is
    /// refused, so the Mac's own commands keep working with phone access off.
    func refusal(for endpoint: NWEndpoint) -> String? {
        if access.phonesAllowed || peerAddress(endpoint).map(PeerAddress.isLoopback) == true { return nil }
        return PDProtocol.phoneAccessOffMessage
    }

    /// Tailscale (100.64.0.0/10, fd7a:115c:a1e0::/48) and loopback only, unless allowLAN.
    func isAllowed(_ endpoint: NWEndpoint) -> Bool {
        if config.allowLAN { return true }
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let addr):
            let b = [UInt8](addr.rawValue)
            return b[0] == 127 || (b[0] == 100 && (b[1] & 0xC0) == 64)
        case .ipv6(let addr):
            if addr == .loopback { return true }
            if let v4 = addr.asIPv4 { return isAllowed(.hostPort(host: .ipv4(v4), port: 0)) }
            let b = [UInt8](addr.rawValue)
            return b.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
        default:
            return false
        }
    }

    private func receive(_ client: Client) {
        client.connection.receiveMessage { [weak self, weak client] data, context, _, error in
            guard let self, let client else { return }
            if error != nil {
                client.connection.cancel()
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text?:
                if let data { self.handleText(data, from: client) }
            case .binary?:
                if let data, client.role != nil, let frame = TerminalFrame.decode(data) {
                    // A call's sound has a channel of its own; the rest is typing into terminals.
                    if frame.id == CallAudio.channel {
                        self.calls.audio(from: client, frame.payload)
                    } else if client.terminals.contains(frame.id) {
                        self.terminals.write(frame.payload, to: frame.id)
                    }
                }
            case .close?:
                client.connection.cancel()
                return
            default:
                break
            }
            self.receive(client)
        }
    }

    private func disconnect(_ client: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        for channel in client.terminals { terminals.detach(channel) }
        claude.clientDisconnected(client)
        calls.end(client)
        if client.foreground { updateForegroundPhones() }
    }

    // MARK: Requests

    private func handleText(_ data: Data, from client: Client) {
        guard let frame = try? PDProtocol.decoder.decode(ClientFrame.self, from: data) else {
            log("undecodable frame")
            return
        }
        let reply: (Response) -> Void = { [weak client] response in
            client?.send(.response(id: frame.id, result: response))
        }

        if let refused = refusal(for: client.connection.endpoint) {
            reply(.error(refused))
            queue.asyncAfter(deadline: .now() + 0.2) { client.connection.cancel() }
            return
        }

        if case .pairWithCode(let code) = frame.request {
            if let token = redeem(code) {
                reply(.token(token))
            } else {
                // Slow down guessing; each code also dies after a few misses.
                queue.asyncAfter(deadline: .now() + 1) {
                    reply(.error("Wrong or expired code. Run `perladev-agent pair` for a new one."))
                    self.queue.asyncAfter(deadline: .now() + 0.3) { client.connection.cancel() }
                }
            }
            return
        }

        if case .hello(let token, let role, _) = frame.request {
            guard token == access.token else {
                reply(.error(PDProtocol.notPairedMessage))
                queue.asyncAfter(deadline: .now() + 0.2) { client.connection.cancel() }
                return
            }
            client.role = role
            reply(.hello(HelloInfo(hostname: SystemInfo.hostname, home: PathPolicy.home, agentVersion: agentVersion,
                                   machineID: SystemInfo.machineID)))
            if role == .phone {
                client.send(.event(.approvals(claude.pendingApprovals)))
                // A bot that's ringing rings on a phone that just arrived, too.
                for ring in calls.ringing { client.send(.event(.ring(ring))) }
            }
            return
        }
        guard client.role != nil else {
            reply(.error("Not paired"))
            client.connection.cancel()
            return
        }
        handle(frame.request, client: client, reply: reply)
    }

    // MARK: Pairing codes (on queue)

    private var pairingCode: (code: String, expires: Date, misses: Int)?

    private func redeem(_ code: String) -> String? {
        guard let current = pairingCode, current.expires > Date() else {
            pairingCode = nil
            return nil
        }
        let digits = code.filter(\.isNumber)
        if digits == current.code {
            pairingCode = nil
            log("paired a device with a code")
            return access.token
        }
        pairingCode?.misses += 1
        if current.misses + 1 >= 5 { pairingCode = nil }
        return nil
    }

    /// Replaces any previous code. Valid 5 minutes, one use, 5 tries.
    func newPairingCode() -> String {
        let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        pairingCode = (code, Date().addingTimeInterval(300), 0)
        return code
    }

    private func handle(_ request: Request, client: Client, reply: @escaping (Response) -> Void) {
        switch request {
        case .hello, .pairWithCode:
            break
        case .pairingCodeCreate:
            let code = newPairingCode()
            reply(.pairingCode(code: code, expires: pairingCode?.expires ?? Date()))

        case .devices:
            // The phone list must be read here; the rest waits on other queues.
            let phones = self.phones.compactMap(\.address)
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let devices = connectedDevices(phones: phones)
                queue.async { reply(.devices(devices)) }
            }
        case .stopStream:
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                stopStream()
                queue.async { reply(.ok) }
            }
        case .permissionRequest(let id):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let response = result { .permissionGranted(try Permissions.request(id)) }
                queue.async { reply(response) }
            }
        case .setPhoneAccess(let allowed):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            reply(result {
                try setPhoneAccess(allowed)
                return .ok
            })
        case .unpairAll:
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            reply(result {
                try unpairAll()
                return .ok
            })

        case .quit:
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            log("quitting on request")
            reply(.ok)
            // Long enough for the answer to reach the command that asked.
            queue.asyncAfter(deadline: .now() + 0.3) { exit(0) }

        // Stateful: handled on the agent queue.
        case .terminals:
            reply(.terminals(terminals.list))
        case .terminalCreate(let kind, let cwd):
            reply(result { .terminalInfo(try terminals.create(kind, cwd: cwd).info) })
        case .terminalAttach(let id, let cols, let rows):
            reply(result { .terminal(id: try terminals.attach(id, cols: cols, rows: rows, for: client)) })
        case .terminalResize(let channel, let cols, let rows):
            if client.terminals.contains(channel) { terminals.resize(channel, cols: cols, rows: rows) }
            reply(.ok)
        case .terminalDetach(let channel):
            if client.terminals.contains(channel) { terminals.detach(channel) }
            reply(.ok)
        case .terminalKill(let id):
            terminals.kill(id)
            reply(.ok)
        case .claudeStart(let project):
            reply(result { .claudeSession(try claude.start(project: project)) })
        case .claudeSessions:
            reply(.claudeSessions(claude.sessions()))
        case .claudeSend(let session, let text):
            reply(result {
                try terminals.paste(text, into: session, submit: true)
                return .ok
            })
        case .claudeInterrupt(let session):
            reply(result {
                try terminals.sendKey("\u{1b}", to: session)
                return .ok
            })
        case .claudeWatch(let session):
            reply(result { .claudeTranscript(try claude.watch(session, client: client)) })
        case .claudeUnwatch(let session):
            client.watching.remove(session)
            reply(.ok)
        case .approvalResolve(let id, let decision):
            claude.resolve(id, decision: decision)
            reply(.ok)
        case .hook(let event, let session, let payload):
            claude.handleHook(event: event, session: session, payload: payload, client: client, reply: reply)

        case .portForward(let port):
            reply(result { try forward(port, for: client) })
        case .run(let command, let cwd, let title, let notify):
            reply(result { .terminalInfo(try run(command, cwd: cwd, title: title, notify: notify)) })
        case .pushRegister(let registration):
            pushDevices.register(registration)
            pushDevicesChanged()
            reply(.text(canPush() ? "on" : "off"))
        case .pushUnregister(let device):
            pushDevices.remove(device: device)
            reply(.ok)
        case .appState(let device, let foreground):
            client.device = device
            client.foreground = foreground
            updateForegroundPhones()
            reply(.ok)
        case .agentBoard, .agentRoster:
            let full = if case .agentRoster = request { true } else { false }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let response: Response = (full ? roster() : board()).map { .agentBoard($0) } ?? .error("Herdr's engine isn't running on this Mac.")
                queue.async { reply(response) }
            }
        case .notify(let title, let body):
            broadcast(.notification(title: title, body: body))
            reply(.ok)

        case .bots:
            reply(.bots(bots.list()))
        case .botCreate(let draft):
            reply(result { .bot(try bots.create(draft)) })
        case .botUpdate(let id, let draft):
            reply(result { .bot(try bots.update(id, draft)) })
        case .botDelete(let id):
            reply(result {
                try bots.delete(id)
                return .ok
            })
        case .botMessages(let id, let before, let limit):
            reply(result { .botMessages(try bots.messages(id, before: before, limit: limit)) })
        case .botSend(let id, let text, let voice, let seconds):
            guard let voice, Voice.canTranscribe else {
                return reply(result { .botMessage(try bots.send(id, text: text, voice: voice, seconds: seconds)) })
            }
            // A voice note is written down by your voice provider, which hears any language. The
            // words the phone made out stand in when the provider can't.
            Task {
                let heard = (try? await Voice.transcribe(voice)) ?? ""
                queue.async { [self] in
                    reply(result { .botMessage(try bots.send(id, text: heard.isEmpty ? text : heard, voice: voice, seconds: seconds)) })
                }
            }
        case .botVoice(let id, let message):
            do {
                switch try bots.sound(id, message: message) {
                case .ready(let name, let data):
                    reply(.fileData(name: name, data: data))
                case .toSay(let text, let voice, let keep):
                    // Said once by the provider, then kept beside the chat.
                    answer(reply) {
                        let audio = try await Voice.speak(text, in: voice)
                        try? audio.write(to: keep)
                        return .fileData(name: keep.lastPathComponent, data: audio)
                    }
                }
            } catch {
                reply(.error(String(describing: error)))
            }
        case .botSetVoice(let id, let voice):
            reply(result { .bot(try bots.setVoice(id, voice)) })
        case .voiceProviders:
            reply(.voiceProviders(Voice.providers()))
        case .voiceProviderSet(let provider, let key, let baseURL, let model):
            reply(result {
                try Voice.set(provider, key: key, baseURL: baseURL, model: model)
                return .voiceProviders(Voice.providers())
            })
        case .voices(let provider):
            answer(reply) { .voices(try await Voice.voices(provider)) }
        case .voiceModels(let provider):
            answer(reply) { .voices(try await Voice.models(provider)) }
        case .callStart(let bot):
            reply(result {
                try calls.start(bot, for: client)
                return .ok
            })
        case .callEnd:
            calls.end(client)
            reply(.ok)
        case .voiceSample(let voice, let text):
            answer(reply) { .fileData(name: "sample.mp3", data: try await Voice.speak(text, in: voice)) }
        case .botRead(let id):
            bots.read(id)
            reply(.ok)
        case .botControl(let id, let action):
            reply(result {
                try bots.control(id, action)
                return .ok
            })
        case .botRing(let id, let text):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            reply(result { .text(try calls.ring(id, about: text)) })
        case .ringAnswer(let id, let accept):
            reply(result {
                try calls.answer(id, accept: accept, on: client)
                return .ok
            })
        case .botSay(let id, let text, let call, let voice, let image):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            reply(result {
                try bots.say(id, text: text, forCall: call == true, asVoice: voice == true, image: image)
                return .ok
            })
        case .botAsk(let id, let text, let choices):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            reply(result {
                try bots.ask(id, text: text, choices: choices)
                return .ok
            })
        case .botWake(let id, let words, let check, let folder):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            reply(result { .text(try bots.wake(id, words: words, check: check, folder: folder)) })
        case .botRun(let id, let command, let why, _):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            bots.run(id, command: command, why: why, reply: reply)
        case .botAnswer(let id, let message, let choice):
            reply(result { .botMessage(try bots.answer(id, message: message, choice: choice)) })
        case .botImage(let id, let message):
            reply(result {
                let picture = try bots.image(id, message: message)
                return .fileData(name: picture.name, data: picture.data)
            })
        case .botWakes(let id):
            reply(result { .botWakes(try bots.wakeList(id)) })
        case .botWakeRemove(let id, let wake):
            reply(result { .botWakes(try bots.removeWake(id, wake)) })
        case .botLearn(let id, let project):
            reply(result {
                try bots.learn(id, project: project)
                return .ok
            })
        case .botStatus(let id):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            bots.status(id, reply: reply)
        case .botStatusSet(let id, let project, let command):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            reply(result { .text(try bots.statusSet(id, project: project, command: command)) })
        case .botChanges(let id, let project):
            guard client.isLoopback else { return reply(.error("Only this Mac can do that")) }
            bots.changes(id, project: project, reply: reply)
        case .windows:
            Task {
                let response: Response
                do {
                    response = .windows(try await Windows.list())
                } catch {
                    response = .error((error as? AgentError)?.description ?? error.localizedDescription)
                }
                queue.async { reply(response) }
            }

        // Stateless or slow: off the agent queue.
        default:
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let response = result { try handleStateless(request) }
                queue.async { reply(response) }
            }
        }
    }

    private func handleStateless(_ request: Request) throws -> Response {
        switch request {
        case .sessionHistory(let provider, let pid, let hint, let cursor, let older):
            return .sessionHistory(try SessionHistory.page(provider: provider, pid: pid, hint: hint, cursor: cursor, older: older))
        case .sessionList(let folder, let limit):
            return .pastSessions(SessionList.recent(folder: folder, limit: max(1, min(limit, 60))))
        case .status: return .status(SystemInfo.status())
        case .permissions: return .permissions(Permissions.current())
        case .permissionSettings(let id):
            try Permissions.openSettings(id)
            return .ok
        case .macAction(let action):
            try SystemInfo.perform(action)
            return .status(SystemInfo.status())
        case .projects: return .projects(Projects.scan(roots: config.projectRoots))
        case .herdrSessions: return .herdrSessions(try Herdr.sessions())
        case .gitStatus(let repo): return .gitStatus(try Git.status(repo))
        case .gitDiff(let repo, let path, let staged, let untracked):
            return .text(try Git.diff(repo, path: path, staged: staged, untracked: untracked))
        case .gitLog(let repo, let limit): return .gitLog(try Git.log(repo, limit: limit))
        case .gitBranches(let repo): return .gitBranches(try Git.branches(repo))
        case .gitStage(let repo, let paths): return .text(try Git.stage(repo, paths))
        case .gitUnstage(let repo, let paths): return .text(try Git.unstage(repo, paths))
        case .gitDiscard(let repo, let paths): return .text(try Git.discard(repo, paths))
        case .gitCommit(let repo, let message): return .text(try Git.commit(repo, message: message))
        case .gitCheckout(let repo, let branch): return .text(try Git.checkout(repo, branch: branch))
        case .gitPush(let repo): return .text(try Git.push(repo))
        case .gitPull(let repo): return .text(try Git.pull(repo))
        case .setVolume(let volume):
            try Sound.setVolume(volume)
            return .status(SystemInfo.status())
        case .macDetails: return .macDetails(Details.current())
        case .apps: return .apps(Apps.running())
        case .installedApps: return .installedApps(Apps.installed())
        case .appAction(let pid, let action):
            try Apps.perform(action, pid: pid)
            return .ok
        case .appLaunch(let path):
            try Apps.launch(path)
            return .ok
        case .processes: return .processes(try Processes.top())
        case .processFolders(let pids): return .processFolders(Processes.folders(pids))
        case .processKill(let pid, let force):
            try Processes.kill(pid, force: force)
            return .ok
        case .clipboardGet: return .clipboard(MacClipboard.get())
        case .clipboardSet(let clipboard):
            MacClipboard.set(clipboard)
            return .ok
        case .fileUpload(let name, let data, let folder): return .text(try Transfer.save(name: name, data: data, folder: folder))
        case .fileDownload(let path):
            let (name, data) = try Transfer.load(path)
            return .fileData(name: name, data: data)
        case .shortcuts: return .shortcuts(try MacShortcuts.list())
        case .shortcutRun(let name): return .text(try MacShortcuts.run(name))
        case .ports:
            return .ports(try Ports.listening(excluding: [Int(config.port), Int(config.port) + 1]))
        case .xcodeInfo(let project): return .xcodeInfo(try Xcode.info(project))
        case .agentPrograms: return .agentPrograms(AgentPrograms.list())
        case .fileList(let path): return .files(try Files.list(path))
        case .fileRead(let path): return .file(try Files.read(path))
        case .fileWrite(let path, let content):
            try Files.write(path, content: content)
            return .ok
        default:
            throw AgentError("Unsupported request")
        }
    }

    // MARK: Who is connected, and who may be

    private func connectedDevices(phones: [String]) -> ConnectedDevices {
        let (viewer, links) = presence()
        return ConnectedDevices(
            viewer: viewer.map {
                let device = names.device($0.address)
                return ScreenViewer(name: device.name, address: device.address, since: $0.since)
            },
            phones: devices(phones), herdrLinks: devices(links), build: agentBuild)
    }

    /// One entry per device, however many connections it has open.
    private func devices(_ addresses: [String]) -> [ConnectedDevice] {
        Set(addresses.map(names.device)).sorted { ($0.name, $0.address) < ($1.name, $1.address) }
    }

    /// On queue. A phone that drops off is no longer in front.
    private func updateForegroundPhones() {
        foregroundPhones.set(Set(clients.values.filter { $0.isPhone && $0.foreground }.compactMap(\.device)))
    }

    /// On queue. Saves first, so a failure changes nothing.
    private func setPhoneAccess(_ allowed: Bool) throws {
        try AgentConfig.update { $0.phoneAccess = allowed }
        access.phonesAllowed = allowed
        log("phone access \(allowed ? "on" : "off")")
        if !allowed { dropConnections(keepingLoopback: true) }
    }

    /// On queue. Old tokens stop working on all three ports as of this call.
    private func unpairAll() throws {
        let token = AgentConfig.randomToken()
        try AgentConfig.update { $0.token = token }
        access.token = token
        pairingCode = nil
        pushDevices.removeAll()
        log("replaced the pairing token")
        dropConnections(keepingLoopback: false)
    }

    /// `keepingLoopback` false still spares this Mac's own short-lived commands,
    /// including the one asking; they read the new token from the file next time.
    private func dropConnections(keepingLoopback: Bool) {
        for client in clients.values {
            let keep = client.isLoopback && (keepingLoopback || client.role == .hook)
            if !keep { client.connection.cancel() }
        }
        // A forwarded port has no token of its own, only the phone's address.
        for forwarder in forwarders.values { forwarder.stop() }
        forwarders.removeAll()
        dropListeners(keepingLoopback)
    }

    // MARK: Port forwarding and commands (on queue)

    private var forwarders: [Int: PortForwarder] = [:]

    /// Reuses one forwarder per target port; the newest phone to ask may use it.
    private func forward(_ target: Int, for client: Client) throws -> Response {
        guard (1...65535).contains(target), target != Int(config.port) else { throw AgentError("Not a forwardable port") }
        guard case .hostPort(let host, _) = client.connection.endpoint else { throw AgentError("Unknown phone address") }
        let forwarder: PortForwarder
        if let existing = forwarders[target] {
            existing.allow(host)
            forwarder = existing
        } else {
            forwarder = try PortForwarder(target: target, allowedHost: host)
            try forwarder.start()
            forwarders[target] = forwarder
        }
        let me = SystemInfo.tailscaleIP() ?? SystemInfo.hostname
        return .forward(host: me, port: forwarder.port)
    }

    /// A shell in `cwd` that runs `command`; with `notify`, phones hear when it ends.
    private func run(_ command: String, cwd: String?, title: String?, notify: Bool) throws -> TerminalInfo {
        let session = try terminals.create(.shell, cwd: cwd)
        var line = command
        if notify, let agentPath = Bundle.main.executablePath {
            let name = title ?? command
            line += "; \(shellQuoted(agentPath)) notify --status $? --title \(shellQuoted(name))"
        }
        // Give the login shell a moment to print its prompt.
        queue.asyncAfter(deadline: .now() + 0.6) { session.process.write(Data((line + "\r").utf8)) }
        return session.info
    }

    /// Answers with work that waits on the network, off the agent queue.
    private func answer(_ reply: @escaping (Response) -> Void, _ work: @escaping () async throws -> Response) {
        Task {
            let response: Response
            do { response = try await work() } catch { response = .error(String(describing: error)) }
            queue.async { reply(response) }
        }
    }

    private func result(_ body: () throws -> Response) -> Response {
        do { return try body() } catch { return .error(String(describing: error)) }
    }
}

/// The token and phone-access switch, which change while the agent runs.
final class AgentAccess: @unchecked Sendable {
    private let lock = NSLock()
    private var currentToken: String
    private var currentPhonesAllowed: Bool

    init(token: String, phonesAllowed: Bool) {
        currentToken = token
        currentPhonesAllowed = phonesAllowed
    }

    var token: String {
        get { lock.withLock { currentToken } }
        set { lock.withLock { currentToken = newValue } }
    }

    var phonesAllowed: Bool {
        get { lock.withLock { currentPhonesAllowed } }
        set { lock.withLock { currentPhonesAllowed = newValue } }
    }
}

/// A peer's address, tidied up; nil when it isn't an IP endpoint.
func peerAddress(_ endpoint: NWEndpoint) -> String? {
    guard case .hostPort(let host, _) = endpoint else { return nil }
    return PeerAddress.normalized("\(host)")
}

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("[\(stamp)] \(message)\n".utf8))
}
