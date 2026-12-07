import Foundation
import PerlaKit

struct AgentFailure: LocalizedError {
    static let timeoutMessage = "The Mac didn't answer in time"
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The single WebSocket to the Mac agent: request/response by id, pushed
/// events, and binary terminal frames.
@MainActor
final class AgentConnection {
    var onEvent: ((Event) -> Void)?
    var onTerminalData: ((UInt32, Data) -> Void)?
    var onDisconnect: ((String) -> Void)?

    private var task: URLSessionWebSocketTask?
    private var generation = 0
    private var host = ""
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Response, Error>] = [:]
    private var pingTask: Task<Void, Never>?

    var isOpen: Bool { task != nil }

    func connect(_ pairing: Pairing) async throws -> HelloInfo {
        close()
        try open(host: pairing.host, port: pairing.port)
        guard let task else { throw AgentFailure("Not connected to your Mac") }

        let response = try await request(.hello(token: pairing.token, role: .phone, version: PDProtocol.version), timeout: 10)
        guard case .hello(let info) = response else { throw AgentFailure("Unexpected reply from the Mac") }
        startPing(task, generation: generation)
        return info
    }

    /// Trades a 6-digit pairing code for the Mac's token, on a one-off connection.
    static func redeem(code: String, host: String, port: UInt16) async throws -> String {
        let connection = AgentConnection()
        defer { connection.close() }
        try connection.open(host: host, port: port)
        do {
            guard case .token(let token) = try await connection.request(.pairWithCode(code: code), timeout: 10) else {
                throw AgentFailure("Unexpected reply from the Mac")
            }
            return token
        } catch let error as AgentFailure where error.message == "Disconnected" || error.message.contains("didn't answer") {
            throw AgentFailure("Can't reach \(host). Is the agent running and Tailscale on?")
        } catch let error as URLError {
            throw AgentFailure(explain(error, host: host))
        }
    }

    /// Plain-language reasons for the network errors people actually hit.
    static func explain(_ error: Error, host: String) -> String {
        switch (error as? URLError)?.code {
        case .cannotFindHost?, .dnsLookupFailed?:
            "Can't find \(host). Turn Tailscale on on this iPhone, check the name, or use the Mac's 100.x.y.z address."
        case .cannotConnectToHost?, .networkConnectionLost?:
            "\(host) didn't accept the connection. Is the agent running on that Mac?"
        case .timedOut?:
            "\(host) didn't answer. Is Tailscale on, on both devices?"
        case .notConnectedToInternet?:
            "This iPhone is offline."
        default:
            error.localizedDescription
        }
    }

    private func open(host: String, port: UInt16) throws {
        self.host = host
        let host = host.contains(":") ? "[\(host)]" : host
        guard let url = URL(string: "ws://\(host):\(port)") else { throw AgentFailure("Invalid host") }
        generation += 1
        let task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 32 * 1024 * 1024
        self.task = task
        task.resume()
        receiveLoop(task, generation: generation)
    }

    func close() {
        generation += 1
        pingTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        failAll(AgentFailure("Disconnected"))
    }

    /// Sends a request and waits for its response. `.error` replies throw.
    func request(_ request: Request, timeout: Double = 30) async throws -> Response {
        guard let task else { throw AgentFailure("Not connected to your Mac") }
        let id = nextID
        nextID += 1
        let data = try PDProtocol.encoder.encode(ClientFrame(id: id, request: request))

        let response: Response = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            task.send(.string(String(decoding: data, as: UTF8.self))) { error in
                guard let error else { return }
                Task { @MainActor in self.finish(id, with: .failure(error)) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                self.finish(id, with: .failure(AgentFailure(AgentFailure.timeoutMessage)))
            }
        }
        if case .error(let message) = response { throw AgentFailure(message) }
        return response
    }

    /// Fire-and-forget (id 0 replies are ignored).
    func notify(_ request: Request) {
        guard let task, let data = try? PDProtocol.encoder.encode(ClientFrame(id: 0, request: request)) else { return }
        task.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    func sendTerminal(id: UInt32, bytes: some Collection<UInt8>) {
        task?.send(.data(TerminalFrame.encode(id: id, bytes: bytes))) { _ in }
    }

    // MARK: Private

    private func receiveLoop(_ task: URLSessionWebSocketTask, generation: Int) {
        Task { @MainActor in
            while generation == self.generation {
                do {
                    switch try await task.receive() {
                    case .string(let text):
                        handle(Data(text.utf8))
                    case .data(let data):
                        if let frame = TerminalFrame.decode(data) { onTerminalData?(frame.id, frame.payload) }
                    @unknown default:
                        break
                    }
                } catch {
                    guard generation == self.generation else { return }
                    self.task = nil
                    pingTask?.cancel()
                    failAll(error)
                    onDisconnect?(Self.explain(error, host: host))
                    return
                }
            }
        }
    }

    private func handle(_ data: Data) {
        guard let frame = try? PDProtocol.decoder.decode(ServerFrame.self, from: data) else { return }
        switch frame {
        case .response(let id, let result): finish(id, with: .success(result))
        case .event(let event): onEvent?(event)
        }
    }

    private func finish(_ id: Int, with result: Result<Response, Error>) {
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    private func failAll(_ error: Error) {
        let all = pending
        pending.removeAll()
        for continuation in all.values { continuation.resume(throwing: error) }
    }

    /// Keeps NAT/Tailscale paths warm and notices dead connections quickly.
    private func startPing(_ task: URLSessionWebSocketTask, generation: Int) {
        pingTask?.cancel()
        pingTask = Task { @MainActor in
            while !Task.isCancelled, generation == self.generation {
                try? await Task.sleep(for: .seconds(20))
                task.sendPing { _ in }
            }
        }
    }
}
