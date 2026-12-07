import Foundation
import Network

/// A byte pipe to Herdr's engine. Callbacks arrive on any queue.
public protocol HerdrTransport: AnyObject {
    var onData: ((Data) -> Void)? { get set }
    /// Called once, with why the pipe ended when that is known.
    var onClose: ((String?) -> Void)? { get set }
    func start()
    func send(_ data: Data)
    func close()
}

/// Reaches the engine through the Perla agent on a paired Mac: one line with the pairing
/// token, one line back, then the engine's own protocol.
public final class RelayTransport: HerdrTransport, @unchecked Sendable {
    public var onData: ((Data) -> Void)?
    public var onClose: ((String?) -> Void)?
    private let connection: NWConnection
    private let token: String
    private let queue = DispatchQueue(label: "herdr.relay")
    private var greeting: Data? = Data()
    private var isGreeted = false
    private var waiting: [Data] = []
    private var closed = false

    public init(host: String, port: UInt16, token: String) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.connectionTimeout = 10
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: NWParameters(tls: nil, tcp: tcp))
        self.token = token
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let hello = (try? JSONEncoder().encode(["token": self.token])) ?? Data()
                self.connection.send(content: hello + Data([0x0A]), completion: .contentProcessed { _ in })
                self.isGreeted = true
                let waiting = self.waiting
                self.waiting = []
                for data in waiting { self.transmit(data) }
                self.receive()
            case .failed(let error): self.finish(error.localizedDescription)
            case .waiting(let error): self.finish(error.localizedDescription)
            case .cancelled: self.finish(nil)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty { self.handle(data) }
            if isComplete || error != nil { return self.finish(error?.localizedDescription) }
            self.receive()
        }
    }

    private func handle(_ data: Data) {
        guard var pending = greeting else { onData?(data); return }
        pending.append(data)
        guard let end = pending.firstIndex(of: 0x0A) else {
            greeting = pending
            if pending.count > 4096 { finish("This Mac sent something unexpected.") }
            return
        }
        let reply = JSON.parse(pending[..<end]) ?? .null
        if reply["ok"].bool != true {
            return finish(reply["error"].string ?? "This Mac refused the connection.")
        }
        greeting = nil
        let rest = pending[pending.index(after: end)...]
        if !rest.isEmpty { onData?(Data(rest)) }
    }

    public func send(_ data: Data) {
        queue.async {
            // The pairing line has to reach the Mac first.
            if self.isGreeted { self.transmit(data) } else { self.waiting.append(data) }
        }
    }

    private func transmit(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error { self?.queue.async { self?.finish(error.localizedDescription) } }
        })
    }

    public func close() { queue.async { self.finish(nil) } }

    private func finish(_ reason: String?) {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose?(reason)
    }
}

#if os(macOS)
/// Runs `hc connect` directly. For tests and tools on the Mac itself.
public final class ProcessTransport: HerdrTransport, @unchecked Sendable {
    public var onData: ((Data) -> Void)?
    public var onClose: ((String?) -> Void)?
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var closed = false
    private let lock = NSLock()

    public init(hc: String, environment: [String: String]) {
        process.executableURL = URL(fileURLWithPath: hc)
        process.arguments = ["connect"]
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
    }

    public func start() {
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                self?.finish("The engine closed the connection.")
            } else {
                self?.onData?(data)
            }
        }
        do { try process.run() } catch { finish(error.localizedDescription) }
    }

    public func send(_ data: Data) { try? input.fileHandleForWriting.write(contentsOf: data) }

    public func close() { finish(nil) }

    private func finish(_ reason: String?) {
        lock.lock()
        let first = !closed
        closed = true
        lock.unlock()
        guard first else { return }
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        onClose?(reason)
    }
}
#endif
