import AppKit
import Network
import PerlaKit

// Control of the Mac from the phone: apps, processes, clipboard, files,
// sound and power, Shortcuts, dev-server ports. Stateless work runs off the
// agent queue; AppKit calls hop to the main thread.

enum Apps {
    static func running() -> [RunningApp] {
        DispatchQueue.main.sync {
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
                .map { app in
                    RunningApp(pid: app.processIdentifier, name: app.localizedName ?? "App",
                               bundleID: app.bundleIdentifier, isActive: app.isActive, isHidden: app.isHidden,
                               icon: app.icon.flatMap { Windows.png($0, side: 64) })
                }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    static func installed() -> [InstalledApp] {
        let roots = ["/Applications", "/Applications/Utilities", "/System/Applications",
                     "/System/Applications/Utilities", PathPolicy.home + "/Applications"]
        var seen = Set<String>()
        var apps: [InstalledApp] = []
        for root in roots {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] where name.hasSuffix(".app") {
                let title = String(name.dropLast(4))
                guard seen.insert(title).inserted else { continue }
                apps.append(InstalledApp(name: title, path: root + "/" + name))
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func perform(_ action: AppAction, pid: Int32) throws {
        try DispatchQueue.main.sync {
            guard let app = NSRunningApplication(processIdentifier: pid) else { throw AgentError("That app isn't running") }
            switch action {
            case .activate:
                app.unhide()
                app.activate()
            case .hide: app.hide()
            case .quit: app.terminate()
            case .forceQuit: app.forceTerminate()
            }
        }
    }

    static func launch(_ path: String) throws {
        guard path.hasSuffix(".app"), FileManager.default.fileExists(atPath: path) else {
            throw AgentError("Not an app: \(path)")
        }
        let result = try Shell.run("/usr/bin/open", ["-a", path])
        if !result.ok { throw AgentError(result.combined) }
    }
}

enum Processes {
    /// Each process's current folder, read the way the Herdr window reads its shells'.
    /// Only this user's processes can be read; others are left out.
    static func folders(_ pids: [Int32]) -> [String: String] {
        var found: [String: String] = [:]
        for pid in Set(pids.prefix(256)) where pid > 0 {
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if !path.isEmpty { found[String(pid)] = path }
        }
        return found
    }

    /// This user's processes, busiest first.
    static func top(limit: Int = 60) throws -> [ProcessItem] {
        let result = try Shell.run("/bin/ps", ["-U", String(getuid()), "-co", "pid=,pcpu=,rss=,comm=", "-r"])
        return result.stdout.split(separator: "\n").prefix(limit).compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), let cpu = Double(parts[1]), let rss = UInt64(parts[2]),
                  pid != getpid() else { return nil }
            return ProcessItem(pid: pid, name: String(parts[3]), cpu: cpu, memory: rss * 1024)
        }
    }

    static func kill(_ pid: Int32, force: Bool) throws {
        guard pid > 1, pid != getpid() else { throw AgentError("Not allowed") }
        if Darwin.kill(pid, force ? SIGKILL : SIGTERM) != 0 {
            throw AgentError("Couldn't end process \(pid): \(String(cString: strerror(errno)))")
        }
    }
}

enum MacClipboard {
    static func get() -> Clipboard {
        DispatchQueue.main.sync {
            let board = NSPasteboard.general
            var image: Data?
            if let data = board.data(forType: .png) {
                image = data
            } else if let tiff = board.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) {
                image = rep.representation(using: .png, properties: [:])
            }
            if let data = image, data.count > 12_000_000 { image = nil }
            return Clipboard(text: board.string(forType: .string), image: image)
        }
    }

    static func set(_ clipboard: Clipboard) {
        DispatchQueue.main.sync {
            let board = NSPasteboard.general
            board.clearContents()
            if let image = clipboard.image { board.setData(image, forType: .png) }
            if let text = clipboard.text { board.setString(text, forType: .string) }
        }
    }
}

enum Transfer {
    static func save(name: String, data: Data, folder: String?) throws -> String {
        let directory = try folder.map(PathPolicy.resolve) ?? PathPolicy.home + "/Desktop"
        let clean = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let base = (clean.isEmpty ? "From iPhone" : clean as NSString).deletingPathExtension
        let ext = (clean as NSString).pathExtension
        var path = directory + "/" + (clean.isEmpty ? "From iPhone" : clean)
        var n = 2
        while FileManager.default.fileExists(atPath: path) {
            path = directory + "/" + base + " \(n)" + (ext.isEmpty ? "" : "." + ext)
            n += 1
        }
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    static func load(_ raw: String) throws -> (String, Data) {
        let path = try PathPolicy.resolve(raw)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        guard size <= 25_000_000 else { throw AgentError("That file is over 25 MB") }
        return (URL(fileURLWithPath: path).lastPathComponent, try Data(contentsOf: URL(fileURLWithPath: path)))
    }
}

enum Sound {
    static func state() -> (volume: Int, muted: Bool)? {
        guard let result = try? Shell.run("/usr/bin/osascript", ["-e", "set s to get volume settings",
                                                                 "-e", "(output volume of s as text) & \",\" & (output muted of s as text)"]),
              result.ok else { return nil }
        let parts = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
        guard parts.count == 2, let volume = Int(parts[0]) else { return nil }
        return (volume, parts[1] == "true")
    }

    static func setVolume(_ volume: Int) throws {
        let result = try Shell.run("/usr/bin/osascript", ["-e", "set volume output volume \(min(max(volume, 0), 100)) without output muted"])
        if !result.ok { throw AgentError(result.combined) }
    }

    static func setMuted(_ muted: Bool) throws {
        let result = try Shell.run("/usr/bin/osascript", ["-e", "set volume \(muted ? "with" : "without") output muted"])
        if !result.ok { throw AgentError(result.combined) }
    }

    /// Play/pause and track keys, as if pressed on the Mac keyboard.
    static func mediaKey(_ key: Int32) {
        DispatchQueue.main.sync {
            for down in [true, false] {
                let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
                let data1 = Int((key << 16) | ((down ? 0xA : 0xB) << 8))
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                   windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)?
                    .cgEvent?.post(tap: .cghidEventTap)
            }
        }
    }
}

enum Power {
    static func lock() throws {
        // The same private call the menu-bar "Lock Screen" item uses.
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate")
        else { throw AgentError("Couldn't lock the screen") }
        typealias Lock = @convention(c) () -> Int32
        _ = unsafeBitCast(symbol, to: Lock.self)()
    }

    static func systemEvents(_ verb: String) throws {
        let result = try Shell.run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to \(verb)"])
        if !result.ok {
            throw AgentError("macOS blocked it. Allow perladev-agent to control System Events in Privacy & Security → Automation.")
        }
    }
}

enum MacShortcuts {
    static func list() throws -> [String] {
        let result = try Shell.run("/usr/bin/shortcuts", ["list"])
        guard result.ok else { throw AgentError(result.combined) }
        return result.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    static func run(_ name: String) throws -> String {
        let result = try Shell.run("/usr/bin/shortcuts", ["run", name])
        guard result.ok else { throw AgentError(result.combined.isEmpty ? "The shortcut failed" : result.combined) }
        return result.combined.isEmpty ? "Ran \(name)" : result.combined
    }
}

enum Ports {
    /// Listening TCP ports of this user's processes, minus the agent's own.
    static func listening(excluding own: Set<Int>) throws -> [ListeningPort] {
        let result = try Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
        var pid: Int32 = 0, command = ""
        var found: [Int: ListeningPort] = [:]
        for line in result.stdout.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0
            case "c": command = value
            case "n":
                guard let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]),
                      !own.contains(port) else { continue }
                let address = String(value[..<colon])
                let local = address.hasPrefix("127.") || address == "[::1]" || address == "localhost"
                if let existing = found[port] {
                    // Bound anywhere on any address means it's reachable already.
                    found[port]?.localOnly = existing.localOnly && local
                } else {
                    found[port] = ListeningPort(port: port, process: command, pid: pid, localOnly: local)
                }
            default: break
            }
        }
        let system: Set<String> = ["rapportd", "ControlCe", "ControlCenter", "launchd", "sharingd", "identitys",
                                   "remoted", "AirPlayXPCHelper", "Tailscale", "IPNExtension", "perladev-agent", "perladev-"]
        return found.values.filter { !system.contains($0.process) }.sorted { $0.port < $1.port }
    }
}

/// Pipes a phone's connections on a fresh port to a port that only listens
/// on localhost (dev servers), so the phone can open it. Only the phone that
/// asked may connect.
final class PortForwarder {
    let target: Int
    private(set) var port: Int = 0
    private var allowedHost: NWEndpoint.Host
    private var live: [ObjectIdentifier: NWConnection] = [:]
    private let listener: NWListener
    private let queue = DispatchQueue(label: "perladev.forward")

    init(target: Int, allowedHost: NWEndpoint.Host) throws {
        self.target = target
        self.allowedHost = allowedHost
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
    }

    func allow(_ host: NWEndpoint.Host) { queue.async { self.allowedHost = host } }

    /// Closes the port and everything going through it.
    func stop() {
        queue.async { [self] in
            listener.cancel()
            for connection in live.values { connection.cancel() }
            live.removeAll()
        }
    }

    /// Starts and waits until the port is known.
    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] incoming in self?.accept(incoming) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        guard let port = listener.port?.rawValue else { throw AgentError("Couldn't open a port for \(target)") }
        self.port = Int(port)
    }

    private func accept(_ incoming: NWConnection) {
        guard case .hostPort(let host, _) = incoming.endpoint, Self.sameHost(host, allowedHost) else {
            incoming.cancel()
            return
        }
        // "localhost" tries IPv6 and IPv4, whichever the dev server bound.
        let outgoing = NWConnection(host: "localhost", port: NWEndpoint.Port(rawValue: UInt16(target))!, using: .tcp)
        live[ObjectIdentifier(incoming)] = incoming
        live[ObjectIdentifier(outgoing)] = outgoing
        incoming.start(queue: queue)
        outgoing.start(queue: queue)
        pipe(incoming, to: outgoing)
        pipe(outgoing, to: incoming)
    }

    private func pipe(_ from: NWConnection, to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, error in
            if let data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { _ in })
            }
            if done || error != nil {
                self?.live[ObjectIdentifier(from)] = nil
                self?.live[ObjectIdentifier(to)] = nil
                to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    to.cancel()
                })
                from.cancel()
                return
            }
            self?.pipe(from, to: to)
        }
    }

    private static func sameHost(_ a: NWEndpoint.Host, _ b: NWEndpoint.Host) -> Bool {
        func strip(_ host: NWEndpoint.Host) -> String {
            String(describing: host).components(separatedBy: "%").first ?? ""
        }
        return strip(a) == strip(b)
    }
}

enum Xcode {
    /// The project's workspace (preferred) or Xcode project, and its schemes.
    static func info(_ raw: String) throws -> XcodeInfo? {
        let root = try PathPolicy.resolve(raw)
        let fm = FileManager.default
        var candidates: [String] = []
        for level in [root] + ((try? fm.contentsOfDirectory(atPath: root)) ?? []).map({ root + "/" + $0 }) {
            for name in (try? fm.contentsOfDirectory(atPath: level)) ?? [] where name.hasSuffix(".xcworkspace") || name.hasSuffix(".xcodeproj") {
                candidates.append(level + "/" + name)
            }
            if !candidates.isEmpty { break }
        }
        guard let container = candidates.first(where: { $0.hasSuffix(".xcworkspace") }) ?? candidates.first else { return nil }
        let isWorkspace = container.hasSuffix(".xcworkspace")
        let result = try Shell.run("/usr/bin/xcodebuild", ["-list", "-json", isWorkspace ? "-workspace" : "-project", container])
        struct List: Decodable {
            struct Body: Decodable { var schemes: [String]? }
            var workspace: Body?
            var project: Body?
        }
        let list = try? JSONDecoder().decode(List.self, from: Data(result.stdout.utf8))
        let schemes = (list?.workspace ?? list?.project)?.schemes ?? []
        return XcodeInfo(container: container, isWorkspace: isWorkspace, schemes: schemes)
    }
}

/// Single-quotes a string for zsh/bash.
func shellQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
