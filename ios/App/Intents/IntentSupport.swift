import AppIntents
import Foundation
import PerlaKit

// Siri and Shortcuts: "Lock Studio with Perla", "What are my agents doing in Perla"…
//
// Every command says which Mac it's for. With none it goes to the default Mac, which you choose in
// Settings ▸ Siri & Shortcuts; until you do, that's the Mac you last opened.
//
// The titles and descriptions here are what Shortcuts shows, and what Siri's model reads to decide
// when to call a command and how to fill it in, so they're written for someone who has never seen the app.

/// A failure Siri can say out loud. Any other error is read as "something went wrong".
struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

@MainActor
enum IntentMacs {
    /// The Mac a command is for: the one it names, else the default.
    static func find(_ entity: MacEntity?) throws -> AppModel {
        if let entity {
            guard let mac = Fleet.shared.mac(entityID: entity.id) else {
                throw IntentFailure("\(entity.name) isn't paired with Perla any more.")
            }
            return mac
        }
        guard let mac = Fleet.shared.defaultMac else { throw IntentFailure("Pair a Mac in Perla first.") }
        return mac
    }

    /// That Mac, connected.
    static func ready(_ entity: MacEntity?) async throws -> AppModel {
        try await connected(find(entity))
    }

    /// Siri often wakes the app to run a command, so the line to the Mac may still be coming up, or
    /// may have died while the app slept without saying so. Asks the Mac something small before
    /// trusting a line, and connects again when it doesn't answer.
    static func connected(_ mac: AppModel) async throws -> AppModel {
        var alive = false
        if mac.state == .connected, case .status(let status)? = try? await mac.connection.request(.status, timeout: 4) {
            mac.status = status
            alive = true
        }
        if !alive {
            // Returns at once when an attempt is already under way.
            await mac.connect()
            for _ in 0..<40 where mac.state == .connecting { try await Task.sleep(for: .milliseconds(200)) }
        }
        switch mac.state {
        case .connected: return mac
        case .failed(let reason): throw IntentFailure("Can't reach \(mac.displayName). \(reason)")
        default: throw IntentFailure("Can't reach \(mac.displayName) right now.")
        }
    }

    /// Every paired Mac that answers, for commands about all of them.
    static func reachable() async -> [AppModel] {
        await withTaskGroup(of: Void.self) { group in
            for mac in Fleet.shared.macs { group.addTask { _ = try? await connected(mac) } }
        }
        return Fleet.shared.macs.filter { $0.state == .connected }
    }

    /// Asks a Mac, and says why when it can't.
    @discardableResult
    static func ask(_ mac: AppModel, _ request: Request, timeout: Double = 20) async throws -> Response {
        do {
            return try await mac.connection.request(request, timeout: timeout)
        } catch let failure as AgentFailure {
            throw IntentFailure(failure.message)
        } catch {
            throw IntentFailure(AgentConnection.explain(error, host: mac.displayName))
        }
    }

    /// A Mac's terminals and agents, once they've loaded.
    static func agents(on mac: AppModel) async throws -> HerdrStore {
        if mac.herdr.store == nil { mac.refreshHerdr() } else { mac.herdr.resume() }
        // `resume` closes a line that died while the app slept, and that's reported a moment later.
        try await Task.sleep(for: .milliseconds(150))
        for _ in 0..<40 {
            if let store = mac.herdr.store, store.isConnected { return store }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw IntentFailure("Can't reach the agents on \(mac.displayName). Is Perla open on that Mac?")
    }

    static let unexpected = IntentFailure("The Mac gave an answer Perla didn't expect. Update Perla on the Mac.")
}

/// What a spoken or typed name most likely means.
enum NameMatch {
    /// The item with exactly that name, else the ones that start with it, else the ones that contain it.
    static func find<Item>(_ spoken: String, in items: [Item], name: (Item) -> String) -> [Item] {
        let spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let exact = items.filter { name($0).compare(spoken, options: options) == .orderedSame }
        if !exact.isEmpty { return exact }
        let starting = items.filter { name($0).range(of: spoken, options: options.union(.anchored)) != nil }
        if !starting.isEmpty { return starting }
        return items.filter { name($0).range(of: spoken, options: options) != nil }
    }

    /// The one item a name means. Several matches go back to the person through `ask`, which is given their names.
    @MainActor
    static func one<Item>(_ spoken: String, among items: [Item], name: (Item) -> String, missing: String,
                          ask: ([String]) async throws -> String) async throws -> Item {
        let matches = find(spoken, in: items, name: name)
        guard let first = matches.first else { throw IntentFailure(missing) }
        guard matches.count > 1 else { return first }
        let picked = try await ask(matches.prefix(8).map(name))
        return matches.first { name($0) == picked } ?? first
    }
}

extension AppIntent {
    /// Runs work that can take longer than the half minute iOS gives an intent in the background.
    ///
    /// An intent that is a `LongRunningIntent` hands the work to the system, which keeps it going
    /// after Siri has left the screen and shows `title` with its progress. Any other runs it as it is.
    func outlasting<Value>(_ title: String, _ work: @escaping () async throws -> Value) async throws -> Value {
        if let long = self as? any LongRunningIntent {
            long.progress.localizedDescription = title
            return try await long.performBackgroundTask(operation: work)
        }
        return try await work()
    }
}

extension Array where Element == String {
    /// "Studio", "Studio and MacBook", "Studio, MacBook, and Mini".
    var spoken: String { formatted(.list(type: .and)) }
}
