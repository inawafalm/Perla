import ActivityKit
import Foundation
import PerlaKit
import Security
import SwiftUI

// The agents at a glance: the "Perla agents" Live Activity and the agents widget.
// Shared by the app and the widget extension.

/// One Live Activity per Mac, so each Mac's agent updates only its own.
/// The Mac starts it by push using these names (`AgentsActivityAttributes`, `macID`, `macName`): keep them.
struct AgentsActivityAttributes: ActivityAttributes {
    typealias ContentState = AgentBoard
    /// The phone's id for the Mac, for links back into the app.
    var macID: String
    var macName: String
}

/// The status colors are Herdr's, as in HerdrStyle; everything around them is Perla's icon: the
/// shell's charcoal and the pearl's ivory.
enum AgentTint {
    static let needsYou = Color(red: 0xF0 / 255, green: 0x70 / 255, blue: 0x5F / 255)
    static let working = Color(red: 0xE5 / 255, green: 0xC0 / 255, blue: 0x7B / 255)
    static let done = Color(red: 0x76 / 255, green: 0xA8 / 255, blue: 0xFF / 255)
    /// The shell's charcoal, a step lighter at the top.
    static let graphite = Color(red: 0x2B / 255, green: 0x29 / 255, blue: 0x28 / 255)
    static let canvas = Color(red: 0x17 / 255, green: 0x16 / 255, blue: 0x15 / 255)
    static let foreground = Color(red: 0xF6 / 255, green: 0xEE / 255, blue: 0xE3 / 255)
    static let muted = Color(red: 0xA8 / 255, green: 0xA0 / 255, blue: 0x96 / 255)
    static let pearl = Color(red: 0xF1 / 255, green: 0xE2 / 255, blue: 0xD0 / 255)
    static let pearlShade = Color(red: 0xB9 / 255, green: 0xA2 / 255, blue: 0x8E / 255)
    static let accent = pearl

    static func color(_ status: AgentBoard.Status) -> Color {
        switch status {
        case .needsYou: needsYou
        case .working: working
        case .done: done
        }
    }

    /// A symbol for each, so the red night tint in StandBy, which drops color, still tells them apart.
    static func symbol(_ status: AgentBoard.Status) -> String {
        switch status {
        case .needsYou: "hand.raised.fill"
        case .working: "ellipsis.circle.fill"
        case .done: "checkmark.circle.fill"
        }
    }

    /// The same marks without their circle, for a badge or a pill that draws its own.
    static func glyph(_ status: AgentBoard.Status) -> String {
        switch status {
        case .needsYou: "hand.raised.fill"
        case .working: "ellipsis"
        case .done: "checkmark"
        }
    }

    static func label(_ status: AgentBoard.Status) -> String {
        switch status {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .done: "Done"
        }
    }

    /// What follows a count: "1 needs you", "2 need you", "3 working".
    static func phrase(_ status: AgentBoard.Status, count: Int) -> String {
        switch status {
        case .needsYou: count == 1 ? "needs you" : "need you"
        case .working: "working"
        case .done: "done"
        }
    }
}

enum AgentLinks {
    /// `perladev://herdr/<terminal>?mac=<id>` opens that terminal; `perladev://herdr` the inbox.
    static func terminal(_ address: String, mac: String) -> URL {
        var components = URLComponents()
        components.scheme = PDProtocol.urlScheme
        components.host = "herdr"
        components.path = "/" + address
        components.queryItems = [URLQueryItem(name: "mac", value: mac)]
        return components.url ?? inbox
    }

    static let inbox = URL(string: "\(PDProtocol.urlScheme)://herdr")!

    /// The terminal a link points at, if it's one of these.
    static func parse(_ url: URL) -> (macID: String?, address: String?)? {
        guard url.scheme == PDProtocol.urlScheme, url.host == "herdr" else { return nil }
        let address = url.pathComponents.dropFirst().first
        let mac = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "mac" }?.value
        return (mac, address)
    }
}

/// One Mac's board as last seen.
struct MacBoard: Codable, Identifiable, Hashable {
    /// The phone's id for the Mac.
    var id: String
    var name: String
    var board: AgentBoard
    var updated: Date
}

/// Every Mac at once, for the widgets: counts added up, agents merged most urgent first.
struct AgentsOverview: Hashable {
    struct Row: Identifiable, Hashable {
        var macID: String
        var agent: AgentBoard.Agent
        var id: String { macID + "/" + agent.id }
        var link: URL { AgentLinks.terminal(agent.id, mac: macID) }
    }

    var needsYou = 0
    var working = 0
    var done = 0
    var rows: [Row] = []
    var macs = 0
    var updated: Date?

    init(_ boards: [MacBoard]) {
        macs = boards.count
        for mac in boards {
            needsYou += mac.board.needsYou
            working += mac.board.working
            done += mac.board.done
            rows += mac.board.agents.map { Row(macID: mac.id, agent: $0) }
            updated = max(updated ?? mac.updated, mac.updated)
        }
        let order: [AgentBoard.Status: Int] = [.needsYou: 0, .done: 1, .working: 2]
        rows.sort { a, b in
            let (x, y) = (order[a.agent.status] ?? 3, order[b.agent.status] ?? 3)
            return x == y ? (a.agent.since ?? .distantPast) > (b.agent.since ?? .distantPast) : x < y
        }
    }

    var isEmpty: Bool { needsYou + working + done == 0 }
    var link: URL { rows.first?.link ?? AgentLinks.inbox }
}

/// Each Mac's board as the app last saw it, in the app group so the widget can read it.
enum AgentBoards {
    private static let key = "agentBoards"

    static func load() -> [MacBoard] {
        guard let data = SharedStore.defaults.data(forKey: key),
              let boards = try? JSONDecoder().decode([MacBoard].self, from: data) else { return [] }
        return boards
    }

    static func save(_ boards: [MacBoard]) {
        SharedStore.defaults.set(try? JSONEncoder().encode(boards), forKey: key)
    }
}

/// What the widget needs to ask a Mac itself when a push says its agents changed: where the Mac is,
/// and its pairing token, kept in a keychain item shared through the app group.
struct WidgetMac: Codable, Hashable {
    var id: String
    var name: String
    var host: String
    var port: UInt16
}

enum WidgetAccess {
    private static let key = "widgetMacs"
    private static let service = "PerlaWidget"

    static func save(_ macs: [(WidgetMac, String)]) {
        let old = load().map(\.0.id)
        SharedStore.defaults.set(try? JSONEncoder().encode(macs.map(\.0)), forKey: key)
        for id in old where !macs.contains(where: { $0.0.id == id }) { deleteToken(id) }
        for (mac, token) in macs where readToken(mac.id) != token {
            deleteToken(mac.id)
            let item: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: mac.id,
                kSecAttrAccessGroup as String: SharedStore.appGroup,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecValueData as String: Data(token.utf8),
            ]
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    static func load() -> [(WidgetMac, String)] {
        guard let data = SharedStore.defaults.data(forKey: key),
              let macs = try? JSONDecoder().decode([WidgetMac].self, from: data) else { return [] }
        return macs.compactMap { mac in readToken(mac.id).map { (mac, $0) } }
    }

    private static func readToken(_ id: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecAttrAccessGroup as String: SharedStore.appGroup,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func deleteToken(_ id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecAttrAccessGroup as String: SharedStore.appGroup,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// The widget's push token, which the widget hears about and the app passes on to each Mac.
enum WidgetPushToken {
    private static let key = "widgetPushToken"
    static var current: String? {
        get { SharedStore.defaults.string(forKey: key) }
        set { SharedStore.defaults.set(newValue, forKey: key) }
    }
}
