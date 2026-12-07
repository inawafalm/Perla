import Foundation
import Network
import PerlaKit

/// Lets a paired device talk to herdr-core, the engine behind the Herdr app.
///
/// The device opens a TCP connection, sends one line `{"token":"…"}` and reads one line
/// back: `{"ok":true}` or `{"error":"…"}`. After that the connection is herdr-core's own
/// protocol, carried by `hc connect`, exactly as `ssh mac hc connect` would carry it.
final class CoreRelay: @unchecked Sendable {
    private let port: UInt16
    private let token: () -> String
    private let isAllowed: (NWEndpoint) -> Bool
    private let refusal: (NWEndpoint) -> String?
    private let queue = DispatchQueue(label: "perladev.core-relay")
    private var listener: NWListener?
    private var links: [UUID: Link] = [:]

    /// - Parameter token: read for each device, so a new one takes effect at once.
    init(port: UInt16, token: @escaping () -> String, isAllowed: @escaping (NWEndpoint) -> Bool,
         refusal: @escaping (NWEndpoint) -> String?) {
        self.port = port
        self.token = token
        self.isAllowed = isAllowed
        self.refusal = refusal
    }

    func start() throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [port] state in
            if case .failed(let error) = state {
                log("core relay on \(port) failed: \(error)")
                exit(1)
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    /// The address of each device joined to the engine.
    var linkedAddresses: [String] { queue.sync { links.values.filter(\.joined).compactMap(\.address) } }

    func dropConnections(keepingLoopback: Bool) {
        queue.async { [self] in
            for link in links.values where !(keepingLoopback && link.isLoopback) { link.close() }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard isAllowed(connection.endpoint) else { return connection.cancel() }
        let id = UUID()
        let link = Link(connection: connection, token: token, refusal: refusal, queue: queue) { [weak self] in
            self?.links[id] = nil
        }
        links[id] = link
        link.start()
    }

    /// Compares every byte, so timing doesn't reveal how much of a guess was right.
    static func matches(_ offered: String, _ expected: String) -> Bool {
        let a = Array(offered.utf8), b = Array(expected.utf8)
        guard a.count == b.count, !b.isEmpty else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// One device's connection, and the `hc connect` it is joined to.
private final class Link: @unchecked Sendable {
    private let connection: NWConnection
    private let token: () -> String
    private let refusal: (NWEndpoint) -> String?
    private let queue: DispatchQueue
    private let onClose: () -> Void
    private var greeting = Data()
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var closed = false

    init(connection: NWConnection, token: @escaping () -> String, refusal: @escaping (NWEndpoint) -> String?,
         queue: DispatchQueue, onClose: @escaping () -> Void) {
        self.connection = connection
        self.token = token
        self.refusal = refusal
        self.queue = queue
        self.onClose = onClose
    }

    var joined: Bool { process != nil }
    var address: String? { peerAddress(connection.endpoint) }
    var isLoopback: Bool { address.map(PeerAddress.isLoopback) ?? false }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        // A device that never says hello doesn't keep a slot.
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            if let self, self.process == nil { self.close() }
        }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty { self.handle(data) }
            if isComplete || error != nil { return self.close() }
            self.receive()
        }
    }

    private func handle(_ data: Data) {
        if let input {
            // The core reads at its own pace; a full pipe only makes this queue wait.
            do { try input.write(contentsOf: data) } catch { close() }
            return
        }
        greeting.append(data)
        guard let end = greeting.firstIndex(of: 0x0A) else {
            if greeting.count > 4096 { close() }
            return
        }
        let line = greeting[..<end]
        let rest = greeting[greeting.index(after: end)...]
        if let message = refusal(connection.endpoint) { return refuse(message) }
        struct Hello: Decodable { var token: String }
        guard let hello = try? JSONDecoder().decode(Hello.self, from: line), CoreRelay.matches(hello.token, token()) else {
            return refuse(PDProtocol.notPairedMessage)
        }
        guard let hc = Shell.which("hc") else {
            return refuse("Herdr's engine (hc) isn't installed on this Mac.")
        }
        do {
            try join(hc: hc)
        } catch {
            return refuse("Herdr's engine couldn't start: \(error.localizedDescription)")
        }
        connection.send(content: Data("{\"ok\":true}\n".utf8), completion: .contentProcessed { _ in })
        if !rest.isEmpty { handle(Data(rest)) }
    }

    private func join(hc: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: hc)
        process.arguments = ["connect"]
        process.environment = Shell.environment
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // At the end of the pipe the handler fires again at once, forever, until it's removed.
            // So remove it first: by then this link may already be gone.
            if data.isEmpty {
                handle.readabilityHandler = nil
                self?.queue.async { self?.close() }
                return
            }
            self?.connection.send(content: data, completion: .contentProcessed { _ in })
        }
        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
    }

    private func refuse(_ message: String) {
        let reply = (try? JSONEncoder().encode(["error": message])) ?? Data()
        connection.send(content: reply + Data([0x0A]), completion: .contentProcessed { [weak self] _ in
            self?.queue.async { self?.close() }
        })
    }

    func close() {
        guard !closed else { return }
        closed = true
        output?.readabilityHandler = nil
        try? output?.close()
        try? input?.close()
        // `hc connect` only carries bytes: ending it leaves the terminals running.
        process?.terminate()
        connection.cancel()
        onClose()
    }
}
