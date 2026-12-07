import Observation
import PerlaKit
import UIKit

/// One Mac's bots as the phone knows them: the list, and the chats opened so far.
@MainActor
@Observable
final class MacBots {
    /// The Mac's own order: the one you heard from last comes first.
    private(set) var list: [Bot] = []
    /// A chat's messages, oldest first, once it's been opened.
    private(set) var chats: [String: [BotMessage]] = [:]
    /// Chats with nothing older left to load.
    private(set) var complete = Set<String>()
    /// The chat on screen, which is read as it arrives and needs no banner.
    var open: String?
    /// Bots whose answer Siri is waiting to say, which needs no banner either.
    @ObservationIgnored var awaited = Set<String>()

    @ObservationIgnored weak var mac: AppModel?
    @ObservationIgnored private var loading = Set<String>()

    /// A Mac whose Perla is older than bots can't read the question, so it isn't asked.
    var isSupported: Bool {
        guard let version = mac?.hello?.agentVersion else { return false }
        return version.compare("0.2.0", options: .numeric) != .orderedAscending
    }

    /// Giving bots voices came later than bots did.
    var hasVoices: Bool {
        guard let version = mac?.hello?.agentVersion else { return false }
        return version.compare("0.3.0", options: .numeric) != .orderedAscending
    }

    /// Choosing a bot's model, and listing a provider's speech models, came after voices.
    var hasModels: Bool {
        guard let version = mac?.hello?.agentVersion else { return false }
        return version.compare("0.3.1", options: .numeric) != .orderedAscending
    }

    /// Live calls came after that.
    var hasCalls: Bool {
        guard let version = mac?.hello?.agentVersion else { return false }
        return version.compare("0.4.0", options: .numeric) != .orderedAscending
    }

    /// A bot sending voice messages, the choice of how it answers, and its calling you came last.
    var hasAnswers: Bool {
        guard let version = mac?.hello?.agentVersion else { return false }
        return version.compare("0.5.0", options: .numeric) != .orderedAscending
    }

    /// Read-only bots came after that.
    var hasAccess: Bool {
        guard let version = mac?.hello?.agentVersion else { return false }
        return version.compare("0.6.0", options: .numeric) != .orderedAscending
    }

    /// Operators, questions with answers to tap, pictures and wake-ups came together.
    var hasOperators: Bool {
        guard let version = mac?.hello?.agentVersion else { return false }
        return version.compare("0.8.0", options: .numeric) != .orderedAscending
    }

    /// A bot learning its projects, and their status commands, came after that.
    var hasKnowledge: Bool {
        guard let version = mac?.hello?.agentVersion else { return false }
        return version.compare("0.9.0", options: .numeric) != .orderedAscending
    }

    /// The voice providers this Mac knows, and which have a key.
    private(set) var providers: [VoiceProvider] = []

    func bot(_ id: String) -> Bot? { list.first { $0.id == id } }

    func refresh(includingHistory: Bool = true) async {
        guard isSupported, let mac else { return list = [] }
        if case .bots(let bots)? = try? await mac.connection.request(.bots) { list = bots }
        guard includingHistory else { return }
        // A chat left open across a reconnect may have missed messages.
        for id in chats.keys { await load(id, again: true) }
    }

    /// From the Mac: a new line in a chat, or the list changed.
    func handle(_ event: Event) {
        switch event {
        case .botsChanged(let bots):
            list = bots
        case .botMessage(let message):
            if chats[message.bot] != nil { add(message) }
            guard message.from != .you, let mac else { return }
            if open == message.bot, UIApplication.shared.applicationState == .active {
                mac.connection.notify(.botRead(bot: message.bot))
                BotVoice.shared.heard(message, in: self)
            } else if message.from == .bot, !awaited.contains(message.bot) {
                Notifier.shared.botSaid(message, name: bot(message.bot)?.name ?? "Bot", on: mac)
            }
        default:
            break
        }
    }

    private func add(_ message: BotMessage) {
        guard var chat = chats[message.bot], !chat.contains(where: { $0.id == message.id }) else { return }
        chat.append(message)
        chat.sort { $0.date < $1.date }
        chats[message.bot] = chat
    }

    /// The chat's newest messages. Opening it marks it read.
    func load(_ id: String, again: Bool = false) async {
        guard let mac, again || chats[id] == nil else { return markRead(id) }
        guard case .botMessages(let messages)? = try? await mac.connection.request(.botMessages(bot: id, before: nil, limit: 60)) else { return }
        if again, let old = chats[id] {
            // Keep what was loaded further back.
            let known = Set(messages.map(\.id))
            chats[id] = old.filter { !known.contains($0.id) && $0.date < (messages.first?.date ?? .distantFuture) } + messages
        } else {
            chats[id] = messages
            if messages.count < 60 { complete.insert(id) }
        }
        markRead(id)
    }

    func loadOlder(_ id: String) async {
        guard let mac, let first = chats[id]?.first, !complete.contains(id), loading.insert(id).inserted else { return }
        defer { loading.remove(id) }
        guard case .botMessages(let older)? = try? await mac.connection.request(.botMessages(bot: id, before: first.date, limit: 60)) else { return }
        if older.count < 60 { complete.insert(id) }
        let known = Set((chats[id] ?? []).map(\.id))
        chats[id] = older.filter { !known.contains($0.id) } + (chats[id] ?? [])
    }

    func markRead(_ id: String) {
        guard let mac, bot(id)?.unread ?? 0 > 0 else { return }
        mac.connection.notify(.botRead(bot: id))
    }

    /// Says something to a bot. With `voice`, the recording goes along and is kept beside the message.
    func send(_ id: String, text: String, voice: (data: Data, seconds: Double)? = nil) async throws -> BotMessage {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        let request = Request.botSend(bot: id, text: text, voice: voice?.data, seconds: voice?.seconds)
        // Starting its brain can take a moment; the answer here is only the message as saved.
        guard case .botMessage(let message) = try await mac.connection.request(request, timeout: 60) else {
            throw AgentFailure("Unexpected reply from the Mac")
        }
        if chats[id] != nil { add(message) }
        return message
    }

    /// Your tap on one of a question's answers. The Mac saves it as your message, and for a command
    /// that waited on you, runs it or doesn't.
    func answer(_ id: String, question: String, choice: String) async throws {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        guard case .botMessage(let message) = try await mac.connection.request(.botAnswer(bot: id, message: question, choice: choice), timeout: 60) else {
            throw AgentFailure("Unexpected reply from the Mac")
        }
        if chats[id] != nil { add(message) }
    }

    /// A message's picture as a file on this phone, fetched from the Mac the first time.
    func picture(_ message: BotMessage) async -> URL? {
        guard let kind = message.image else { return nil }
        let url = BotVoice.picture(message.id, kind)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let mac, case .fileData(_, let data)? = try? await mac.connection.request(.botImage(bot: message.bot, message: message.id), timeout: 90) else { return nil }
        try? data.write(to: url)
        return url
    }

    /// What a bot told itself to come back to, soonest first.
    func wakes(_ id: String) async -> [BotWake] {
        guard hasOperators, let mac, case .botWakes(let list)? = try? await mac.connection.request(.botWakes(bot: id)) else { return [] }
        return list
    }

    func removeWake(_ id: String, _ wake: Int) async throws -> [BotWake] {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        guard case .botWakes(let list) = try await mac.connection.request(.botWakeRemove(bot: id, wake: wake)) else {
            throw AgentFailure("Unexpected reply from the Mac")
        }
        return list
    }

    /// Tells a bot to study one of its projects, or to look at it again, and write what it knows.
    func learn(_ id: String, project: String) async throws {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        _ = try await mac.connection.request(.botLearn(bot: id, project: project), timeout: 30)
    }

    func create(_ draft: BotDraft) async throws -> Bot {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        guard case .bot(let bot) = try await mac.connection.request(.botCreate(draft)) else {
            throw AgentFailure("Unexpected reply from the Mac")
        }
        if !list.contains(where: { $0.id == bot.id }) { list.insert(bot, at: 0) }
        return bot
    }

    func update(_ id: String, _ draft: BotDraft) async throws {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        _ = try await mac.connection.request(.botUpdate(bot: id, draft: draft))
    }

    func delete(_ id: String) async throws {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        _ = try await mac.connection.request(.botDelete(bot: id))
        let draftKey = "bot/" + mac.macID + ":" + id
        HerdrDrafts.shared[draftKey] = .init()
        list.removeAll { $0.id == id }
        chats[id] = nil
    }

    func control(_ id: String, _ action: BotAction) async throws {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        _ = try await mac.connection.request(.botControl(bot: id, action: action))
    }

    // MARK: Voices

    private func ask(_ request: Request, timeout: Double = 30) async throws -> Response {
        guard let mac else { throw AgentFailure("This Mac isn't paired.") }
        return try await mac.connection.request(request, timeout: timeout)
    }

    func refreshProviders() async {
        guard hasVoices, case .voiceProviders(let list)? = try? await ask(.voiceProviders) else { return }
        providers = list
    }

    /// Saves a provider's key and settings on the Mac. Nil leaves a field alone; an empty key removes it.
    func setProvider(_ id: String, key: String?, baseURL: String?, model: String?) async throws {
        if case .voiceProviders(let list) = try await ask(.voiceProviderSet(provider: id, key: key, baseURL: baseURL, model: model)) {
            providers = list
        }
    }

    func voices(of provider: String) async throws -> [VoiceInfo] {
        guard case .voices(let list) = try await ask(.voices(provider: provider), timeout: 60) else { return [] }
        return list
    }

    /// The speech models a provider offers: its own list for your key, or the ones Perla knows of
    /// before there's a key. Empty when it has none to choose, or the Mac is too old to ask.
    func speechModels(of provider: String) async throws -> [VoiceInfo] {
        guard hasModels, case .voices(let list) = try await ask(.voiceModels(provider: provider), timeout: 60) else { return [] }
        return list
    }

    /// A few words in a voice, as audio.
    func sample(_ voice: BotVoiceChoice, saying text: String) async throws -> Data {
        guard case .fileData(_, let data) = try await ask(.voiceSample(voice: voice, text: text), timeout: 90) else {
            throw AgentFailure("Unexpected reply from the Mac")
        }
        return data
    }

    func setVoice(_ id: String, _ voice: BotVoiceChoice?) async throws {
        _ = try await ask(.botSetVoice(bot: id, voice: voice))
    }

    /// A bot's message said in its voice. The Mac makes it the first time; this phone keeps it after that.
    func speech(_ message: BotMessage, in voice: BotVoiceChoice) async throws -> Data {
        let url = BotVoice.spoken(message.id, in: voice)
        if let data = try? Data(contentsOf: url) { return data }
        guard case .fileData(_, let data) = try await ask(.botVoice(bot: message.bot, message: message.id), timeout: 90) else {
            throw AgentFailure("Unexpected reply from the Mac")
        }
        try? data.write(to: url)
        return data
    }

    /// A voice note's file on this phone, fetched from the Mac the first time.
    func voice(_ message: BotMessage) async -> URL? {
        let url = BotVoice.file(message.id)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let mac, case .fileData(_, let data)? = try? await mac.connection.request(.botVoice(bot: message.bot, message: message.id)) else { return nil }
        try? data.write(to: url)
        return url
    }
}

/// A bot with the Mac it lives on. Two Macs can each have a Luna.
struct BotEntry: Identifiable {
    let mac: AppModel
    let bot: Bot
    var id: String { "\(mac.macID):\(bot.id)" }
    var draftKey: String { "bot/" + id }
}

extension Fleet {
    /// Every Mac's bots, the one you heard from last first.
    var bots: [BotEntry] {
        macs.flatMap { mac in mac.bots.list.map { BotEntry(mac: mac, bot: $0) } }
            .sorted { ($0.bot.last?.date ?? .distantPast) > ($1.bot.last?.date ?? .distantPast) }
    }

    /// Some Mac here can have bots, so the list has a place for them.
    var hasBots: Bool { macs.contains { $0.bots.isSupported } }
}
