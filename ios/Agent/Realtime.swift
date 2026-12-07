import Foundation
import PerlaKit

/// A line to a provider's realtime voice API (OpenAI's, or xAI's, which uses the same events):
/// JSON events both ways over a WebSocket. What arrives is handed over on `queue`.
final class RealtimeLink: @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var closed = false
    /// On `queue`.
    var onEvent: ((JSON) -> Void)?
    /// On `queue`, once, with why when it wasn't closed from here.
    var onClose: ((String?) -> Void)?

    private static let session = URLSession(configuration: .ephemeral)

    init(url: URL, key: String, queue: DispatchQueue) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        task = Self.session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        self.queue = queue
    }

    func open() {
        task.resume()
        receive()
    }

    func send(_ event: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        task.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    /// Marks the line closed, and says whether this was the call that closed it.
    private func shut() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if closed { return false }
        closed = true
        return true
    }

    func close() {
        guard shut() else { return }
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let data: Data? = switch message {
                case .string(let text): Data(text.utf8)
                case .data(let data): data
                @unknown default: nil
                }
                if let event = data.flatMap(JSON.parse) { queue.async { self.onEvent?(event) } }
                receive()
            case .failure(let error):
                // Closed from here, it's no news.
                guard shut() else { return }
                queue.async { self.onClose?(error.localizedDescription) }
            }
        }
    }
}

/// How a provider's realtime API is reached and spoken to.
struct RealtimeRoute {
    enum Style {
        /// OpenAI: the session is `type: realtime`, with voice and turn taking under `audio`.
        case openAI
        /// xAI: the same events, with voice and turn taking at the session's top.
        case xAI
    }

    var provider: String
    var style: Style
    var url: URL
    var key: String
    var voice: String

    /// The sound of a call both ways: 16-bit samples at 24 kHz, as the phone sends and plays them.
    private static let pcm: [String: Any] = ["type": "audio/pcm", "rate": CallAudio.rate]

    /// The event that sets a session up. `listens` is false for only saying something.
    func setup(instructions: String, tools: [[String: Any]], listens: Bool, transcribes: Bool) -> [String: Any] {
        var session: [String: Any] = ["instructions": instructions]
        if !tools.isEmpty { session["tools"] = tools }
        switch style {
        case .openAI:
            var input: [String: Any] = ["format": Self.pcm, "turn_detection": listens ? ["type": "semantic_vad"] : NSNull()]
            // What you said, written down, so the chat keeps both sides of a call.
            if listens, transcribes { input["transcription"] = ["model": "gpt-4o-mini-transcribe"] }
            session["type"] = "realtime"
            session["output_modalities"] = ["audio"]
            session["audio"] = ["input": input, "output": ["format": Self.pcm, "voice": voice]]
            if !tools.isEmpty { session["tool_choice"] = "auto" }
        case .xAI:
            session["voice"] = voice
            session["turn_detection"] = listens ? ["type": "server_vad"] : NSNull()
            session["audio"] = ["input": ["format": Self.pcm], "output": ["format": Self.pcm]]
        }
        return ["type": "session.update", "session": session]
    }

    static func text(_ text: String) -> [String: Any] {
        ["type": "conversation.item.create",
         "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]]
    }
}

enum Realtime {
    /// Sound from a realtime event, under either name the providers use for it.
    static func audio(in event: JSON) -> Data? {
        guard ["response.output_audio.delta", "response.audio.delta"].contains(event["type"].string ?? "") else { return nil }
        return event["delta"].string.flatMap { Data(base64Encoded: $0) }
    }

    static func problem(in event: JSON) -> String? {
        guard event["type"].string == "error" else { return nil }
        return event["error"]["message"].string ?? event["message"].string ?? "The voice service reported an error."
    }

    /// Words said by a realtime voice model, as a WAV file. The model is told to read, not to answer.
    static func say(_ text: String, over route: RealtimeRoute, name: String) async throws -> Data {
        let queue = DispatchQueue(label: "perladev.realtime.say")
        let link = RealtimeLink(url: route.url, key: route.key, queue: queue)
        let reading = "You are a voice reading a message aloud. Say the user's text exactly as it is written, in the language it is written in. Don't answer it, don't comment on it, and don't add or leave out a word."
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            var sound = Data()
            var finished = false
            let finish: (Result<Data, Error>) -> Void = { result in
                guard !finished else { return }
                finished = true
                link.close()
                done.resume(with: result)
            }
            link.onEvent = { event in
                if let chunk = audio(in: event) { sound.append(chunk) }
                if let problem = problem(in: event) { finish(.failure(AgentError("\(name) said: \(problem)"))) }
                if event["type"].string == "response.done" {
                    finish(sound.count > 2000 ? .success(wav(sound)) : .failure(AgentError("\(name) sent back no audio.")))
                }
            }
            link.onClose = { reason in
                finish(.failure(AgentError("\(name) couldn't be reached." + (reason.map { " \($0)" } ?? ""))))
            }
            link.open()
            link.send(route.setup(instructions: reading, tools: [], listens: false, transcribes: false))
            link.send(RealtimeRoute.text(text))
            link.send(["type": "response.create"])
            queue.asyncAfter(deadline: .now() + 90) { finish(.failure(AgentError("\(name) took too long to answer."))) }
        }
    }

    /// 16-bit, one channel, 24 kHz samples with the header that makes them a file.
    static func wav(_ samples: Data) -> Data {
        var file = Data()
        let rate = UInt32(CallAudio.rate)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        file.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples.count))
        file.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(rate); put(rate * 2); put(UInt16(2)); put(UInt16(16))
        file.append(contentsOf: Array("data".utf8)); put(UInt32(samples.count))
        file.append(samples)
        return file
    }
}
