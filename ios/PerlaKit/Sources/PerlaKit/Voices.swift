import Foundation

// A bot's own voice. A voice comes from a provider (ElevenLabs, OpenAI, xAI, or anything that speaks
// OpenAI's speech API), reached with your API key, which is kept on the Mac and never sent back.
// The Mac turns a bot's message into audio when a phone asks to hear it.

/// The voice a bot speaks in.
public struct BotVoiceChoice: Codable, Hashable, Sendable {
    /// The provider's key, such as `elevenlabs`.
    public var provider: String
    /// The voice's id at that provider.
    public var id: String
    /// What the provider calls it, such as Rachel.
    public var name: String

    public init(provider: String, id: String, name: String) {
        self.provider = provider
        self.id = id
        self.name = name
    }
}

/// A voice provider as the Mac knows it. The API key itself never leaves the Mac.
public struct VoiceProvider: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// A key is saved for it.
    public var hasKey: Bool
    /// The saved key's last characters, to tell which one it is.
    public var keyHint: String?
    /// Where its API is. Set only for a provider that needs to be told, or when you changed it.
    public var baseURL: String?
    /// The speech model to use, when you chose one other than the provider's usual.
    public var model: String?
    /// The model used when you choose none. Empty for a provider that has no models to choose.
    public var defaultModel: String
    /// It works only once it's told where its API is (the OpenAI-compatible one).
    public var needsBaseURL: Bool
    /// Its voices can be listed. Otherwise a voice is named by typing its id.
    public var listsVoices: Bool
    /// Something worth knowing before relying on it, such as models it is about to retire.
    public var note: String?

    public init(id: String, name: String, hasKey: Bool, keyHint: String? = nil, baseURL: String? = nil, model: String? = nil,
                defaultModel: String = "", needsBaseURL: Bool = false, listsVoices: Bool = true, note: String? = nil) {
        self.id = id
        self.name = name
        self.hasKey = hasKey
        self.keyHint = keyHint
        self.baseURL = baseURL
        self.model = model
        self.defaultModel = defaultModel
        self.needsBaseURL = needsBaseURL
        self.listsVoices = listsVoices
        self.note = note
    }
}

/// One voice a provider offers.
public struct VoiceInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// What sets it apart, such as "female · young · American".
    public var detail: String?

    public init(id: String, name: String, detail: String? = nil) {
        self.id = id
        self.name = name
        self.detail = detail
    }
}

public enum VoiceText {
    /// A message as it should be said: without the marks that only mean something on a screen.
    public static func spoken(_ text: String, limit: Int = 4000) -> String {
        var out = text
        // Code blocks aren't for the ear.
        while let start = out.range(of: "```"), let end = out.range(of: "```", range: start.upperBound..<out.endIndex) {
            out.replaceSubrange(start.lowerBound..<end.upperBound, with: " ")
        }
        for mark in ["**", "__", "`", "#"] { out = out.replacingOccurrences(of: mark, with: "") }
        // [words](link) is said as its words.
        out = out.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        // A list's dashes become pauses.
        out = out.replacingOccurrences(of: #"(?m)^\s*[-*•]\s+"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\n{2,}"#, with: "\n", options: .regularExpression)
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.count > limit ? String(out.prefix(limit)) : out
    }
}
