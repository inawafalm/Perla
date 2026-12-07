import AppKit
import Foundation
import Network

/// Screen-only Perla Link listener for the Perla Dev agent. Speaks the same
/// framing and screen frames as PerlaMac's LinkConnection (hello, screenQuery,
/// screenStart/Stop, keyframeRequest, screenInput, rttReport, ping), minus the
/// terminal frames: terminals go over the agent's WebSocket instead.
///
/// Everything runs on the main queue, like PerlaMac — ScreenBroker and
/// NSScreen are main-actor.
public final class PerlaScreenServer {
    private let port: UInt16
    private let token: () -> String
    private let isAllowed: (NWEndpoint) -> Bool
    private let refusal: (NWEndpoint) -> String?
    private var listener: NWListener?
    private var connections: [UUID: ScreenConnection] = [:]

    /// - Parameters:
    ///   - token: read for each hello, so a new one takes effect at once.
    ///   - isAllowed: gate on the peer address (e.g. Tailscale only).
    ///   - refusal: why this peer may not connect right now, told to it on hello.
    public init(port: UInt16, token: @escaping () -> String, isAllowed: @escaping (NWEndpoint) -> Bool,
                refusal: @escaping (NWEndpoint) -> String?) {
        self.port = port
        self.token = token
        self.isAllowed = isAllowed
        self.refusal = refusal
    }

    public func start() throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        params.serviceClass = .interactiveVideo
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [port] state in
            if case .failed(let error) = state {
                FileHandle.standardError.write(Data("screen listener on \(port) failed: \(error)\n".utf8))
                exit(1)
            }
        }
        listener.start(queue: .main)
        self.listener = listener
        // Warm the SCShareableContent cache; cold enumeration takes 1–3 s.
        ScreenStreamer.prefetchShareableContent()
    }

    /// Whose capture is running. Comes from the capture itself, so it can't say
    /// nobody is watching while the screen is still being captured.
    public var viewer: (address: String, since: TimeInterval)? {
        ScreenBroker.shared.current.map { ($0.viewerAddress, $0.startedAt) }
    }

    /// Ends the stream from the Mac; the viewer hears why.
    public func stopStreaming() {
        for connection in connections.values { connection.endStream(reason: "hostStopped") }
        // A phone that just left has no connection, but its capture is in the grace window.
        ScreenBroker.shared.stop(reason: "hostStopped")
    }

    public func dropConnections(keepingLoopback: Bool) {
        for connection in connections.values where !(keepingLoopback && connection.isLoopback) {
            connection.drop()
        }
        if !keepingLoopback || connections.values.allSatisfy({ !$0.isScreenViewer }) {
            ScreenBroker.shared.stop(reason: "hostStopped")
        }
    }

    private func accept(_ connection: NWConnection) {
        guard isAllowed(connection.endpoint) else {
            connection.cancel()
            return
        }
        let id = UUID()
        let conn = ScreenConnection(
            connection: connection, expectedToken: token, refusal: refusal, id: id,
            onClose: { [weak self] id in self?.connections.removeValue(forKey: id) },
            onBecameViewer: { [weak self] id in self?.viewerReplaced(except: id) }
        )
        connections[id] = conn
        conn.start()
        // Refused peers get their answer on hello; one that never says hello doesn't stay.
        if refusal(connection.endpoint) != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak conn] in conn?.closeIfNotAuthenticated() }
        }
    }

    /// One screen viewer at a time: a new screenStart steals the stream.
    private func viewerReplaced(except id: UUID) {
        for (cid, conn) in connections where cid != id && conn.isScreenViewer {
            conn.sendScreenStopped("replaced")
            conn.clearScreenViewer()
        }
    }
}

private final class ScreenConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let expectedToken: () -> String
    private let refusal: (NWEndpoint) -> String?
    private let id: UUID
    private let onClose: (UUID) -> Void
    private let onBecameViewer: (UUID) -> Void
    private let unframer = PerlaLink.Unframer()
    private var authenticated = false
    private(set) var isScreenViewer = false
    private let videoGate = VideoSendGate()
    private var screenSession: ScreenSession?
    private var closed = false
    /// Why the stream should stop as soon as it finishes starting.
    private var stopAfterStart: String?
    private var lastPing = CFAbsoluteTimeGetCurrent()
    private var watchingPings = false

    /// The phone pings twice a second while streaming. This long without one
    /// means it's gone, even though a static desktop gives TCP nothing to fail on.
    private static let pingTimeout: CFAbsoluteTime = 15

    init(connection: NWConnection, expectedToken: @escaping () -> String, refusal: @escaping (NWEndpoint) -> String?,
         id: UUID, onClose: @escaping (UUID) -> Void, onBecameViewer: @escaping (UUID) -> Void) {
        self.connection = connection
        self.expectedToken = expectedToken
        self.refusal = refusal
        self.id = id
        self.onClose = onClose
        self.onBecameViewer = onBecameViewer
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: .main)
        receive()
    }

    func close() {
        guard !closed else { return }
        closed = true
        // Detach starts ScreenBroker's 5 s grace window, so a quick reconnect
        // skips the SCStream + VideoToolbox re-init.
        if isScreenViewer {
            isScreenViewer = false
            screenSession = nil
            MainActor.assumeIsolated { ScreenBroker.shared.current?.detach() }
        }
        connection.cancel()
        onClose(id)
    }

    var isLoopback: Bool {
        let ip = clientIP()
        return ip == "::1" || ip.hasPrefix("127.") || ip.hasPrefix("::ffff:127.")
    }

    func closeIfNotAuthenticated() {
        if !authenticated { close() }
    }

    /// Ends this connection's stream, telling the phone why. If the stream is
    /// still starting, it's ended the moment it has started.
    func endStream(reason: String) {
        guard isScreenViewer else {
            stopAfterStart = reason
            return
        }
        sendScreenStopped(reason)
        isScreenViewer = false
        screenSession = nil
        MainActor.assumeIsolated {
            ScreenBroker.shared.current?.detachForStop()
            ScreenBroker.shared.stop(reason: reason)
        }
    }

    /// Ends everything on this connection. It can do nothing more from here on;
    /// the moment's wait lets a stop notice reach the phone.
    func drop() {
        authenticated = false
        endStream(reason: "hostStopped")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.close() }
    }

    /// Hangs up on a viewer that has stopped pinging.
    private func watchPings() {
        guard !watchingPings else { return }
        watchingPings = true
        lastPing = CFAbsoluteTimeGetCurrent()
        checkPings()
    }

    private func checkPings() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            guard !self.closed, self.isScreenViewer else {
                self.watchingPings = false
                return
            }
            if CFAbsoluteTimeGetCurrent() - self.lastPing > Self.pingTimeout {
                self.watchingPings = false
                self.close()
            } else {
                self.checkPings()
            }
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                for (type, payload) in self.unframer.append(data) {
                    self.handle(type: type, payload: payload)
                }
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            self.receive()
        }
    }

    private func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func handle(type: PerlaLink.FrameType, payload: Data) {
        switch type {
        case .hello:
            handleHello(payload)
        case .close:
            close()
        case .screenQuery:
            guard authenticated else { return }
            Task { @MainActor [weak self] in
                let displays = await DisplayPower.readyDisplays()
                if let data = try? PerlaLink.encodeJSON(.screenInfo, PerlaLink.ScreenInfo(available: true, displays: displays)) {
                    self?.send(data)
                }
            }
        case .screenStart:
            guard authenticated,
                  let req = try? JSONDecoder().decode(PerlaLink.ScreenStart.self, from: payload)
            else { return }
            handleScreenStart(req)
        case .screenStop:
            guard authenticated else { return }
            guard isScreenViewer else {
                stopAfterStart = "clientStop"
                return
            }
            isScreenViewer = false
            MainActor.assumeIsolated {
                ScreenBroker.shared.current?.detachForStop()
                ScreenBroker.shared.stop(reason: "clientStop")
            }
        case .keyframeRequest:
            guard authenticated, isScreenViewer else { return }
            MainActor.assumeIsolated { ScreenBroker.shared.current?.requestKeyframe() }
        case .screenInput:
            guard authenticated, isScreenViewer,
                  let event = try? JSONDecoder().decode(PerlaLink.ScreenInputEvent.self, from: payload)
            else { return }
            MainActor.assumeIsolated { ScreenBroker.shared.current?.handleInput(event) }
        case .rttReport:
            guard authenticated, isScreenViewer,
                  let report = try? JSONDecoder().decode(PerlaLink.RTTReport.self, from: payload),
                  report.rttMs > 0, report.rttMs < 10_000
            else { return }
            screenSession?.noteClientRTT(report.rttMs)
        case .screenAudio:
            guard authenticated, isScreenViewer,
                  let audio = try? JSONDecoder().decode(PerlaLink.ScreenAudio.self, from: payload)
            else { return }
            screenSession?.setAudio(audio.on)
        case .screenFocus:
            guard authenticated, isScreenViewer,
                  let request = try? JSONDecoder().decode(PerlaLink.ScreenFocus.self, from: payload)
            else { return }
            handleFocus(request)
        case .ping:
            guard authenticated else { return }
            lastPing = CFAbsoluteTimeGetCurrent()
            send(PerlaLink.encode(type: .pong, payload: payload))
            // Stats ride the ping cadence; no host-side timer.
            if isScreenViewer {
                sendScreenStats()
                // The adapted window may have moved, resized or closed.
                let alive = MainActor.assumeIsolated { screenSession?.followAdaptedWindow() ?? true }
                if !alive {
                    sendFocusState(PerlaLink.ScreenFocusState(active: false, error: "The window closed."))
                }
            }
        default:
            break
        }
    }

    /// Same wording as PDProtocol.notPairedMessage on the agent's other two ports.
    private static let notPairedMessage = "This device isn't paired with this Mac."

    private func rejectHello(_ message: String) {
        let ack = PerlaLink.HelloAck(ok: false, error: message, hostName: nil)
        if let data = try? PerlaLink.encodeJSON(.helloAck, ack) { send(data) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.close() }
    }

    private func handleHello(_ payload: Data) {
        if let message = refusal(connection.endpoint) { return rejectHello(message) }
        guard let hello = try? JSONDecoder().decode(PerlaLink.Hello.self, from: payload),
              hello.token == expectedToken()
        else { return rejectHello(Self.notPairedMessage) }
        authenticated = true
        let ack = PerlaLink.HelloAck(ok: true, error: nil, hostName: Host.current().localizedName)
        if let data = try? PerlaLink.encodeJSON(.helloAck, ack) { send(data) }
    }

    private func handleScreenStart(_ req: PerlaLink.ScreenStart) {
        // Here, not in the task: a stop can arrive in the same read as this start.
        stopAfterStart = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.onBecameViewer(self.id)
            do {
                let session = try await ScreenBroker.shared.start(req, viewerAddress: self.clientIP())
                // The phone left or asked to stop while capture was starting.
                if self.closed || self.stopAfterStart != nil {
                    session.detach()
                    if let reason = self.stopAfterStart, !self.closed { self.sendScreenStopped(reason) }
                    return
                }
                self.isScreenViewer = true
                self.watchPings()
                let started = PerlaLink.ScreenStarted(
                    ok: true, error: nil,
                    pixelWidth: session.display.pixelWidth,
                    pixelHeight: session.display.pixelHeight,
                    fps: session.fps,
                    inputUnavailable: ScreenPermissions.accessibilityStatus() != .granted
                )
                if let data = try? PerlaLink.encodeJSON(.screenStarted, started) { self.send(data) }
                self.screenSession = session
                self.videoGate.reset()
                session.notifyViewerStopped = { [weak self] reason in
                    self?.sendScreenStopped(reason)
                    self?.isScreenViewer = false
                    self?.screenSession = nil
                }
                // Skip frames before paying encode cost while the pipe is backed up.
                session.shouldDropFrame = { [weak self] in self?.videoGate.isCongested ?? false }
                session.attach { [weak self] wireFrame in self?.sendVideo(wireFrame) }
                session.setAudio(req.audio ?? false)
            } catch {
                let started = PerlaLink.ScreenStarted(ok: false, error: error.localizedDescription,
                                                      pixelWidth: nil, pixelHeight: nil, fps: nil, inputUnavailable: nil)
                if let data = try? PerlaLink.encodeJSON(.screenStarted, started) { self.send(data) }
            }
        }
    }

    /// videoConfig bypasses the gate (tiny and mandatory); videoFrame goes
    /// through in-flight accounting with a drop policy.
    private func sendVideo(_ data: Data) {
        guard data.count > 5, data[4] == PerlaLink.FrameType.videoFrame.rawValue else {
            send(data)
            return
        }
        let isKeyframe = data[5] & PerlaLink.VideoFrameHeader.flagKeyframe != 0
        // Wire layout: [4B len][1B type][1B flags][1B seq][2B rsv][8B pts]…
        let ptsSeconds = data.count >= 17
            ? Double(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 9, as: UInt64.self).bigEndian }) / 1_000_000
            : 0

        if videoGate.shouldDrop(isKeyframe: isKeyframe) {
            screenSession?.noteVideoDrop(ptsSeconds: ptsSeconds)
            return
        }
        videoGate.willSend(bytes: data.count)
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.videoGate.didComplete(bytes: data.count)
            if self.videoGate.isCongested {
                self.screenSession?.noteVideoCongested(ptsSeconds: ptsSeconds)
            } else {
                self.screenSession?.noteVideoClean(ptsSeconds: ptsSeconds)
            }
        })
    }

    private var focusWork: Task<Void, Never>?

    private func handleFocus(_ request: PerlaLink.ScreenFocus) {
        guard let session = screenSession else { return }
        // One at a time: fitting a window takes a moment, and a late answer
        // must not undo a newer request.
        let previous = focusWork
        focusWork = Task { @MainActor [weak self] in
            await previous?.value
            let state: PerlaLink.ScreenFocusState
            if request.enabled, let width = request.width, let height = request.height, width > 0, height > 0 {
                do {
                    state = try await session.adapt(to: CGSize(width: width, height: height),
                                                    pickWindow: request.pickWindow ?? true,
                                                    windowID: request.windowID)
                } catch {
                    state = PerlaLink.ScreenFocusState(active: false, error: error.localizedDescription)
                }
            } else {
                session.endAdapt()
                state = PerlaLink.ScreenFocusState(active: false)
            }
            self?.sendFocusState(state)
        }
    }

    private func sendFocusState(_ state: PerlaLink.ScreenFocusState) {
        if let data = try? PerlaLink.encodeJSON(.screenFocusState, state) { send(data) }
    }

    func sendScreenStopped(_ reason: String) {
        if let data = try? PerlaLink.encodeJSON(.screenStop, PerlaLink.ScreenStopped(reason: reason)) { send(data) }
    }

    func clearScreenViewer() {
        isScreenViewer = false
    }

    // MARK: Stats + Tailscale path

    private var cachedPath = "unknown"
    private var lastPathProbe: TimeInterval = 0
    private var pathProbeRunning = false

    private func sendScreenStats() {
        guard let session = screenSession else { return }
        var stats = session.statsSnapshot(path: cachedPath)
        let front = NSWorkspace.shared.frontmostApplication
        stats.frontApp = front?.bundleIdentifier
        stats.frontAppName = front?.localizedName
        if let data = try? PerlaLink.encodeJSON(.screenStats, stats) { send(data) }
        refreshPathIfStale()
    }

    /// Probe at most every 15 s, only while a viewer is pinging.
    private func refreshPathIfStale() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPathProbe > 15, !pathProbeRunning else { return }
        lastPathProbe = now
        pathProbeRunning = true
        let ip = clientIP()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let path = TailscalePathProbe.probe(clientIP: ip)
            DispatchQueue.main.async {
                self?.cachedPath = path
                self?.pathProbeRunning = false
            }
        }
    }

    private func clientIP() -> String {
        guard case let .hostPort(host, _) = connection.endpoint else { return "" }
        // NWEndpoint.Host can carry a scope suffix ("100.x.y.z%en0").
        return String(describing: host).components(separatedBy: "%").first ?? ""
    }
}
