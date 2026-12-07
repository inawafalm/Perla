import Foundation

public struct HerdrError: Error, LocalizedError, Sendable {
    public var message: String
    /// The engine's own word for it, such as `not_found` or `unavailable`.
    public var kind: String?
    public var errorDescription: String? { message }
    public init(_ message: String, kind: String? = nil) {
        self.message = message
        self.kind = kind
    }
}

/// Frame kinds in the engine's framed mode.
public enum HerdrFrame: UInt8, Sendable {
    case data = 0, credit = 1, close = 2, resize = 3, focus = 4, facts = 5, automaticInput = 6
}

/// One connection to Herdr's engine: requests on channel 0, terminal bytes and events on their own channels.
/// Everything it calls back runs on its own queue.
public final class HerdrConnection: @unchecked Sendable {
    public typealias StreamHandler = (HerdrFrame, Data) -> Void

    private let transport: HerdrTransport
    private let queue = DispatchQueue(label: "herdr.connection")
    private var buffer = Data()
    private var framed = false
    private var hello: CheckedContinuation<JSON, Error>?
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var streams: [UInt32: StreamHandler] = [:]
    /// Frames that arrived before their listener: a stream can start right after its reply.
    private var early: [UInt32: [(HerdrFrame, Data)]] = [:]
    /// Channels this side closed; their last frames are dropped.
    private var closing = Set<UInt32>()
    private var closed = false
    /// Called once when the connection ends, on its queue.
    public var onClose: ((String?) -> Void)?

    public init(transport: HerdrTransport) {
        self.transport = transport
    }

    /// Opens the connection and switches it to framed mode. Returns the engine's hello.
    public func open(timeout: TimeInterval = 30) async throws -> JSON {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                self.hello = continuation
                self.transport.onData = { [weak self] data in self?.queue.async { self?.receive(data) } }
                self.transport.onClose = { [weak self] reason in self?.queue.async { self?.finish(reason) } }
                self.transport.start()
                let request: JSON = ["jsonrpc": "2.0", "id": 0, "method": "hello", "params": ["framed": true, "generation": 1]]
                self.transport.send(request.data() + Data([0x0A]))
                // A first connection can wait for the engine to start, but not forever.
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    if self.hello != nil { self.finish("This Mac's terminals took too long to answer.") }
                }
            }
        }
    }

    public func call(_ method: String, _ params: JSON = [:]) async throws -> JSON {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard !self.closed, self.framed else { return continuation.resume(throwing: HerdrError("Not connected to this Mac's terminals.")) }
                let id = self.nextID
                self.nextID += 1
                self.pending[id] = continuation
                let request: JSON = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]
                self.write(channel: 0, kind: .data, payload: request.data())
            }
        }
    }

    /// Routes a channel's frames to `handler` until the channel closes.
    public func listen(channel: UInt32, handler: @escaping StreamHandler) {
        queue.async {
            self.streams[channel] = handler
            for (kind, payload) in self.early.removeValue(forKey: channel) ?? [] {
                if kind == .close { self.streams[channel] = nil }
                handler(kind, payload)
            }
        }
    }

    public func send(channel: UInt32, kind: HerdrFrame, payload: Data) {
        queue.async { if !self.closed { self.write(channel: channel, kind: kind, payload: payload) } }
    }

    /// Ends a channel from this side.
    public func close(channel: UInt32) {
        queue.async {
            guard !self.closed else { return }
            self.streams[channel] = nil
            self.early[channel] = nil
            self.closing.insert(channel)
            self.write(channel: channel, kind: .close, payload: Data())
        }
    }

    public func close() {
        queue.async { self.finish(nil) }
    }

    // MARK: Wire

    private func write(channel: UInt32, kind: HerdrFrame, payload: Data) {
        var frame = Data(capacity: 9 + payload.count)
        withUnsafeBytes(of: channel.littleEndian) { frame.append(contentsOf: $0) }
        frame.append(kind.rawValue)
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { frame.append(contentsOf: $0) }
        frame.append(payload)
        transport.send(frame)
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        if !framed {
            guard let end = buffer.firstIndex(of: 0x0A) else { return }
            let line = buffer[..<end]
            buffer = Data(buffer[buffer.index(after: end)...])
            let reply = JSON.parse(line) ?? .null
            let waiting = hello
            hello = nil
            if !reply["error"].isNull {
                waiting?.resume(throwing: HerdrError(reply["error"]["message"].string ?? "The engine refused the connection."))
                return finish(nil)
            }
            framed = true
            waiting?.resume(returning: reply["result"])
        }
        while buffer.count >= 9 {
            let start = buffer.startIndex
            let channel = buffer.subdata(in: start..<start + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
            let kind = buffer[start + 4]
            let length = Int(buffer.subdata(in: start + 5..<start + 9).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
            guard length <= 16 * 1024 * 1024 else { return finish("The engine sent something unexpected.") }
            guard buffer.count >= 9 + length else { return }
            let payload = buffer.subdata(in: start + 9..<start + 9 + length)
            buffer = Data(buffer[(start + 9 + length)...])
            dispatch(channel: channel, kind: kind, payload: payload)
        }
    }

    private func dispatch(channel: UInt32, kind: UInt8, payload: Data) {
        // A newer engine may add frame kinds; ones this doesn't know are skipped.
        guard let kind = HerdrFrame(rawValue: kind) else { return }
        if channel == 0 {
            guard kind == .data, let message = JSON.parse(payload), let id = message["id"].int,
                let continuation = pending.removeValue(forKey: id)
            else { return }
            let error = message["error"]
            if error.isNull {
                continuation.resume(returning: message["result"])
            } else {
                continuation.resume(throwing: HerdrError(error["message"].string ?? "The request failed.", kind: error["data"]["kind"].string))
            }
            return
        }
        if closing.contains(channel) {
            if kind == .close { closing.remove(channel) }
            return
        }
        if let handler = streams[channel] {
            if kind == .close { streams[channel] = nil }
            handler(kind, payload)
        } else {
            early[channel, default: []].append((kind, payload))
        }
        // Tell the engine the bytes were taken, or it stops sending after 256 KiB.
        if kind == .data, !payload.isEmpty {
            var count = UInt32(payload.count).littleEndian
            write(channel: channel, kind: .credit, payload: Data(bytes: &count, count: 4))
        }
    }

    private func finish(_ reason: String?) {
        guard !closed else { return }
        closed = true
        transport.onData = nil
        transport.close()
        let error = HerdrError(reason ?? "The connection to this Mac's terminals closed.")
        hello?.resume(throwing: error)
        hello = nil
        for continuation in pending.values { continuation.resume(throwing: error) }
        pending = [:]
        let open = streams
        streams = [:]
        // Each stream hears the loss: the program is most likely still running.
        for handler in open.values { handler(.close, Data("{\"reason\":\"lost\"}".utf8)) }
        onClose?(reason)
    }
}
