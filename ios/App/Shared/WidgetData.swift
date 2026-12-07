import ActivityKit
import Foundation

// Shared by the app and the widget extension.

enum SharedStore {
    static let appGroup = "group.com.example.perla"
    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }
}

/// What the widgets show, written by the app whenever it changes.
struct WidgetSnapshot: Codable {
    struct Mac: Codable, Identifiable {
        var id: String
        var name: String
        var connected: Bool
        var cpu: Double?
        var memory: Double?
        var battery: Int?
        var charging: Bool?
    }

    struct Session: Codable, Identifiable {
        var id: String
        var mac: String
        var project: String
        /// "working", "waitingApproval", "idle", "starting"
        var state: String
    }

    var macs: [Mac] = []
    var sessions: [Session] = []
    var approvals = 0
    var updated = Date.distantPast

    private static let key = "widgetSnapshot"

    static func load() -> WidgetSnapshot {
        guard let data = SharedStore.defaults.data(forKey: key),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else { return WidgetSnapshot() }
        return snapshot
    }

    func save() {
        SharedStore.defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

/// Live Activity: Claude working, or waiting on you, on the lock screen and
/// in the Dynamic Island.
struct ClaudeActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// "working" or "waitingApproval"
        var state: String
        var project: String
        var mac: String
        /// The approval to answer from the lock screen, if any.
        var approvalID: String?
        var macID: String?
        var tool: String?
        var summary: String?
        var pending: Int
        var started: Date
    }
}
