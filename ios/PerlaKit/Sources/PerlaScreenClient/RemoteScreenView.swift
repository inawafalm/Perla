#if os(iOS)
import Network
import SwiftUI

// Glue that lets PerlaTUI's screen viewer run inside Perla Dev. The viewer
// files are kept as-is; these are the two app types they expect, cut down to
// what the viewer reads, plus a public entry view.

/// The Mac the viewer streams from.
struct PerlaMachine: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var host: String
    var port: Int
    var linkToken: String?
}

/// Colors the viewer uses.
enum PerlaTheme {
    static let accent = Color.orange
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.7)
    static let textTertiary = Color.white.opacity(0.45)
}

/// Full-screen remote desktop for the paired Mac: lists its displays, then
/// streams the main one.
/// A window open on the Mac, for the viewer's window switcher.
public struct ScreenWindowChoice: Identifiable, Sendable {
    public var id: UInt32
    public var app: String
    public var title: String?
    public var thumbnail: Data?
    public var icon: Data?

    public init(id: UInt32, app: String, title: String?, thumbnail: Data?, icon: Data?) {
        self.id = id
        self.app = app
        self.title = title
        self.thumbnail = thumbnail
        self.icon = icon
    }
}

public struct RemoteScreenView: View {
    private let machine: PerlaMachine
    private let onLeave: () -> Void
    private let window: UInt32?
    private let loadWindows: (() async throws -> [ScreenWindowChoice])?
    private let modernChrome: Bool
    private let onEnableControl: (() -> Void)?
    @State private var displays: [PerlaLink.ScreenDisplayInfo]?
    @State private var error: String?

    /// - Parameters:
    ///   - window: open straight into this window (CGWindowID), fitted to the screen.
    ///   - loadWindows: the Mac's open windows, for the in-viewer switcher.
    ///   - modernChrome: Modern's controls, back and a menu on top and the rest at the bottom.
    ///   - onEnableControl: opens the Mac's Accessibility setting, offered while the stream is view only.
    public init(name: String, host: String, port: UInt16, token: String, window: UInt32? = nil,
                loadWindows: (() async throws -> [ScreenWindowChoice])? = nil, modernChrome: Bool = false,
                onEnableControl: (() -> Void)? = nil, onLeave: @escaping () -> Void) {
        machine = PerlaMachine(name: name, host: host, port: Int(port), linkToken: token)
        self.window = window
        self.loadWindows = loadWindows
        self.modernChrome = modernChrome
        self.onEnableControl = onEnableControl
        self.onLeave = onLeave
    }

    public var body: some View {
        Group {
            if let displays, !displays.isEmpty {
                ScreenViewerView(machine: machine, displays: displays, initialWindow: window,
                                 loadWindows: loadWindows, modernChrome: modernChrome,
                                 onEnableControl: onEnableControl, onLeave: onLeave)
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 16) {
                        if let error {
                            Image(systemName: "display.trianglebadge.exclamationmark")
                                .font(.largeTitle)
                                .foregroundStyle(PerlaTheme.textSecondary)
                            Text(error)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(PerlaTheme.textSecondary)
                            HStack {
                                Button("Close", action: onLeave).buttonStyle(.bordered)
                                Button("Try Again") { Task { await load() } }.buttonStyle(.borderedProminent)
                            }
                            .tint(PerlaTheme.accent)
                        } else {
                            ProgressView().tint(.white)
                            Text("Looking for \(machine.name)'s displays…")
                                .foregroundStyle(PerlaTheme.textSecondary)
                        }
                    }
                    .padding(32)
                }
                .task { await load() }
            }
        }
    }

    private func load() async {
        error = nil
        do {
            let list = try await ScreenDisplayProbe.query(host: machine.host, port: UInt16(machine.port),
                                                          token: machine.linkToken ?? "")
            if list.isEmpty { error = "Your Mac has no screen to show. Update and restart the Perla agent on the Mac — it can wake the display or add a virtual screen when the lid is closed." } else { displays = list }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ScreenProbeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// One-shot connection: hello → screenQuery → screenInfo.
nonisolated final class ScreenDisplayProbe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "perla.screen.probe")
    private let unframer = PerlaLink.Unframer()
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<[PerlaLink.ScreenDisplayInfo], Error>?

    static func query(host: String, port: UInt16, token: String) async throws -> [PerlaLink.ScreenDisplayInfo] {
        let probe = ScreenDisplayProbe()
        return try await withCheckedThrowingContinuation { continuation in
            probe.queue.async { probe.start(host: host, port: port, token: token, continuation: continuation) }
        }
    }

    private func start(host: String, port: UInt16, token: String,
                       continuation: CheckedContinuation<[PerlaLink.ScreenDisplayInfo], Error>) {
        self.continuation = continuation
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!,
                                using: NWParameters(tls: nil, tcp: tcp))
        connection = conn
        conn.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                let hello = PerlaLink.Hello(v: PerlaLink.protocolVersion, device: "Perla Dev", token: token)
                if let data = try? PerlaLink.encodeJSON(.hello, hello) {
                    conn.send(content: data, completion: .contentProcessed { _ in })
                }
                receive()
            case .failed(let error):
                finish(.failure(ScreenProbeError(message: "Can't reach the Mac's screen service: \(error.localizedDescription)")))
            default:
                break
            }
        }
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 8) { [self] in
            finish(.failure(ScreenProbeError(message: "The Mac's screen service didn't answer. Is the agent up to date and running?")))
        }
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if let data {
                for (type, payload) in unframer.append(data) { handle(type, payload) }
            }
            if isComplete || error != nil {
                finish(.failure(ScreenProbeError(message: "The Mac closed the connection.")))
            } else if continuation != nil {
                receive()
            }
        }
    }

    private func handle(_ type: PerlaLink.FrameType, _ payload: Data) {
        switch type {
        case .helloAck:
            guard let ack = try? JSONDecoder().decode(PerlaLink.HelloAck.self, from: payload), ack.ok else {
                finish(.failure(ScreenProbeError(message: "The Mac rejected the pairing token.")))
                return
            }
            connection?.send(content: PerlaLink.encode(type: .screenQuery), completion: .contentProcessed { _ in })
        case .screenInfo:
            let info = try? JSONDecoder().decode(PerlaLink.ScreenInfo.self, from: payload)
            finish(.success(info?.displays ?? []))
        default:
            break
        }
    }

    private func finish(_ result: Result<[PerlaLink.ScreenDisplayInfo], Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
        connection?.cancel()
        connection = nil
    }
}
#endif
