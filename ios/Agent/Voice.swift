import AVFoundation
import Foundation
import PerlaKit

/// Voices for bots, from providers reached with your own API keys. The keys live in
/// ~/.perladev/voice.json, readable only by you, and never go back to a phone or into a log.
enum Voice {
    /// One provider's settings as saved.
    struct Entry: Codable, Equatable {
        var key: String?
        var baseURL: String?
        var model: String?
    }

    /// What's known about each provider: its name, where its API is, the model used unless you choose
    /// another, and whether it can list its voices.
    private struct Kind {
        var id: String
        var name: String
        var baseURL: String?
        var model: String
        var lists = true
        /// Its speech models as its documentation had them on 2026-11-17, best first: what's offered
        /// before there's a key to ask the provider with, and the order its own list is shown in.
        var known: [VoiceInfo] = []
        var note: String?
    }

    private static let kinds = [
        Kind(id: "elevenlabs", name: "ElevenLabs", baseURL: "https://api.elevenlabs.io", model: "eleven_v4", known: [
            VoiceInfo(id: "eleven_v4", name: "Eleven v4", detail: "Newest, the most lifelike and expressive"),
            VoiceInfo(id: "eleven_v4_turbo", name: "Eleven v4 Turbo", detail: "Newest, made to answer fast"),
            VoiceInfo(id: "eleven_v3", name: "Eleven v3", detail: "Earlier generation, dramatic delivery"),
            VoiceInfo(id: "eleven_multilingual_v2", name: "Eleven Multilingual v2", detail: "Earlier generation, steady over long text, 29 languages"),
            VoiceInfo(id: "eleven_flash_v2_5", name: "Eleven Flash v2.5", detail: "Cheapest and quick, 32 languages"),
        ]),
        Kind(id: "openai", name: "OpenAI", baseURL: "https://api.openai.com/v1", model: "gpt-realtime-2.1-mini", known: [
            VoiceInfo(id: "gpt-realtime-2.1-mini", name: "GPT Realtime 2.1 mini", detail: "Newest, quick and cheaper. Also used for live calls"),
            VoiceInfo(id: "gpt-realtime-2.1", name: "GPT Realtime 2.1", detail: "Newest, the most natural. Also used for live calls"),
            VoiceInfo(id: "gpt-4o-mini-tts", name: "GPT-4o mini TTS", detail: "Older speech model, retired January 6, 2027"),
            VoiceInfo(id: "tts-1-hd", name: "TTS-1 HD", detail: "Older speech model, retired January 6, 2027"),
            VoiceInfo(id: "tts-1", name: "TTS-1", detail: "Older speech model, retired January 6, 2027"),
        ], note: "The Realtime models read a bot's messages aloud and are what a live call with it uses."),
        Kind(id: "xai", name: "xAI (Grok)", baseURL: "https://api.x.ai/v1", model: "",
             note: "xAI has one speech model, Grok's own, so there's none to choose. A live call uses Grok's newest voice model."),
        // Anything that answers OpenAI's /audio/speech: you say where it is, its model, and name a voice by its id.
        Kind(id: "custom", name: "OpenAI-Compatible", baseURL: nil, model: "", lists: false),
    ]

    /// OpenAI's voices, which it has no request to list: the two it recommends first. Its Realtime
    /// models have these ten; its older speech models have three more.
    private static let openAIVoices = ["marin", "cedar", "alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse"]
    private static let olderOpenAIVoices = ["fable", "nova", "onyx"]

    /// A model that's spoken to over the Realtime API, not the speech one.
    private static func isRealtime(_ model: String) -> Bool { model.lowercased().contains("realtime") }

    private static let file = AgentConfig.directory.appendingPathComponent("voice.json")
    private static let lock = NSLock()

    private static func load() -> [String: Entry] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    private static func save(_ entries: [String: Entry]) throws {
        _ = try AgentConfig.loadOrCreate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: Providers

    static func providers() -> [VoiceProvider] {
        let saved = lock.withLock { load() }
        return kinds.map { kind in
            let entry = saved[kind.id]
            let key = entry?.key ?? ""
            return VoiceProvider(id: kind.id, name: kind.name, hasKey: !key.isEmpty,
                                 keyHint: key.count >= 8 ? "…" + key.suffix(4) : nil,
                                 baseURL: entry?.baseURL, model: entry?.model, defaultModel: kind.model,
                                 needsBaseURL: kind.baseURL == nil, listsVoices: kind.lists, note: kind.note)
        }
    }

    /// A nil field stays as it is. An empty one goes back to the provider's usual, and an empty key removes the key.
    static func set(_ provider: String, key: String?, baseURL: String?, model: String?) throws {
        guard kinds.contains(where: { $0.id == provider }) else { throw AgentError("This Mac doesn't know a voice provider called \(provider).") }
        try lock.withLock {
            var entries = load()
            var entry = entries[provider] ?? Entry()
            let clean: (String) -> String? = { text in
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            if let key { entry.key = clean(key) }
            if let baseURL { entry.baseURL = clean(baseURL).map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 } }
            if let model { entry.model = clean(model) }
            entries[provider] = entry == Entry() ? nil : entry
            try save(entries)
        }
        log("voice: \(provider) \(key.map { $0.isEmpty ? "key removed" : "key saved" } ?? "settings saved")")
    }

    /// A provider ready to be asked: its key, where it is, and its model.
    private static func ready(_ provider: String) throws -> (kind: Kind, key: String, base: String, model: String) {
        guard let kind = kinds.first(where: { $0.id == provider }) else { throw AgentError("This Mac doesn't know a voice provider called \(provider).") }
        let entry = lock.withLock { load()[provider] } ?? Entry()
        guard let key = entry.key, !key.isEmpty else { throw AgentError("\(kind.name) has no API key on this Mac yet. Add one in Settings ▸ Voices.") }
        guard let base = entry.baseURL ?? kind.baseURL else { throw AgentError("\(kind.name) needs to know where its API is. Add its address in Settings ▸ Voices.") }
        return (kind, key, base, entry.model ?? kind.model)
    }

    // MARK: Asking a provider

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration)
    }()

    /// Sends a request and gives the body back. A refusal is said in the provider's own words, as far as they can be read.
    private static func send(_ request: URLRequest, to name: String) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AgentError("\(name) couldn't be reached. \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let said = JSON.parse(data)
            let reason = said?["error"]["message"].string ?? said?["detail"]["message"].string ?? said?["detail"].string
                ?? said?["error"].string ?? said?["message"].string
            if status == 401 || status == 403 { throw AgentError("\(name) refused the API key." + (reason.map { " \($0)" } ?? "")) }
            throw AgentError("\(name) answered \(status)." + (reason.map { " \($0)" } ?? ""))
        }
        return data
    }

    private static func request(_ url: String, name: String) throws -> URLRequest {
        guard let url = URL(string: url) else { throw AgentError("\(name)'s address isn't one: \(url)") }
        return URLRequest(url: url)
    }

    /// The voices a provider offers, by name.
    static func voices(_ provider: String) async throws -> [VoiceInfo] {
        let (kind, key, base, model) = try ready(provider)
        switch kind.id {
        case "openai":
            let names = openAIVoices + (isRealtime(model) ? [] : olderOpenAIVoices)
            return names.map { VoiceInfo(id: $0, name: $0.prefix(1).uppercased() + $0.dropFirst(),
                                         detail: ["marin", "cedar"].contains($0) ? "The ones OpenAI recommends" : nil) }
        case "elevenlabs":
            var request = try request("\(base)/v1/voices", name: kind.name)
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            let found = JSON.parse(try await send(request, to: kind.name))?["voices"].array ?? []
            return found.compactMap { voice in
                guard let id = voice["voice_id"].string else { return nil }
                // What a person would choose by: gender, age, accent, what it's good for.
                let labels = ["gender", "age", "accent", "use_case"].compactMap { voice["labels"][$0].string }
                return VoiceInfo(id: id, name: voice["name"].string ?? id, detail: labels.isEmpty ? nil : labels.joined(separator: " · "))
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "xai":
            var request = try request("\(base)/tts/voices", name: kind.name)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let found = JSON.parse(try await send(request, to: kind.name))?["voices"].array ?? []
            return found.compactMap { voice in
                guard let id = voice["voice_id"].string else { return nil }
                return VoiceInfo(id: id, name: voice["name"].string ?? id, detail: voice["description"].string)
            }
        default:
            return []
        }
    }

    /// A provider's speech models to choose from. With a key they're the ones the provider itself lists
    /// that day, so a new one shows up the day it's added; the known ones come first, in their order.
    /// Without a key, or when the provider can't be asked, they're the known ones. xAI has one and takes no choice.
    static func models(_ provider: String) async throws -> [VoiceInfo] {
        guard let kind = kinds.first(where: { $0.id == provider }) else { throw AgentError("This Mac doesn't know a voice provider called \(provider).") }
        guard kind.id != "xai", let (_, key, base, _) = try? ready(provider) else { return kind.known }
        var listed: [VoiceInfo] = []
        do {
            if kind.id == "elevenlabs" {
                var request = try request("\(base)/v1/models", name: kind.name)
                request.setValue(key, forHTTPHeaderField: "xi-api-key")
                let found = JSON.parse(try await send(request, to: kind.name))?.array ?? []
                listed = found.compactMap { model in
                    guard let id = model["model_id"].string, model["can_do_text_to_speech"].bool != false else { return nil }
                    return VoiceInfo(id: id, name: model["name"].string ?? id, detail: model["description"].string.map(sentence))
                }
            } else {
                var request = try request("\(base)/models", name: kind.name)
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                let ids = (JSON.parse(try await send(request, to: kind.name))?["data"].array ?? []).compactMap { $0["id"].string }
                // A provider lists every model it has; the ones that speak say so in their names.
                let speaking = ids.filter { id in ["tts", "speech", "voice", "audio"].contains { id.lowercased().contains($0) } }
                // OpenAI's own list is long, so there only the ones that speak: its Realtime models, which
                // aren't for writing things down, and its speech ones. Elsewhere a name may say nothing, so all of them.
                let openAI = ids.filter { id in
                    let id = id.lowercased()
                    return id.contains("tts") || (id.contains("realtime") && !id.contains("transcribe") && !id.contains("whisper"))
                }
                let shown = kind.id == "openai" ? openAI : speaking.isEmpty ? ids : speaking
                listed = shown.sorted { $0.localizedStandardCompare($1) == .orderedDescending }.map { VoiceInfo(id: $0, name: $0) }
            }
        } catch {
            return kind.known
        }
        guard !listed.isEmpty else { return kind.known }
        // The known ones first, as described here; then whatever else the provider has.
        let order = Dictionary(uniqueKeysWithValues: kind.known.enumerated().map { ($1.id, $0) })
        let described = listed.filter { order[$0.id] != nil }.sorted { order[$0.id]! < order[$1.id]! }
            .map { model in kind.known.first { $0.id == model.id } ?? model }
        return described + listed.filter { order[$0.id] == nil }
    }

    /// A description's first sentence: enough to tell models apart in a list.
    private static func sentence(_ text: String) -> String {
        let first = text.split(separator: ".", maxSplits: 1).first.map(String.init) ?? text
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A voice for a bot that hasn't been given one: the first provider with a key, and a voice of its.
    private static func anyVoice() async throws -> BotVoiceChoice {
        if (try? ready("openai")) != nil { return BotVoiceChoice(provider: "openai", id: "marin", name: "Marin") }
        if (try? ready("xai")) != nil { return BotVoiceChoice(provider: "xai", id: "eve", name: "Eve") }
        if (try? ready("elevenlabs")) != nil, let first = try await voices("elevenlabs").first {
            return BotVoiceChoice(provider: "elevenlabs", id: first.id, name: first.name)
        }
        throw AgentError("No voice provider has a key yet. Add one in Settings ▸ Voices.")
    }

    /// A voice message: the words said in the bot's voice, or in a provider's usual one when it has
    /// none, and how long that is.
    static func message(_ text: String, in voice: BotVoiceChoice?) async throws -> (data: Data, seconds: Double) {
        let choice: BotVoiceChoice
        if let voice { choice = voice } else { choice = try await anyVoice() }
        let sound = try await speak(text, in: choice)
        // From the sound itself; from the words, about as fast as people talk, when it can't be read.
        let length = (try? AVAudioPlayer(data: sound))?.duration ?? 0
        let words = Double(text.split(whereSeparator: \.isWhitespace).count)
        return (sound, length > 0.2 ? length : max(1, words / 2.6))
    }

    // MARK: Writing down what was said

    /// The providers that can write down a recording, in the order they're tried.
    private static let listeners = ["openai", "elevenlabs"]

    /// Some provider here can write down a voice note.
    static var canTranscribe: Bool { listeners.contains { (try? ready($0)) != nil } }

    /// What was said in a recording, in whatever language it was said, by the first provider with
    /// a key that manages it.
    static func transcribe(_ audio: Data) async throws -> String {
        var problem: Error = AgentError("No voice provider here can write down a voice note.")
        for provider in listeners {
            guard let (kind, key, base, _) = try? ready(provider) else { continue }
            // Each provider's models for this, the better first; an account may not have the first.
            let models = kind.id == "openai" ? ["gpt-4o-mini-transcribe", "whisper-1"] : ["scribe_v2", "scribe_v1"]
            for model in models {
                do {
                    var request = try request(kind.id == "openai" ? "\(base)/audio/transcriptions" : "\(base)/v1/speech-to-text", name: kind.name)
                    if kind.id == "openai" {
                        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                    } else {
                        request.setValue(key, forHTTPHeaderField: "xi-api-key")
                    }
                    let boundary = "perla-\(UUID().uuidString)"
                    var body = Data()
                    let part: (String, String?, Data) -> Void = { name, file, content in
                        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"".utf8))
                        if let file { body.append(Data("; filename=\"\(file)\"\r\nContent-Type: audio/mp4".utf8)) }
                        body.append(Data("\r\n\r\n".utf8))
                        body.append(content)
                        body.append(Data("\r\n".utf8))
                    }
                    part(kind.id == "openai" ? "model" : "model_id", nil, Data(model.utf8))
                    part("file", "note.m4a", audio)
                    body.append(Data("--\(boundary)--\r\n".utf8))
                    request.httpMethod = "POST"
                    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                    request.httpBody = body
                    let answer = JSON.parse(try await send(request, to: kind.name))
                    return (answer?["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                } catch {
                    problem = error
                }
            }
        }
        throw problem
    }

    private static func realtimeRoute(_ provider: String, base: String, key: String, model: String, voice: String) throws -> RealtimeRoute {
        // The same address as the rest of the API, as a WebSocket.
        let socket = base.replacingOccurrences(of: "https://", with: "wss://").replacingOccurrences(of: "http://", with: "ws://")
        guard let url = URL(string: "\(socket)/realtime?model=\(model)") else { throw AgentError("That isn't an address: \(base)") }
        return RealtimeRoute(provider: provider, style: provider == "xai" ? .xAI : .openAI, url: url, key: key, voice: voice)
    }

    /// The line a live call with a bot goes over: the bot's own provider when it can hold a call,
    /// else whichever of OpenAI and xAI has a key. The voice is the bot's when it's that provider's.
    static func callRoute(for voice: BotVoiceChoice?) throws -> RealtimeRoute {
        let able = ["openai", "xai"]
        let wanted = [voice?.provider].compactMap { $0 }.filter(able.contains) + able
        for provider in wanted {
            guard let (kind, key, base, model) = try? ready(provider) else { continue }
            let own = voice?.provider == provider ? voice?.id : nil
            if kind.id == "xai" {
                return try realtimeRoute("xai", base: base, key: key, model: "grok-voice-latest", voice: own ?? "eve")
            }
            // The voices of OpenAI's older speech models aren't ones its Realtime models have.
            let voice = own.flatMap { openAIVoices.contains($0) ? $0 : nil } ?? "marin"
            return try realtimeRoute("openai", base: base, key: key, model: isRealtime(model) ? model : "gpt-realtime-2.1-mini", voice: voice)
        }
        throw AgentError("A live call needs an OpenAI or xAI key. Add one in Settings ▸ Voices.")
    }

    /// Words said in a voice, as audio: MP3, or WAV from a Realtime model.
    static func speak(_ text: String, in voice: BotVoiceChoice) async throws -> Data {
        let (kind, key, base, model) = try ready(voice.provider)
        let text = VoiceText.spoken(text)
        guard !text.isEmpty else { throw AgentError("There's nothing to say.") }
        var request: URLRequest
        let body: [String: Any]
        switch kind.id {
        case "elevenlabs":
            request = try self.request("\(base)/v1/text-to-speech/\(voice.id)?output_format=mp3_44100_128", name: kind.name)
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            body = ["text": text, "model_id": model]
        case "xai":
            request = try self.request("\(base)/tts", name: kind.name)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            // It finds the language itself, so a bot can answer in Arabic or English.
            body = ["text": text, "voice_id": voice.id, "language": "auto"]
        default:
            guard !model.isEmpty else { throw AgentError("\(kind.name) needs a speech model. Add its name in Settings ▸ Voices.") }
            // The Realtime models are spoken to over a line of their own, and say it as a WAV.
            if isRealtime(model) {
                return try await Realtime.say(text, over: realtimeRoute(kind.id, base: base, key: key, model: model, voice: voice.id), name: kind.name)
            }
            request = try self.request("\(base)/audio/speech", name: kind.name)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": model, "voice": voice.id, "input": text, "response_format": "mp3"]
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let audio = try await send(request, to: kind.name)
        guard audio.count > 64 else { throw AgentError("\(kind.name) sent back no audio.") }
        return audio
    }
}
