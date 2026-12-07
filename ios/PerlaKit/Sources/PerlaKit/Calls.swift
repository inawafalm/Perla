import Foundation

// A live call with a bot: speech to speech. The phone sends what its microphone hears to the Mac
// and plays what comes back; the Mac holds the line to a realtime voice model (OpenAI's or xAI's),
// which speaks as the bot and hands real questions and work to the bot's brain.

/// The sound of a call as it travels between the phone and the Mac: binary frames on a channel of
/// their own, 16-bit samples, little-endian, one channel.
public enum CallAudio {
    /// No terminal has this channel.
    public static let channel: UInt32 = 0xFFFF_FFF0
    public static let rate = 24000
}

/// Where a call stands.
public struct CallUpdate: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case connecting, live, ended
    }

    public var bot: String
    public var state: State
    /// Why it ended, when you didn't hang up.
    public var reason: String?
    /// The bot is at the Mac getting an answer, so it may be quiet for a moment.
    public var isThinking: Bool

    public init(bot: String, state: State, reason: String? = nil, isThinking: Bool = false) {
        self.bot = bot
        self.state = state
        self.reason = reason
        self.isThinking = isThinking
    }
}

/// A bot ringing you.
public struct Ring: Codable, Hashable, Sendable {
    public var bot: String
    /// The bot's name, for a phone that hasn't loaded its bots yet.
    public var name: String
    /// What it's calling about, in its own words.
    public var text: String
    /// False once it stopped: picked up somewhere, declined, or rang out.
    public var isRinging: Bool

    public init(bot: String, name: String, text: String, isRinging: Bool) {
        self.bot = bot
        self.name = name
        self.text = text
        self.isRinging = isRinging
    }
}

extension BotText {
    /// What the voice on a call is told: who it is, what it knows, how to talk, and that its brain
    /// at the Mac is the one that knows for certain and does the work.
    public static func callInstructions(name: String, person: String, soul: String, memory: String, recent: [BotMessage],
                                        opening: String? = nil, canAct: Bool = true) -> String {
        // A read-only bot looks and tells: on a call it has no hands on the Mac either.
        let hands = canAct ? """
        - You live on \(person)'s Mac and you act on it. "Here", "my Mac", "the computer" and "it" mean that Mac, not the phone they're holding.
        - On the Mac you can open and quit apps (open_app, quit_app), open a website (open_website), and lock it, change its volume or control what's playing (mac_control). When \(person) asks for one of those, do it with the tool, then say it's done in a few words.
        - Anything else that needs doing on the Mac, and anything about their projects, files, agents or history that isn't written above, goes to ask_brain, in plain words. That reaches your full self at the Mac, who can run any command there, read everything, start agents, and remembers it all. It takes a moment, so say you're checking first, then say what comes back in your own words.
        """ : """
        - You live on \(person)'s Mac. "Here", "my Mac", "the computer" and "it" mean that Mac, not the phone they're holding.
        - \(person) set you to read only: you look and you tell, and you change nothing. You can't open or quit apps, change files, or start agents. When asked to, say in a few words that you're read-only, and what you'd do.
        - Anything about their projects, files, agents or history that isn't written above goes to ask_brain, in plain words. That reaches your full self at the Mac, who can read everything in your projects and remembers it all. It takes a moment, so say you're checking first, then say what comes back in your own words.
        """
        // When the bot placed the call itself, it has something to say.
        let start = opening.map { "You called \(person), and they just picked up. This is why you called, in the words you wrote at the Mac: \"\($0)\". Greet them in a few words and tell them, in your own spoken words." }
            ?? "\(person) called you, and you just picked up. Answer the way a person picks up their phone: one short hello with their name, such as \"Hey \(person)\", and then stop and listen for why they called. Don't say what you've been working on, don't sum up the chat or your day, and don't offer a list of what you can do."
        let clip: (String, Int) -> String = { text, limit in text.count > limit ? String(text.prefix(limit)) + "…" : text }
        let talk = recent.suffix(12).filter { $0.from != .perla }
            .map { "\($0.from == .you ? person : name): \(clip($0.text.replacingOccurrences(of: "\n", with: " "), 300))" }
        return """
        You are \(name), on a live voice call with \(person). You are one of \(person)'s bots in Perla: the same \(name) who works at their Mac, now on the phone.

        Who you are:
        \(clip(soul, 4000))

        What you remember:
        \(clip(memory, 6000))

        \(talk.isEmpty ? "You haven't written to each other yet." : "The last things you wrote to each other:\n" + talk.joined(separator: "\n"))

        How to talk:
        - This is a phone call. Speak the way people do on one: short turns, plain words, no lists, no headings, nothing read out like a document.
        - Answer in the language \(person) speaks to you in.
        - What you remember and what you wrote to each other are for you to know, not to recite. Bring any of it up only when \(person) asks, or when it answers what they just said.
        - \(start)

        What you can do:
        \(hands)
        - agents_now tells you what every coding agent on the Mac is doing this second.
        - When \(person) says goodbye or asks you to hang up, say a word of goodbye and call hang_up.
        - Never tell \(person) to do something themselves that a tool or your brain can do, and never say you can't reach the Mac: you're on it. If a tool fails, say what it said.
        - Never make up a result, a file, a number or a status. If you don't know, ask your brain or say so.
        """
    }

    /// What the brain is handed when the voice on a call asks it something.
    public static func callQuestion(_ text: String, from person: String) -> String {
        "<perla from=\"\(person)\" call=\"yes\">\(text.replacingOccurrences(of: "</perla>", with: "< /perla>"))</perla>\n"
            + note("\(person) is on a voice call with you and this is what they want. Answer with: perla say --call \"…\" in a few spoken sentences. It is said aloud to them on the call, so --call matters: without it your answer only lands in the chat.", event: "call")
    }
}
