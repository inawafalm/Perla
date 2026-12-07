import AppIntents
import Foundation
import PerlaKit

// Bots, for Siri: "Ask Luna in Perla what happened with the build." The bot is told what was said
// and its answer is read back, so talking to a bot needs no screen.

/// A bot: an assistant of the person's that lives on one of their Macs, with its own memory.
struct BotEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Bot"
    static let defaultQuery = BotQuery()

    /// The Mac it lives on and its folder's name there, as `<mac>:<bot>`.
    var id: String

    @Property(title: "Name", description: "What the person calls this bot, such as Luna. This is the name they say.")
    var name: String
    @Property(title: "What It's For", description: "One line the person wrote about what this bot does for them. Empty when they wrote none.")
    var about: String
    @Property(title: "Projects", description: "The names of the projects this bot was hired for, separated by commas, such as hiking, api. Empty when it isn't tied to any project. A question about one of these projects is best asked of this bot.")
    var projects: String
    @Property(title: "Busy", description: "Whether the bot is in the middle of something right now. It still takes a message when it is.")
    var isBusy: Bool
    @Property(title: "Last Message", description: "The last thing the bot said to the person, in its own words. Empty when it hasn't said anything yet.")
    var lastMessage: String
    @Property(title: "Mac", description: "The name of the Mac this bot lives on.")
    var macName: String
    /// With one Mac there's no need to say which Mac it's on.
    var showsMac = false

    var displayRepresentation: DisplayRepresentation {
        let details = [about.isEmpty ? nil : about, projects.isEmpty ? nil : projects, showsMac ? macName : nil].compactMap { $0 }
        return DisplayRepresentation(title: "\(name)", subtitle: details.isEmpty ? nil : "\(details.joined(separator: " · "))",
                                     image: .init(systemName: "person.crop.circle"))
    }

    @MainActor
    init(_ bot: Bot, on mac: AppModel) {
        id = "\(Fleet.shared.entityID(for: mac)):\(bot.id)"
        name = bot.name
        about = bot.about
        projects = bot.projectNames.joined(separator: ", ")
        isBusy = bot.state == .working
        lastMessage = bot.last.flatMap { $0.from == .bot ? $0.text : nil } ?? ""
        macName = mac.displayName
        showsMac = Fleet.shared.macs.count > 1
    }

    /// The bot's Mac, connected, and the bot as it is there now.
    @MainActor
    func location() async throws -> (mac: AppModel, bot: Bot) {
        guard let colon = id.firstIndex(of: ":"), let paired = Fleet.shared.mac(entityID: String(id[..<colon])) else {
            throw IntentFailure("The Mac \(name) lives on isn't paired with Perla any more.")
        }
        let mac = try await IntentMacs.connected(paired)
        await mac.bots.refresh()
        guard let bot = mac.bots.bot(String(id[id.index(after: colon)...])) else {
            throw IntentFailure("There's no bot called \(name) on \(mac.displayName) any more.")
        }
        return (mac, bot)
    }
}

struct BotQuery: EnumerableEntityQuery, EntityStringQuery {
    /// Every bot on every Mac that answers.
    @MainActor
    static func all() async -> [BotEntity] {
        var found: [BotEntity] = []
        for mac in await IntentMacs.reachable() {
            await mac.bots.refresh()
            found += mac.bots.list.map { BotEntity($0, on: mac) }
        }
        return found
    }

    func allEntities() async throws -> [BotEntity] { await Self.all() }

    func entities(for identifiers: [String]) async throws -> [BotEntity] {
        let all = await Self.all()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [BotEntity] {
        NameMatch.find(string, in: await Self.all(), name: { $0.name })
    }

    func suggestedEntities() async throws -> [BotEntity] { await Self.all() }
}

struct AskBotIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Bot"
    static let description = IntentDescription(
        "Says something to one of the person's bots in Perla and gives back its answer. A bot is an AI assistant on their Mac that remembers their projects and can start coding agents. Use it to ask or tell a bot something. Not for texting a person or typing into a coding agent's terminal.",
        categoryName: "Bots", searchKeywords: ["ask my bot", "tell my bot", "talk to", "assistant", "what did"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Bot", description: "The bot to talk to, by the name the person gave it.")
    var bot: BotEntity

    @Parameter(title: "Message", description: "What to say to the bot, in the person's own words. It's sent as written.",
               inputOptions: String.IntentInputOptions(multiline: true))
    var message: String

    @Parameter(title: "Wait for Its Answer",
               description: "On waits for the bot to answer and gives the answer back. Off returns as soon as the message is sent; the answer then arrives as a notification.",
               default: true)
    var waitForAnswer: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Ask \(\.$bot): \(\.$message)") { \.$waitForAnswer }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let (mac, bot) = try await self.bot.location()
        let id = bot.id, name = bot.name
        // The chat has to be loaded for its answer to show up in it.
        await mac.bots.load(id)
        let sent: BotMessage
        do {
            sent = try await mac.bots.send(id, text: message)
        } catch {
            throw IntentFailure("That didn't reach \(name). \(error.localizedDescription)")
        }
        guard waitForAnswer else { return .result(value: "", dialog: "Sent to \(name).") }
        let answer = try await outlasting("Waiting for \(name)") {
            try await Self.answer(from: id, on: mac, after: sent.date)
        }
        guard let answer else {
            return .result(value: "", dialog: "\(name) is still working on it. The answer will come as a notification.")
        }
        // It's being said now, so it's read.
        mac.connection.notify(.botRead(bot: id))
        return .result(value: answer, dialog: "\(answer)")
    }

    /// The bot's first words after `date`, or nil when it's still quiet after two minutes.
    @MainActor
    private static func answer(from id: String, on mac: AppModel, after date: Date) async throws -> String? {
        mac.bots.awaited.insert(id)
        defer { mac.bots.awaited.remove(id) }
        for _ in 0..<240 {
            let chat = mac.bots.chats[id] ?? []
            if let note = chat.last(where: { $0.from == .perla && $0.date > date }) { throw IntentFailure(note.text) }
            if let answer = chat.first(where: { $0.from == .bot && $0.date > date }) { return answer.text }
            try await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }
}

extension AskBotIntent: LongRunningIntent {}
