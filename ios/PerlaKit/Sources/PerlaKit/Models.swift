import Foundation

public struct HelloInfo: Codable, Sendable {
    public var hostname: String
    public var home: String
    public var agentVersion: String
    /// The same for this Mac on every device that pairs with it, so a shortcut made on the iPhone
    /// finds the Mac on the iPad too. Nil from an agent older than this field.
    public var machineID: String?

    public init(hostname: String, home: String, agentVersion: String, machineID: String? = nil) {
        self.hostname = hostname
        self.home = home
        self.agentVersion = agentVersion
        self.machineID = machineID
    }
}

public struct MacStatus: Codable, Sendable {
    public var hostname: String
    public var osVersion: String
    public var uptime: TimeInterval
    public var load: [Double]
    public var cpuCount: Int
    public var memoryUsed: UInt64
    public var memoryTotal: UInt64
    public var diskFree: Int64
    public var diskTotal: Int64
    public var tailscaleIP: String?
    /// 0–1, all cores, since the previous status request.
    public var cpuUsage: Double?
    /// Percent, nil on Macs without a battery.
    public var battery: Int?
    public var charging: Bool?
    /// The agent is holding the Mac awake (`caffeinate`).
    public var keepAwake: Bool?
    /// Output volume 0–100.
    public var volume: Int?
    public var muted: Bool?

    public init(hostname: String, osVersion: String, uptime: TimeInterval, load: [Double], cpuCount: Int,
                memoryUsed: UInt64, memoryTotal: UInt64, diskFree: Int64, diskTotal: Int64, tailscaleIP: String?,
                cpuUsage: Double? = nil, battery: Int? = nil, charging: Bool? = nil, keepAwake: Bool? = nil,
                volume: Int? = nil, muted: Bool? = nil) {
        self.hostname = hostname
        self.osVersion = osVersion
        self.uptime = uptime
        self.load = load
        self.cpuCount = cpuCount
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.diskFree = diskFree
        self.diskTotal = diskTotal
        self.tailscaleIP = tailscaleIP
        self.cpuUsage = cpuUsage
        self.battery = battery
        self.charging = charging
        self.keepAwake = keepAwake
        self.volume = volume
        self.muted = muted
    }
}

public struct Project: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    public var name: String
    public var branch: String?
    public var lastModified: Date?
    public var id: String { path }

    public init(path: String, name: String, branch: String?, lastModified: Date?) {
        self.path = path
        self.name = name
        self.branch = branch
        self.lastModified = lastModified
    }
}

public enum TerminalKind: Codable, Sendable, Hashable {
    /// The user's login shell, like a new Terminal window.
    case shell
    /// A herdr session (`herdr --session <name>`).
    case herdr(session: String)
    /// Claude Code, started via `claudeStart`.
    case claude(project: String)
}

public struct TerminalInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var kind: TerminalKind
    public var cwd: String
    public var startedAt: Date
    public var lastActivity: Date
    public var viewers: Int

    public init(id: String, title: String, kind: TerminalKind, cwd: String, startedAt: Date, lastActivity: Date, viewers: Int) {
        self.id = id
        self.title = title
        self.kind = kind
        self.cwd = cwd
        self.startedAt = startedAt
        self.lastActivity = lastActivity
        self.viewers = viewers
    }
}

public struct HerdrSession: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var running: Bool
    public var isDefault: Bool
    public var directory: String
    public var id: String { name }

    public init(name: String, running: Bool, isDefault: Bool, directory: String) {
        self.name = name
        self.running = running
        self.isDefault = isDefault
        self.directory = directory
    }
}

public enum ClaudeState: String, Codable, Sendable {
    case starting, idle, working, waitingApproval
}

public struct ClaudeSession: Codable, Sendable, Hashable, Identifiable {
    /// The id of the agent terminal Claude runs in.
    public var name: String
    public var project: String
    public var state: ClaudeState
    public var transcriptPath: String?
    public var id: String { name }

    public init(name: String, project: String, state: ClaudeState, transcriptPath: String?) {
        self.name = name
        self.project = project
        self.state = state
        self.transcriptPath = transcriptPath
    }
}

public struct ChatItem: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case user, assistant, toolUse, toolResult, system
    }

    public var id: String
    public var kind: Kind
    public var text: String
    public var toolCallID: String?
    public var toolName: String?
    public var isError: Bool
    public var timestamp: Date?

    public init(id: String, kind: Kind, text: String, toolName: String? = nil, toolCallID: String? = nil, isError: Bool = false, timestamp: Date? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.isError = isError
        self.timestamp = timestamp
    }
}

public struct Approval: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var session: String
    public var toolName: String
    public var summary: String
    public var createdAt: Date

    public init(id: String, session: String, toolName: String, summary: String, createdAt: Date) {
        self.id = id
        self.session = session
        self.toolName = toolName
        self.summary = summary
        self.createdAt = createdAt
    }
}

public enum ApprovalDecision: Codable, Sendable, Hashable {
    case allow
    case deny(reason: String)
    /// Hand the decision back to Claude's own prompt in the terminal.
    case askInTerminal
}

// MARK: - Git

public struct GitStatus: Codable, Sendable {
    public var branch: String
    public var upstream: String?
    public var ahead: Int
    public var behind: Int
    public var files: [GitFileChange]

    public init(branch: String, upstream: String?, ahead: Int, behind: Int, files: [GitFileChange]) {
        self.branch = branch
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.files = files
    }
}

public struct GitFileChange: Codable, Sendable, Hashable {
    public var path: String
    /// Porcelain index status ("." = unchanged, "?" = untracked).
    public var index: Character
    /// Porcelain worktree status.
    public var worktree: Character
    public var conflicted: Bool

    public var isUntracked: Bool { index == "?" }
    public var hasStagedChange: Bool { !isUntracked && index != "." }
    public var hasUnstagedChange: Bool { !isUntracked && worktree != "." }

    public init(path: String, index: Character, worktree: Character, conflicted: Bool) {
        self.path = path
        self.index = index
        self.worktree = worktree
        self.conflicted = conflicted
    }

    enum CodingKeys: String, CodingKey { case path, index, worktree, conflicted }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        index = try c.decode(String.self, forKey: .index).first ?? "."
        worktree = try c.decode(String.self, forKey: .worktree).first ?? "."
        conflicted = try c.decode(Bool.self, forKey: .conflicted)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(String(index), forKey: .index)
        try c.encode(String(worktree), forKey: .worktree)
        try c.encode(conflicted, forKey: .conflicted)
    }
}

public struct GitCommit: Codable, Sendable, Hashable, Identifiable {
    public var hash: String
    public var shortHash: String
    public var author: String
    public var date: Date
    public var refs: String
    public var subject: String
    public var id: String { hash }

    public init(hash: String, shortHash: String, author: String, date: Date, refs: String, subject: String) {
        self.hash = hash
        self.shortHash = shortHash
        self.author = author
        self.date = date
        self.refs = refs
        self.subject = subject
    }
}

public struct GitBranch: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var isCurrent: Bool
    public var isRemote: Bool
    public var upstream: String?
    public var track: String
    public var id: String { (isRemote ? "remote/" : "local/") + name }

    public init(name: String, isCurrent: Bool, isRemote: Bool, upstream: String?, track: String) {
        self.name = name
        self.isCurrent = isCurrent
        self.isRemote = isRemote
        self.upstream = upstream
        self.track = track
    }
}

// MARK: - Files

public struct FileEntry: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var path: String
    public var isDirectory: Bool
    public var size: Int64
    public var modified: Date?
    public var id: String { path }

    public init(name: String, path: String, isDirectory: Bool, size: Int64, modified: Date?) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
    }
}

public struct FileContent: Codable, Sendable {
    public var path: String
    public var text: String
    public var isBinary: Bool
    public var truncated: Bool

    public init(path: String, text: String, isBinary: Bool, truncated: Bool) {
        self.path = path
        self.text = text
        self.isBinary = isBinary
        self.truncated = truncated
    }
}

/// A window open on the Mac, for the window picker.
public struct MacWindow: Codable, Sendable, Hashable, Identifiable {
    /// The CGWindowID.
    public var id: UInt32
    public var app: String
    public var bundleID: String?
    public var title: String?
    public var width: Double
    public var height: Double
    /// Small JPEG preview.
    public var thumbnail: Data?
    public var isFrontmost: Bool

    public init(id: UInt32, app: String, bundleID: String?, title: String?, width: Double, height: Double,
                thumbnail: Data?, isFrontmost: Bool) {
        self.id = id
        self.app = app
        self.bundleID = bundleID
        self.title = title
        self.width = width
        self.height = height
        self.thumbnail = thumbnail
        self.isFrontmost = isFrontmost
    }
}

public struct WindowList: Codable, Sendable {
    /// Front to back.
    public var windows: [MacWindow]
    /// PNG app icons by bundle id.
    public var icons: [String: Data]

    public init(windows: [MacWindow], icons: [String: Data]) {
        self.windows = windows
        self.icons = icons
    }
}

public struct RunningApp: Codable, Sendable, Hashable, Identifiable {
    public var pid: Int32
    public var name: String
    public var bundleID: String?
    public var isActive: Bool
    public var isHidden: Bool
    /// 64-pt PNG.
    public var icon: Data?
    public var id: Int32 { pid }

    public init(pid: Int32, name: String, bundleID: String?, isActive: Bool, isHidden: Bool, icon: Data?) {
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
        self.isActive = isActive
        self.isHidden = isHidden
        self.icon = icon
    }
}

public struct InstalledApp: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var path: String
    public var id: String { path }

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

public struct ProcessItem: Codable, Sendable, Hashable, Identifiable {
    public var pid: Int32
    public var name: String
    /// Percent of one core.
    public var cpu: Double
    public var memory: UInt64
    public var id: Int32 { pid }

    public init(pid: Int32, name: String, cpu: Double, memory: UInt64) {
        self.pid = pid
        self.name = name
        self.cpu = cpu
        self.memory = memory
    }
}

public struct Clipboard: Codable, Sendable, Hashable {
    public var text: String?
    /// PNG.
    public var image: Data?

    public init(text: String?, image: Data?) {
        self.text = text
        self.image = image
    }
}

public struct ListeningPort: Codable, Sendable, Hashable, Identifiable {
    public var port: Int
    public var process: String
    public var pid: Int32
    /// Bound to loopback only, so it needs forwarding to be reachable.
    public var localOnly: Bool
    public var id: Int { port }

    public init(port: Int, process: String, pid: Int32, localOnly: Bool) {
        self.port = port
        self.process = process
        self.pid = pid
        self.localOnly = localOnly
    }
}

/// An agent a Mac can start from a menu, such as Claude Code or Codex.
public struct AgentProgram: Codable, Sendable, Hashable, Identifiable {
    /// Its key in the Mac app's table of programs, such as `claude`.
    public var key: String
    public var name: String
    /// What to run for a terminal that starts it: the agent inside the person's shell, which stays when the agent exits.
    public var launch: [String]
    public var installed: Bool
    public var id: String { key }

    public init(key: String, name: String, launch: [String], installed: Bool) {
        self.key = key
        self.name = name
        self.launch = launch
        self.installed = installed
    }
}

public struct XcodeInfo: Codable, Sendable, Hashable {
    /// The .xcworkspace or .xcodeproj.
    public var container: String
    public var isWorkspace: Bool
    public var schemes: [String]

    public init(container: String, isWorkspace: Bool, schemes: [String]) {
        self.container = container
        self.isWorkspace = isWorkspace
        self.schemes = schemes
    }
}

/// The extra detail behind the Mac page's metric tiles.
public struct MacDetails: Codable, Sendable, Hashable {
    public struct Memory: Codable, Sendable, Hashable {
        public var app: UInt64
        public var wired: UInt64
        public var compressed: UInt64
        public var cached: UInt64
        public var free: UInt64
        public var swapUsed: UInt64
        public init(app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, free: UInt64, swapUsed: UInt64) {
            self.app = app; self.wired = wired; self.compressed = compressed
            self.cached = cached; self.free = free; self.swapUsed = swapUsed
        }
    }

    public struct Volume: Codable, Sendable, Hashable, Identifiable {
        public var name: String
        public var path: String
        public var free: Int64
        public var total: Int64
        public var id: String { path }
        public init(name: String, path: String, free: Int64, total: Int64) {
            self.name = name; self.path = path; self.free = free; self.total = total
        }
    }

    public struct Battery: Codable, Sendable, Hashable {
        public var cycleCount: Int?
        /// Full-charge capacity as a share of the design capacity, 0–100.
        public var health: Int?
        /// Minutes to empty (on battery) or to full (charging).
        public var minutesRemaining: Int?
        public var adapterWatts: Int?
        public init(cycleCount: Int?, health: Int?, minutesRemaining: Int?, adapterWatts: Int?) {
            self.cycleCount = cycleCount; self.health = health
            self.minutesRemaining = minutesRemaining; self.adapterWatts = adapterWatts
        }
    }

    public var memory: Memory
    public var volumes: [Volume]
    public var battery: Battery?
    /// Bytes per second since the previous request.
    public var downloadRate: Double
    public var uploadRate: Double
    /// "nominal", "fair", "serious", "critical"
    public var thermal: String

    public init(memory: Memory, volumes: [Volume], battery: Battery?, downloadRate: Double, uploadRate: Double, thermal: String) {
        self.memory = memory; self.volumes = volumes; self.battery = battery
        self.downloadRate = downloadRate; self.uploadRate = uploadRate; self.thermal = thermal
    }
}

/// A device connected to this Mac.
public struct ConnectedDevice: Codable, Sendable, Hashable {
    /// Its Tailscale node name, "This Mac" on loopback, else the address.
    public var name: String
    public var address: String

    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }
}

/// Whoever is watching the screen.
public struct ScreenViewer: Codable, Sendable, Hashable {
    public var name: String
    public var address: String
    /// When this stream started, in seconds since 1970.
    public var since: TimeInterval

    public init(name: String, address: String, since: TimeInterval) {
        self.name = name
        self.address = address
        self.since = since
    }
}

/// Who is using this Mac from another device right now.
public struct ConnectedDevices: Codable, Sendable, Hashable {
    public var viewer: ScreenViewer?
    /// Each connected Perla Dev app.
    public var phones: [ConnectedDevice]
    /// Devices connected to Herdr's terminals.
    public var herdrLinks: [ConnectedDevice]
    /// Identifies the agent binary that answered; nil from an older agent.
    public var build: String?

    public init(viewer: ScreenViewer?, phones: [ConnectedDevice], herdrLinks: [ConnectedDevice], build: String? = nil) {
        self.viewer = viewer
        self.phones = phones
        self.herdrLinks = herdrLinks
        self.build = build
    }

    enum CodingKeys: String, CodingKey { case viewer, phones, herdrLinks, build }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        viewer = try c.decodeIfPresent(ScreenViewer.self, forKey: .viewer)
        build = try c.decodeIfPresent(String.self, forKey: .build)
        // An agent from before device names sends addresses and a count.
        if let devices = try? c.decode([ConnectedDevice].self, forKey: .phones) {
            phones = devices
        } else {
            phones = ((try? c.decode([String].self, forKey: .phones)) ?? []).map { ConnectedDevice(name: $0, address: $0) }
        }
        herdrLinks = (try? c.decode([ConnectedDevice].self, forKey: .herdrLinks)) ?? []
    }

    /// Writes "viewer" and "build" as null rather than leaving them out.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(viewer, forKey: .viewer)
        try c.encode(phones, forKey: .phones)
        try c.encode(herdrLinks, forKey: .herdrLinks)
        try c.encode(build, forKey: .build)
    }
}

/// A macOS privacy permission the agent depends on.
public struct MacPermission: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var why: String
    public var granted: Bool
    public var settingsURL: String

    public init(id: String, name: String, why: String, granted: Bool, settingsURL: String) {
        self.id = id
        self.name = name
        self.why = why
        self.granted = granted
        self.settingsURL = settingsURL
    }
}

/// Peer addresses as a listener reports them.
public enum PeerAddress {
    /// Drops any "%utun4" scope, unwraps IPv4-mapped IPv6 and writes IPv6 canonically.
    public static func normalized(_ raw: String) -> String {
        let bare = raw.split(separator: "%", maxSplits: 1).first.map(String.init) ?? raw
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, bare, &v6) == 1 else { return bare }
        let bytes = withUnsafeBytes(of: v6) { Array($0) }
        if bytes[..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return bytes[12...].map(String.init).joined(separator: ".")
        }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &v6, &text, socklen_t(text.count)) != nil else { return bare }
        return String(cString: text)
    }

    /// Recognizable tailnet endpoints in pairing links, including absolute MagicDNS names.
    public static func isTailscaleHost(_ host: String) -> Bool {
        let name = host.lowercased()
        if name.hasSuffix(".ts.net") || name.hasSuffix(".ts.net.") { return true }
        let address = normalized(host)
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            return withUnsafeBytes(of: v4) { $0[0] == 100 && (64...127).contains($0[1]) }
        }
        var v6 = in6_addr()
        return inet_pton(AF_INET6, address, &v6) == 1 && address.hasPrefix("fd7a:115c:a1e0:")
    }

    /// Expects a normalized address.
    public static func isLoopback(_ address: String) -> Bool {
        address == "::1" || address.hasPrefix("127.")
    }
}

/// The parts of `tailscale status --json` the agent needs.
public struct TailscaleStatus: Sendable, Equatable {
    /// Tailscale is up and this Mac is on the tailnet.
    public var connected: Bool
    /// This Mac's MagicDNS name, without the trailing dot.
    public var dnsName: String?
    /// Node names by normalized Tailscale address.
    public var names: [String: String]

    private struct Node: Decodable {
        var HostName: String?
        var DNSName: String?
        var TailscaleIPs: [String]?
    }

    private struct Status: Decodable {
        var BackendState: String?
        var me: Node?
        var Peer: [String: Node]?
        enum CodingKeys: String, CodingKey {
            case BackendState, Peer
            case me = "Self"
        }
    }

    public init?(json: Data) {
        guard let status = try? JSONDecoder().decode(Status.self, from: json) else { return nil }
        let dns = status.me?.DNSName ?? ""
        connected = status.BackendState == "Running"
        dnsName = dns.isEmpty ? nil : (dns.hasSuffix(".") ? String(dns.dropLast()) : dns)
        names = [:]
        for node in Array((status.Peer ?? [:]).values) + (status.me.map { [$0] } ?? []) {
            guard let name = Self.name(of: node) else { continue }
            for ip in node.TailscaleIPs ?? [] { names[PeerAddress.normalized(ip)] = name }
        }
    }

    /// The name the tailnet admin console shows. iPhones report their
    /// HostName as "localhost", so the DNS label comes first.
    private static func name(of node: Node) -> String? {
        if let label = node.DNSName?.split(separator: ".").first, !label.isEmpty { return String(label) }
        if let host = node.HostName, !host.isEmpty, host != "localhost" { return host }
        return nil
    }
}
