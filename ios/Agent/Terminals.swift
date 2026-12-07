import CPTY
import Foundation
import PerlaKit

/// A process on a pseudo-terminal: a login shell, herdr, or Claude Code.
final class PTYProcess {
    let pid: pid_t
    let fd: Int32
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private let writeQueue = DispatchQueue(label: "perladev.pty.write")

    init(pid: pid_t, fd: Int32) {
        self.pid = pid
        self.fd = fd
    }

    func start(on queue: DispatchQueue, onData: @escaping (Data) -> Void, onExit: @escaping () -> Void) {
        let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        read.setEventHandler { [fd] in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                onData(Data(buffer[0..<n]))
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                read.cancel()
            }
        }
        read.resume()
        readSource = read

        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exit.setEventHandler { [pid] in
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            onExit()
        }
        exit.resume()
        exitSource = exit
    }

    func write(_ data: Data) {
        writeQueue.async { [fd] in
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if n > 0 { offset += n } else if errno != EINTR && errno != EAGAIN { return }
                }
            }
        }
    }

    func resize(cols: Int, rows: Int) {
        _ = pd_resize(fd, Int32(cols), Int32(rows))
    }

    /// Hangs up the whole process group, then forces it if it lingers.
    func terminate() {
        kill(-pid, SIGHUP)
        kill(pid, SIGHUP)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [pid] in
            if kill(pid, 0) == 0 { kill(-pid, SIGKILL) }
        }
    }

    func cleanup() {
        readSource?.cancel()
        exitSource?.cancel()
        readSource = nil
        exitSource = nil
        writeQueue.async { [fd] in close(fd) }
    }
}

/// One live terminal on the Mac. It keeps running when phones detach; recent
/// output is kept so a re-attaching phone sees where things are.
final class TerminalSession {
    let id: String
    let title: String
    let kind: TerminalKind
    let cwd: String
    let startedAt = Date()
    var lastActivity = Date()
    let process: PTYProcess
    /// Attached phones, by the channel id used in binary frames.
    var viewers: [UInt32: Client] = [:]
    fileprivate var scrollback = Data()

    init(id: String, title: String, kind: TerminalKind, cwd: String, process: PTYProcess) {
        self.id = id
        self.title = title
        self.kind = kind
        self.cwd = cwd
        self.process = process
    }

    var info: TerminalInfo {
        TerminalInfo(id: id, title: title, kind: kind, cwd: cwd, startedAt: startedAt,
                     lastActivity: lastActivity, viewers: viewers.count)
    }
}

/// All terminals the agent owns. Lives on `agent.queue`.
final class TerminalManager {
    private static let scrollbackLimit = 512 * 1024

    private unowned let agent: Agent
    private var sessions: [String: TerminalSession] = [:]
    private var channels: [UInt32: TerminalSession] = [:]
    private var nextChannel: UInt32 = 1
    private var shellCounter = 0
    /// Told when a terminal exits (Claude drops its tracking).
    var onExit: ((TerminalSession) -> Void)?

    init(agent: Agent) { self.agent = agent }

    var list: [TerminalInfo] {
        sessions.values.map(\.info).sorted { $0.startedAt < $1.startedAt }
    }

    func session(_ id: String) -> TerminalSession? { sessions[id] }

    // MARK: Creating

    func create(_ kind: TerminalKind, cwd rawCwd: String?) throws -> TerminalSession {
        let cwd = try rawCwd.map(PathPolicy.resolve) ?? PathPolicy.home
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        var extraEnv: [String: String] = [:]
        let id: String, title: String, argv: [String]

        switch kind {
        case .shell:
            shellCounter += 1
            id = "shell-\(shellCounter)-\(UUID().uuidString.prefix(4).lowercased())"
            title = URL(fileURLWithPath: cwd).lastPathComponent
            argv = [shell, "-l"]

        case .herdr(let name):
            id = "herdr-\(Self.slug(name))"
            if let existing = sessions[id] { return existing }
            guard let herdr = Shell.which("herdr") else { throw AgentError("herdr is not installed") }
            title = "herdr · \(name)"
            argv = name == "default" ? [herdr] : [herdr, "--session", name]

        case .claude(let project):
            id = "claude-\(Self.slug(URL(fileURLWithPath: project).lastPathComponent))"
            if let existing = sessions[id] { return existing }
            guard let claude = Shell.which("claude") else { throw AgentError("Claude Code (claude) is not installed") }
            title = "Claude · \(URL(fileURLWithPath: project).lastPathComponent)"
            // Drop back to a shell when claude exits so the terminal stays useful.
            let inner = "\(Shell.quote(claude)) --settings \(Shell.quote(AgentConfig.claudeSettingsURL.path)); exec \(Shell.quote(shell)) -l"
            argv = [shell, "-lc", inner]
            extraEnv["PERLADEV_SESSION"] = id
        }

        var env = Shell.environment
        env["SHELL"] = shell
        env["TERM_PROGRAM"] = "PerlaDev"
        for key in env.keys where key.hasPrefix("HERDR_") { env.removeValue(forKey: key) }
        env.merge(extraEnv) { $1 }

        var pid: pid_t = 0
        let fd = withCStrings(argv) { argvPtr in
            withCStrings(env.map { "\($0.key)=\($0.value)" }) { envPtr in
                pd_spawn(argv[0], argvPtr, envPtr, cwd, 100, 30, &pid)
            }
        }
        guard fd >= 0 else { throw AgentError("Could not open a terminal: \(String(cString: strerror(errno)))") }
        // Keep the master out of processes we spawn later.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        let session = TerminalSession(id: id, title: title, kind: kind, cwd: cwd, process: PTYProcess(pid: pid, fd: fd))
        sessions[id] = session
        session.process.start(on: agent.queue, onData: { [weak self, weak session] data in
            guard let session else { return }
            self?.output(data, from: session)
        }, onExit: { [weak self, weak session] in
            guard let session else { return }
            self?.exited(session)
        })
        log("started terminal \(id): \(argv.joined(separator: " "))")
        agent.broadcast(.terminalsChanged(list))
        return session
    }

    private static func slug(_ name: String) -> String {
        let cleaned = String(name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
        return cleaned.isEmpty ? "x" : cleaned
    }

    // MARK: Attaching

    func attach(_ id: String, cols: Int, rows: Int, for client: Client) throws -> UInt32 {
        guard let session = sessions[id] else { throw AgentError("That terminal has already exited") }
        let channel = nextChannel
        nextChannel += 1
        session.viewers[channel] = client
        channels[channel] = session
        client.terminals.insert(channel)

        // Replay recent output, then nudge the size so full-screen apps redraw.
        if !session.scrollback.isEmpty {
            client.sendTerminal(id: channel, bytes: session.scrollback)
        }
        let c = max(cols, 10), r = max(rows, 4)
        session.process.resize(cols: c, rows: r - 1)
        session.process.resize(cols: c, rows: r)
        agent.broadcast(.terminalsChanged(list))
        return channel
    }

    func write(_ data: Data, to channel: UInt32) {
        guard let session = channels[channel] else { return }
        session.process.write(data)
    }

    func resize(_ channel: UInt32, cols: Int, rows: Int) {
        channels[channel]?.process.resize(cols: max(cols, 10), rows: max(rows, 4))
    }

    func detach(_ channel: UInt32) {
        guard let session = channels.removeValue(forKey: channel) else { return }
        session.viewers.removeValue(forKey: channel)?.terminals.remove(channel)
        agent.broadcast(.terminalsChanged(list))
    }

    func kill(_ id: String) {
        sessions[id]?.process.terminate()
    }

    // MARK: Typing into a terminal (Claude chat)

    /// Types text as a bracketed paste so newlines don't submit early, then Enter.
    func paste(_ text: String, into id: String, submit: Bool) throws {
        guard let session = sessions[id] else { throw AgentError("That terminal has already exited") }
        session.process.write(Data("\u{1b}[200~\(text)\u{1b}[201~".utf8))
        if submit {
            agent.queue.asyncAfter(deadline: .now() + 0.15) { session.process.write(Data("\r".utf8)) }
        }
    }

    func sendKey(_ bytes: String, to id: String) throws {
        guard let session = sessions[id] else { throw AgentError("That terminal has already exited") }
        session.process.write(Data(bytes.utf8))
    }

    // MARK: Process events

    private func output(_ data: Data, from session: TerminalSession) {
        session.lastActivity = Date()
        session.scrollback.append(data)
        if session.scrollback.count > Self.scrollbackLimit {
            session.scrollback = Data(session.scrollback.suffix(Self.scrollbackLimit / 2))
        }
        for (channel, client) in session.viewers { client.sendTerminal(id: channel, bytes: data) }
    }

    private func exited(_ session: TerminalSession) {
        session.process.cleanup()
        sessions.removeValue(forKey: session.id)
        for (channel, client) in session.viewers {
            channels.removeValue(forKey: channel)
            client.terminals.remove(channel)
            client.send(.event(.terminalExited(id: channel)))
        }
        session.viewers.removeAll()
        log("terminal \(session.id) exited")
        onExit?(session)
        agent.broadcast(.terminalsChanged(list))
    }
}

/// Builds a NULL-terminated C string array for execve.
private func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
    var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) } + [nil]
    defer { pointers.forEach { free($0) } }
    return body(&pointers)
}

enum Herdr {
    static func sessions() throws -> [HerdrSession] {
        guard Shell.which("herdr") != nil else { return [] }
        let out = try Shell.check("herdr", ["session", "list", "--json"])
        struct List: Decodable {
            struct Item: Decodable {
                var name: String
                var running: Bool
                var `default`: Bool?
                var session_dir: String?
            }
            var sessions: [Item]
        }
        let list = try JSONDecoder().decode(List.self, from: Data(out.utf8))
        return list.sessions.map {
            HerdrSession(name: $0.name, running: $0.running, isDefault: $0.default ?? false, directory: $0.session_dir ?? "")
        }
    }
}
