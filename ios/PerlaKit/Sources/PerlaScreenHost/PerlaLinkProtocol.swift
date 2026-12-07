import Foundation

/// Wire protocol for Perla Link (Mac host ↔ iPad client) over Tailscale TCP.
/// Not SSH — same *user experience* as SSH (interactive PTY), simpler pairing.
///
/// Framing: big-endian UInt32 length (of type+payload) + UInt8 type + payload.
nonisolated enum PerlaLink {
    static let defaultPort: UInt16 = 7842
    static let scheme = "perla-link"
    static let protocolVersion: UInt8 = 2

    enum FrameType: UInt8 {
        /// Client → host: {"v":1,"device":"iPad","token":"..."}
        case hello = 1
        /// Host → client: {"ok":true} or {"ok":false,"error":"..."}
        case helloAck = 2
        /// Client → host: open interactive shell {"cols":80,"rows":24,"cmd":null,"attach":"uuid?"}
        case openShell = 3
        /// Host → client: shell ready {"session":"uuid","resumed":bool?}
        case shellReady = 4
        /// Bidirectional: raw PTY bytes
        case data = 5
        /// Client → host: {"cols":n,"rows":n}
        case resize = 6
        /// Either side: close. Host → client on a broker session means the
        /// underlying process EXITED (a plain disconnect just detaches).
        case close = 7
        /// Host → client: human error string (utf8)
        case error = 8
        /// Client → host: list broker-owned sessions (empty payload)
        case listSessions = 9
        /// Host → client: SessionList
        case sessionList = 10
        /// Client → host: KillSession — terminate a broker session for real
        case killSession = 11
        /// Client → host: list recent Claude/Codex CLI sessions on the Mac
        case listRecents = 12
        /// Host → client: RecentsList
        case recentsList = 13
        /// Client → host: list tmux sessions (empty payload)
        case listTmux = 14
        /// Host → client: TmuxList
        case tmuxList = 15
        /// Client → host: list herdr agent panes (empty payload)
        case listHerdr = 16
        /// Host → client: HerdrList
        case herdrList = 17
        /// Client → host: screen capability + display list probe (empty payload)
        case screenQuery = 18
        /// Host → client: ScreenInfo
        case screenInfo = 19
        /// Client → host: ScreenStart — this connection becomes THE screen
        /// channel (video down, input up). A new screenStart on another
        /// connection steals the stream, mirroring broker attach semantics.
        case screenStart = 20
        /// Host → client: ScreenStarted ack (ok + actual dimensions, or error)
        case screenStarted = 21
        /// Client → host: stop (empty). Host → client: ScreenStopped (JSON).
        case screenStop = 22
        /// Host → client: VideoConfig — HEVC parameter sets + dimensions.
        /// Re-sent (seq+1) on every format change; frames echo the seq.
        case videoConfig = 23
        /// Host → client: BINARY — 12-byte header + HEVC access unit.
        /// [flags: bit0 keyframe, bit1 discontinuity][configSeq][2 reserved]
        /// [BE UInt64 ptsMicros] then AVCC 4-byte-length-prefixed NALs,
        /// exactly as VTCompressionSession emits them.
        case videoFrame = 24
        /// Client → host: force next frame to be a keyframe (empty payload).
        /// Host rate-limits forced IDR to 1 per second of PTS.
        case keyframeRequest = 25
        /// Client → host: ScreenInputEvent (mouse/keyboard)
        case screenInput = 26
        /// Client → host: opaque payload echoed back verbatim as pong.
        /// Used by the screen viewer for the RTT HUD.
        case ping = 27
        /// Host → client: the ping payload, unchanged.
        case pong = 28
        /// Host → client: ScreenStats (JSON) — piggybacked on each ping so
        /// the HUD gets pipeline metrics with zero extra timers.
        case screenStats = 29
        /// Client → host: RTTReport — the RTT the client just measured from a
        /// pong. Only the client can measure it (it owns both timestamps), and
        /// only the host can act on it, so it has to cross the wire. Safe to
        /// send to any host: unknown frame types are skipped by `Unframer`
        /// (rawValue lookup fails → frame consumed, loop continues) and again
        /// by the dispatcher's `default: break`.
        case rttReport = 30
        /// Client → host: Adapt (ScreenFocus). Old hosts ignore it.
        case screenFocus = 31
        /// Host → client: ScreenFocusState, the answer to screenFocus.
        case screenFocusState = 32
        /// Host → client: BINARY — one Opus packet of the Mac's sound, 20 ms
        /// of 48 kHz stereo. Only while the viewer asked for sound.
        case audioFrame = 33
        /// Client → host: ScreenAudio — sound on or off mid-stream. Old hosts
        /// skip it (and never send sound).
        case screenAudio = 34
    }

    nonisolated struct Hello: Codable {
        var v: UInt8
        var device: String
        var token: String
    }

    nonisolated struct HelloAck: Codable {
        var ok: Bool
        var error: String?
        var hostName: String?
    }

    struct OpenShell: Codable {
        var cols: Int
        var rows: Int
        var cmd: String?
        /// Broker session id to reattach (survives iPad backgrounding / relaunch).
        var attach: String?
        var title: String?
    }

    struct ShellReady: Codable {
        var session: String
        /// true when an existing broker session was reattached (scrollback replayed).
        var resumed: Bool?
        var title: String?
    }

    struct Resize: Codable {
        var cols: Int
        var rows: Int
    }

    struct SessionInfo: Codable, Identifiable, Hashable, Sendable {
        var id: String
        var title: String
        var createdAt: Date
        var isAttached: Bool
    }

    struct SessionList: Codable {
        var sessions: [SessionInfo]
    }

    struct KillSession: Codable {
        var id: String
    }

    struct RecentAgentSession: Codable, Identifiable, Hashable, Sendable {
        /// "claude" | "codex"
        var agent: String
        var id: String
        var cwd: String
        var title: String
        var modifiedAt: Date

        var resumeCommand: String {
            let dir = cwd.isEmpty ? "~" : cwd
            let q = "'" + dir.replacingOccurrences(of: "'", with: "'\\''") + "'"
            if agent == "codex" {
                return "cd \(q) && codex resume \(id)"
            }
            return "cd \(q) && claude --resume \(id)"
        }
    }

    struct RecentsList: Codable {
        var recents: [RecentAgentSession]
    }

    struct TmuxSessionInfo: Codable, Identifiable, Hashable, Sendable {
        var name: String
        var windows: Int
        /// Number of clients currently attached (Mac Terminal counts too).
        var attachedClients: Int
        var createdAt: Date

        var id: String { name }

        /// Attaching runs inside a broker PTY; killing that PTY kills only the
        /// tmux CLIENT, so closing the tab naturally detaches — never destroys.
        var attachCommand: String {
            "tmux attach-session -t '" + name.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
    }

    /// available == false → tmux isn't installed on the Mac (feature hidden).
    struct TmuxList: Codable {
        var available: Bool
        var sessions: [TmuxSessionInfo]
    }

    /// One coding agent running inside herdr on the Mac. Richer than tmux by
    /// design: herdr already knows which agent, what it's doing, and what the
    /// task is called, so the iPad renders a real "what am I up to" list.
    nonisolated struct HerdrAgentInfo: Codable, Identifiable, Hashable, Sendable {
        /// herdr's detected agent, e.g. "claude" | "codex". Passed through
        /// rather than enumerated — herdr adds agents faster than we ship.
        var agent: String
        /// "idle" | "working" | "blocked" — herdr's vocabulary, also passed through.
        var status: String
        /// herdr's own address for the terminal, e.g. "w4:p8".
        var paneId: String
        var workspaceId: String
        /// herdr's workspace label — in practice the project folder ("Cafe").
        var workspaceLabel: String
        var cwd: String
        /// Agent-set terminal title with the status sigil stripped.
        var title: String
        /// True for the pane the Mac-side herdr client is currently showing.
        var focused: Bool
        /// Absolute path to the herdr binary. Repeated per row so an attach
        /// intent stays self-contained: herdr installs to ~/.local/bin, which a
        /// GUI-launched login shell does not reliably have on PATH.
        var binaryPath: String

        var id: String { paneId }

        /// Stable AND human-readable tab label. Deliberately not `title`: that
        /// changes as the agent works, which would break tab dedupe on return.
        var tabTitle: String {
            let short = paneId.split(separator: ":").last.map(String.init) ?? paneId
            return workspaceLabel.isEmpty ? "herdr \(short)" : "\(workspaceLabel) · \(short)"
        }

        /// Runs inside a broker PTY. This is a direct view on ONE agent
        /// terminal — not a session attach — so it never moves the Mac client's
        /// workspace focus, and closing the tab detaches without touching the
        /// agent or its pane. `--takeover` covers another client already
        /// holding that agent view.
        func attachCommand(takeover: Bool = true) -> String {
            func quote(_ s: String) -> String {
                "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
            }
            return quote(binaryPath) + " agent attach " + quote(paneId)
                + (takeover ? " --takeover" : "")
        }
    }

    /// available == false → herdr isn't installed on the Mac (feature hidden,
    /// same discipline as tmux: Perla never installs or starts it).
    /// available == true with an empty list → installed, but no server running
    /// or no agents in it yet.
    /// `nonisolated`: encoded off the main queue in PerlaLinkHost, and default
    /// actor isolation in this project is MainActor.
    nonisolated struct HerdrList: Codable, Sendable {
        var available: Bool
        var agents: [HerdrAgentInfo]
    }

    // MARK: - Screen streaming

    /// One capturable display on the Mac. `id` is the CGDirectDisplayID —
    /// stable for the lifetime of the connection, not across replugs.
    nonisolated struct ScreenDisplayInfo: Codable, Identifiable, Hashable, Sendable {
        var id: UInt32
        var name: String
        /// Native pixels (what capture and encode run at), not points.
        var pixelWidth: Int
        var pixelHeight: Int
        var refreshHz: Int
        var isMain: Bool
    }

    /// available == false → host build predates screen streaming (probe also
    /// times out against old hosts — same effect, row hidden). Permission
    /// problems are NOT signaled here: they surface as ScreenStarted.error so
    /// the iPad can say "grant Screen Recording on the Mac" instead of hiding
    /// the feature.
    nonisolated struct ScreenInfo: Codable, Sendable {
        var available: Bool
        var displays: [ScreenDisplayInfo]
    }

    nonisolated struct ScreenStart: Codable, Sendable {
        var displayID: UInt32
        /// Client fps cap (battery); nil = mode default.
        var maxFPS: Int?
        /// Client bitrate cap; nil = mode ladder top.
        var maxBitrateMbps: Int?
        /// "interactive" (60 fps, 1440p-class, latency-first) or
        /// "performance" (up to 120 fps, native-class — the default).
        var mode: String?
        /// Client renders its own pointer → host omits the cursor from the
        /// stream. Host honors this only when input works (Accessibility);
        /// a view-only watcher still needs to SEE the Mac's cursor.
        var hideCursor: Bool?
        /// Resolution ceiling as a long-edge pixel count (2560 = 1440p-class,
        /// 1920 = 1080p-class); nil = mode default. The adaptation ladder
        /// scales DOWN from this ceiling under congestion.
        var maxLongEdge: Int?
        /// The Mac's sound too, as `audioFrame`s. nil = no sound.
        var audio: Bool? = nil
    }

    /// Client → host: the Mac's sound on or off while streaming.
    nonisolated struct ScreenAudio: Codable, Sendable {
        var on: Bool
    }

    /// Host pipeline metrics, sent with every pong. All counters cumulative
    /// except the gauges; the client derives rates from deltas.
    nonisolated struct ScreenStats: Codable, Sendable {
        /// EMA of VT encode latency, ms.
        var encodeMs: Double
        /// Cumulative frames shed before encode (cheap skips).
        var preEncodeSkips: Int
        /// Cumulative frames dropped after encode (each forced an IDR).
        var postEncodeDrops: Int
        /// Current ladder rung, 0 = best.
        var rung: Int
        var rungCount: Int
        var bitrateMbps: Int
        var fps: Int
        var scale: Double
        /// "direct" | "relay" | "unknown" — Tailscale path to this client.
        /// Relay (DERP) = high latency no codec tuning can fix.
        var path: String
        /// The Mac's frontmost app, so the viewer's Deck can show its shortcuts.
        var frontApp: String?
        var frontAppName: String?
    }

    /// Client → host, once per pong. A rising round trip is the earliest
    /// congestion signal there is: buffers on the path fill (and add latency)
    /// well before the host's own send gate backs up, so the ladder can step
    /// down while the picture is still smooth.
    nonisolated struct RTTReport: Codable, Sendable {
        var rttMs: Double
    }

    /// Adapt: resize the Mac's frontmost window to the viewer and stream
    /// only that window. `enabled: false` restores it and the full display.
    nonisolated struct ScreenFocus: Codable, Sendable {
        var enabled: Bool
        /// The viewer's visible size in points; the window gets the same size.
        var width: Double?
        var height: Double?
        /// true: take the Mac's frontmost window. false: refit the current one.
        var pickWindow: Bool?
        /// A specific window (CGWindowID), picked from the phone's window list.
        var windowID: UInt32?
    }

    nonisolated struct ScreenFocusState: Codable, Sendable, Equatable {
        var active: Bool
        var app: String?
        var title: String?
        var windowID: UInt32?
        var error: String?

        init(active: Bool, app: String? = nil, title: String? = nil, windowID: UInt32? = nil, error: String? = nil) {
            self.active = active
            self.app = app
            self.title = title
            self.windowID = windowID
            self.error = error
        }
    }

    nonisolated struct ScreenStarted: Codable, Sendable {
        var ok: Bool
        var error: String?
        var pixelWidth: Int?
        var pixelHeight: Int?
        var fps: Int?
        /// Non-fatal: capture works but Accessibility is missing, so input
        /// will be ignored ("view-only: grant Accessibility on the Mac").
        var inputUnavailable: Bool?
    }

    nonisolated struct ScreenStopped: Codable, Sendable {
        /// "clientStop" | "replaced" | "displayDisconnected" | "captureFailed" | "hostStopped"
        var reason: String
    }

    /// Sent before the first frame and again (seq+1) on any format change.
    /// Parameter sets are raw NAL payloads (no length prefix, no start code).
    nonisolated struct VideoConfig: Codable, Sendable {
        var seq: Int
        var codec: String   // "hevc"
        var pixelWidth: Int
        var pixelHeight: Int
        var fps: Int        // current target, informational
        var nalLengthSize: Int  // always 4
        var vps: Data
        var sps: Data
        var pps: Data
    }

    /// Mouse/keyboard event, client → host. Coordinates are normalized 0–1 in
    /// the captured display's space; the host maps them through
    /// CGDisplayBounds so multi-display offsets and Retina scale come free.
    /// `key` is a UIKeyboardHIDUsage rawValue — both sides speak HID and the
    /// host owns the HID→CGKeyCode table, so the iPad needs no layout logic.
    nonisolated struct ScreenInputEvent: Codable, Sendable {
        /// "move" | "down" | "up" | "click" | "scroll" | "keyDown" | "keyUp" | "text"
        var kind: String
        var x: Double?
        var y: Double?
        /// Scroll deltas in remote points (precise/pixel-style scrolling).
        var dx: Double?
        var dy: Double?
        /// 0 left, 1 right, 2 middle.
        var button: Int?
        /// 1 single, 2 double-click.
        var clicks: Int?
        /// Bitmask: 1 shift, 2 control, 4 option, 8 command.
        var mods: Int?
        var key: Int?
        var text: String?
    }

    /// videoFrame binary header. Kept as plain constants (not a struct) —
    /// the payload is hand-packed to avoid any Codable overhead at 120 fps.
    nonisolated enum VideoFrameHeader {
        static let size = 12
        static let flagKeyframe: UInt8 = 1 << 0
        /// Host dropped ≥1 encoded frame before this one (client may see a
        /// visual jump; the frame after a drop is always a forced keyframe).
        static let flagDiscontinuity: UInt8 = 1 << 1

        static func pack(flags: UInt8, configSeq: UInt8, ptsMicros: UInt64, payload: Data) -> Data {
            var out = Data(capacity: size + payload.count)
            out.append(flags)
            out.append(configSeq)
            out.append(contentsOf: [0, 0])
            var pts = ptsMicros.bigEndian
            withUnsafeBytes(of: &pts) { out.append(contentsOf: $0) }
            out.append(payload)
            return out
        }

        /// Returns nil if the payload is too short to contain a header.
        /// `data` must be zero-based (fresh Data) — the unframer guarantees it.
        static func unpack(_ data: Data) -> (flags: UInt8, configSeq: UInt8, ptsMicros: UInt64, payloadRange: Range<Int>)? {
            guard data.count >= size else { return nil }
            let flags = data[0]
            let seq = data[1]
            let pts = data.withUnsafeBytes { buf in
                buf.loadUnaligned(fromByteOffset: 4, as: UInt64.self).bigEndian
            }
            return (flags, seq, pts, size..<data.count)
        }
    }

    /// Prefer query-style URL so scanners & paste are reliable:
    /// `perla-link://pair?host=100.x.y.z&port=7842&token=…&name=Mac`
    /// (Also still accepts host-in-authority form.)
    static func pairURL(host: String, port: UInt16 = defaultPort, token: String, name: String) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "name", value: name),
        ]
        return c.url
    }

    static func parsePairURL(_ string: String) -> (host: String, port: UInt16, token: String, name: String)? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme == scheme
        else { return nil }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }

        // New form: perla-link://pair?host=…&token=…
        if let host = q("host"), !host.isEmpty, host != "YOUR-TAILSCALE-IP" {
            let port = UInt16(q("port").flatMap(Int.init) ?? Int(defaultPort))
            guard let token = q("token"), !token.isEmpty else { return nil }
            let name = q("name") ?? host
            return (host, port, token, name)
        }

        // Legacy: perla-link://100.x:7842?token=…
        if let host = url.host, host != "pair", !host.isEmpty, host != "YOUR-TAILSCALE-IP" {
            let port = UInt16(url.port ?? Int(defaultPort))
            guard let token = q("token"), !token.isEmpty else { return nil }
            let name = q("name") ?? host
            return (host, port, token, name)
        }
        return nil
    }

    // MARK: - Codec

    static func encode(type: FrameType, payload: Data = Data()) -> Data {
        var body = Data([type.rawValue])
        body.append(payload)
        var len = UInt32(body.count).bigEndian
        var out = Data()
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }

    static func encodeJSON<T: Encodable>(_ type: FrameType, _ value: T) throws -> Data {
        let data = try JSONEncoder().encode(value)
        return encode(type: type, payload: data)
    }

    /// Incremental unframer for TCP streams.
    final class Unframer: @unchecked Sendable {
        private var buffer = Data()

        func append(_ data: Data) -> [(FrameType, Data)] {
            buffer.append(data)
            var frames: [(FrameType, Data)] = []
            // All absolute offsets go through zero-based copies: Data's
            // startIndex is NOT guaranteed to be 0 after mutation (this
            // exact trap crashed the scrollback replay — see SessionBroker).
            while buffer.count >= 5 {
                let head = Data(buffer.prefix(4))
                let len = head.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
                guard len >= 1, buffer.count >= 4 + Int(len) else { break }
                let frame = Data(buffer.prefix(4 + Int(len)))
                buffer = Data(buffer.dropFirst(4 + Int(len)))
                guard let type = FrameType(rawValue: frame[4]) else { continue }
                let payload = frame.count > 5 ? Data(frame.dropFirst(5)) : Data()
                frames.append((type, payload))
            }
            return frames
        }
    }
}
