import Foundation
import Observation
import PerlaKit

/// The questions waiting agents are asking, read off their screens, so the inbox and the banner can
/// offer the choices as buttons. Works like the Mac's answer bar, but reads a screen only when an
/// agent starts waiting or its status changes, never on a timer.
@MainActor
@Observable
final class HerdrAnswers {
    /// What, about a waiting agent, means its screen may show a new question.
    struct Mark: Hashable {
        let since: Date?
        let message: String?
        let turn: Int
    }

    private(set) var prompts: [HerdrPlace: HerdrPrompt] = [:]
    /// Agents just answered, until they move on or 8 s pass, as on the Mac.
    private(set) var sent: Set<HerdrPlace> = []

    @ObservationIgnored private weak var fleet: Fleet?
    @ObservationIgnored private var marks: [HerdrPlace: Mark] = [:]
    @ObservationIgnored private var reads: [HerdrPlace: Task<Void, Never>] = [:]
    @ObservationIgnored private var sentTimers: [HerdrPlace: Task<Void, Never>] = [:]

    /// The agents waiting now. Reads the ones that are new or changed, and forgets the rest.
    func update(_ waiting: [HerdrPlace: Mark], fleet: Fleet) {
        self.fleet = fleet
        for place in Set(marks.keys).union(prompts.keys).union(sent) where waiting[place] == nil {
            marks[place] = nil
            prompts[place] = nil
            sent.remove(place)
            reads.removeValue(forKey: place)?.cancel()
            sentTimers.removeValue(forKey: place)?.cancel()
        }
        for (place, mark) in waiting where marks[place] != mark {
            marks[place] = mark
            // The status can arrive just before the question is drawn, so a blank read tries again a little later.
            read(place, after: [0, 0.5, 1.5, 3, 5])
        }
    }

    func isSent(_ place: HerdrPlace) -> Bool { sent.contains(place) }

    /// Presses a choice's key in the agent's terminal, then marks it seen, since answering is looking.
    /// Reads the screen first: if the question changed meanwhile, shows the new one instead of pressing.
    func answer(_ choice: HerdrPrompt.Choice, at place: HerdrPlace, expected asked: HerdrPrompt) async throws {
        guard asked.choices.contains(choice) else { throw HerdrError("This question is no longer waiting.") }
        try await respond(at: place, expected: asked) { store, address in
            try await store.type(presses: choice.presses, into: address)
        }
    }

    /// Says no and tells the agent what to do instead, as Tab on "No" does in Claude Code: the choice
    /// opens for words, and the words go in with Return.
    func refuse(saying words: String, at place: HerdrPlace, expected asked: HerdrPrompt) async throws {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let no = asked.refusal, let opening = asked.amending(no),
              let index = asked.choices.firstIndex(of: no) else { throw HerdrError("This question can't take words.") }
        try await respond(at: place, expected: asked) { store, address in
            try await store.type(presses: opening, into: address)
            // Words typed before the field opens would land somewhere else, so look first.
            var open = false
            for _ in 0..<10 where !open {
                try await Task.sleep(for: .milliseconds(150))
                let now = HerdrPrompt.parse(try await store.read(address))
                open = now.map { $0.choices.indices.contains(index) && $0.choices[index].asksForWords && $0.highlighted == index } ?? false
            }
            guard open else { throw HerdrError("Claude didn't open its reply. Answer in the terminal.") }
            try await store.compose(words, to: address, force: true)
        }
    }

    /// Checks the question is still the one asked, then sends the answer and marks the agent seen,
    /// since answering is looking. If the question changed meanwhile, shows the new one instead.
    private func respond(at place: HerdrPlace, expected asked: HerdrPrompt,
                         _ send: (HerdrStore, String) async throws -> Void) async throws {
        guard case .terminal(let macID, let address) = place, let store = fleet?.mac(macID)?.herdr.store,
              !sent.contains(place), store.terminals[address]?.status == .blocked
        else { throw HerdrError("This question is no longer waiting.") }
        let mark = marks[place]
        sent.insert(place)
        do {
            let now = HerdrPrompt.parse(try await store.read(address))
            guard now == asked, marks[place] == mark, store.terminals[address]?.status == .blocked else {
                prompts[place] = now
                sent.remove(place)
                throw HerdrError("The question changed. Check it and choose again.")
            }
            try await send(store, address)
        } catch {
            sent.remove(place)
            throw error
        }
        store.markSeen(address)
        sentTimers[place]?.cancel()
        sentTimers[place] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.sent.remove(place)
        }
        // An agent can ask again without its status changing; look once it's had time to draw.
        read(place, after: [1, 2.5])
    }

    /// Reads a waiting agent's screen again after something redrew it, such as a new size, which can
    /// wrap its question differently. Keeps the question it has until the new one is drawn.
    func look(at place: HerdrPlace) {
        guard marks[place] != nil else { return }
        read(place, after: [0.4, 1.5], untilFound: false)
    }

    /// Reads the screen at each delay until it shows a question that's fully drawn, or at every delay
    /// when told to keep reading. Each read replaces what was there, except that a blank read never
    /// replaces a question that is being kept up to date.
    private func read(_ place: HerdrPlace, after delays: [Double], untilFound: Bool = true) {
        guard case .terminal(let macID, let address) = place else { return }
        reads[place]?.cancel()
        reads[place] = Task { [weak self] in
            for delay in delays {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, let self, self.marks[place] != nil,
                      let store = self.fleet?.mac(macID)?.herdr.store else { return }
                guard let screen = try? await store.read(address), !Task.isCancelled, self.marks[place] != nil else { continue }
                let prompt = HerdrPrompt.parse(screen)
                if self.prompts[place] != prompt, prompt != nil || untilFound { self.prompts[place] = prompt }
                if prompt?.isDrawn == true, untilFound { return }
            }
        }
    }
}

extension Fleet {
    /// Every waiting agent on every Mac, with what would mean a new question on its screen.
    var herdrWaiting: [HerdrPlace: HerdrAnswers.Mark] {
        var all: [HerdrPlace: HerdrAnswers.Mark] = [:]
        for mac in macs {
            guard let store = mac.herdr.store, store.isConnected else { continue }
            for terminal in store.terminals.values where terminal.isLive && terminal.status == .blocked {
                all[.terminal(macID: mac.macID, address: terminal.address)] = .init(since: terminal.statusSince, message: terminal.message, turn: terminal.turn)
            }
        }
        return all
    }
}
