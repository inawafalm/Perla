#if os(iOS)
import Foundation
import Network

/// The dedicated screen channel: a second authenticated TCP connection to the
/// same Mac listener that carries video down and input events up. Deliberately
/// NOT PerlaLinkClient — that class hops every read onto the main actor and
/// its unframer is O(n) per frame; this one lives entirely on a dedicated
/// video queue and only status changes touch the main actor.
///
/// @unchecked Sendable is justified solely by queue confinement: every
/// mutable field is touched on `videoQueue` only.
nonisolated final class ScreenLinkConnection: @unchecked Sendable {
    enum Event: Sendable {
        case connecting
        case started(PerlaLink.ScreenStarted)
        /// Host ended the stream with a reason ("replaced", "captureFailed"…).
        case stopped(String)
        /// Transport died (network drop, Mac gone) — reconnectable.
        case failed(String)
    }

    let videoQueue = DispatchQueue(label: "perla.screen.video", qos: .userInteractive)

    /// Video callbacks fire ON the video queue (the decoder is same-queue).
    var onVideoConfig: ((PerlaLink.VideoConfig) -> Void)?
    var onVideoFrame: ((_ flags: UInt8, _ configSeq: UInt8, _ ptsMicros: UInt64, _ payload: Data) -> Void)?
    /// Echoed ping payload, on the video queue (caller computes RTT).
    var onPong: ((Data) -> Void)?
    /// Host pipeline stats, on the video queue (rides the pong cadence).
    var onScreenStats: ((PerlaLink.ScreenStats) -> Void)?
    /// Adapt answers, on the video queue.
    var onFocusState: ((PerlaLink.ScreenFocusState) -> Void)?
    /// The Mac's sound, one Opus packet at a time, on the video queue.
    var onAudioFrame: ((Data) -> Void)?
    /// Lifecycle events hop to the main actor.
    var onEvent: (@MainActor (Event) -> Void)?

    private let host: String
    private let port: UInt16
    private let token: String
    private let start: PerlaLink.ScreenStart

    private var connection: NWConnection?
    private var frameBuffer = ScreenFrameBuffer()
    private var authenticated = false
    private var streamActive = false
    private var closed = false

    init(host: String, port: UInt16, token: String, start: PerlaLink.ScreenStart) {
        self.host = host
        self.port = port
        self.token = token
        self.start = start
    }

    func connect() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = true
        // Marks egress (input events up) as interactive video: DSCP AF41 on
        // the wire, WMM AC_VI on Wi-Fi. This socket shares the air with the
        // iPad's bulk traffic, and a pointer move queued behind a background
        // upload is a visible stutter.
        params.serviceClass = .interactiveVideo

        let conn = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: PerlaLink.defaultPort),
            using: params
        )
        connection = conn
        emit(.connecting)

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            // Handler runs on videoQueue (conn started there).
            switch state {
            case .ready:
                self.sendHello()
                self.receiveLoop()
            case .failed(let err):
                self.fail("connect failed: \(err.localizedDescription)")
            case .cancelled:
                if !self.closed {
                    self.fail("connection cancelled")
                }
            default:
                break
            }
        }
        conn.start(queue: videoQueue)

        // Handshake timeout: connected-but-silent hosts should surface as a
        // failure, not an infinite spinner.
        videoQueue.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, !self.streamActive, !self.closed else { return }
            self.fail("timed out waiting for the Mac")
        }
    }

    /// Graceful stop: tells the host (immediate encoder teardown, no grace),
    /// then closes. Safe to call from any queue/actor.
    func stop() {
        videoQueue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.closed = true
            guard let conn = self.connection else { return }
            self.connection = nil
            // Cancel only after the stop frame flushed — cancelling in the
            // same beat drops it, and the Mac would burn the 5 s grace
            // instead of tearing down now. Deadline in case the path is dead.
            conn.send(content: PerlaLink.encode(type: .screenStop), completion: .contentProcessed { _ in
                conn.cancel()
            })
            self.videoQueue.asyncAfter(deadline: .now() + 0.5) {
                conn.cancel()
            }
        }
    }

    /// Callable from the main actor (NWConnection.send is thread-safe).
    func requestKeyframe() {
        guard !closedFlagRelaxed() else { return }
        connection?.send(content: PerlaLink.encode(type: .keyframeRequest),
                         completion: .contentProcessed { _ in })
    }

    func sendInput(_ event: PerlaLink.ScreenInputEvent) {
        guard let data = try? PerlaLink.encodeJSON(.screenInput, event) else { return }
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    func sendFocus(_ focus: PerlaLink.ScreenFocus) {
        guard let data = try? PerlaLink.encodeJSON(.screenFocus, focus) else { return }
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    /// The Mac's sound on or off. An older Mac skips it and sends none.
    func sendAudio(_ on: Bool) {
        guard let data = try? PerlaLink.encodeJSON(.screenAudio, PerlaLink.ScreenAudio(on: on)) else { return }
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    func sendPing(_ payload: Data) {
        connection?.send(content: PerlaLink.encode(type: .ping, payload: payload),
                         completion: .contentProcessed { _ in })
    }

    /// Hands the host the RTT we just measured (delay-gradient congestion
    /// input). Fire-and-forget: a lost report just means one missing sample.
    /// Old hosts skip the unknown frame type, so this needs no capability gate.
    func sendRTTReport(_ ms: Double) {
        guard let data = try? PerlaLink.encodeJSON(.rttReport, PerlaLink.RTTReport(rttMs: ms)) else { return }
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: - videoQueue internals

    private func sendHello() {
        let hello = PerlaLink.Hello(v: PerlaLink.protocolVersion, device: "iPad Screen", token: token)
        if let data = try? PerlaLink.encodeJSON(.hello, hello) {
            sendFrame(data)
        }
    }

    private func sendFrame(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                for (type, payload) in self.frameBuffer.append(data) {
                    self.handle(type: type, payload: payload)
                }
            }
            if isComplete || error != nil {
                if !self.closed {
                    self.fail(error.map { "connection lost: \($0.localizedDescription)" } ?? "connection closed")
                }
                return
            }
            self.receiveLoop()
        }
    }

    private func handle(type: PerlaLink.FrameType, payload: Data) {
        switch type {
        case .helloAck:
            guard let ack = try? JSONDecoder().decode(PerlaLink.HelloAck.self, from: payload) else { return }
            if ack.ok {
                authenticated = true
                if let data = try? PerlaLink.encodeJSON(.screenStart, start) {
                    sendFrame(data)
                }
            } else {
                fail(ack.error ?? "pair rejected")
            }
        case .screenStarted:
            guard let started = try? JSONDecoder().decode(PerlaLink.ScreenStarted.self, from: payload) else { return }
            if started.ok {
                streamActive = true
                emit(.started(started))
            } else {
                fail(started.error ?? "the Mac couldn't start streaming")
            }
        case .videoConfig:
            guard let config = try? JSONDecoder().decode(PerlaLink.VideoConfig.self, from: payload) else { return }
            onVideoConfig?(config)
        case .videoFrame:
            guard let header = PerlaLink.VideoFrameHeader.unpack(payload) else { return }
            let au = payload.subdata(in: header.payloadRange)
            onVideoFrame?(header.flags, header.configSeq, header.ptsMicros, au)
        case .audioFrame:
            onAudioFrame?(payload)
        case .pong:
            onPong?(payload)
        case .screenStats:
            if let stats = try? JSONDecoder().decode(PerlaLink.ScreenStats.self, from: payload) {
                onScreenStats?(stats)
            }
        case .screenFocusState:
            if let state = try? JSONDecoder().decode(PerlaLink.ScreenFocusState.self, from: payload) {
                onFocusState?(state)
            }
        case .screenStop:
            let stopped = (try? JSONDecoder().decode(PerlaLink.ScreenStopped.self, from: payload))
                ?? PerlaLink.ScreenStopped(reason: "hostStopped")
            closed = true
            connection?.cancel()
            connection = nil
            emit(.stopped(stopped.reason))
        default:
            break
        }
    }

    private func fail(_ message: String) {
        guard !closed else { return }
        closed = true
        connection?.cancel()
        connection = nil
        emit(.failed(message))
    }

    private func emit(_ event: Event) {
        guard let onEvent else { return }
        Task { @MainActor in onEvent(event) }
    }

    /// Racy-but-safe fast path for send guards: worst case a frame is sent
    /// into a dying connection, which NWConnection tolerates.
    private func closedFlagRelaxed() -> Bool { closed }
}
#endif
