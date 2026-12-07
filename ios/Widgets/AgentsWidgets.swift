import ActivityKit
import PerlaKit
import SwiftUI
import WidgetKit

// The agents widget and the "Perla agents" Live Activity. The views are in App/Shared/AgentsViews.swift,
// so the app can show the same ones.

struct AgentsEntry: TimelineEntry {
    let date: Date
    let overview: AgentsOverview
}

struct AgentsProvider: TimelineProvider {
    static let sample = AgentsEntry(date: .now, overview: AgentsOverview([MacBoard(id: "sample", name: "Mac", board: .sample, updated: .now)]))

    func placeholder(in context: Context) -> AgentsEntry { Self.sample }

    func getSnapshot(in context: Context, completion: @escaping (AgentsEntry) -> Void) {
        completion(context.isPreview ? Self.sample : AgentsEntry(date: .now, overview: AgentsOverview(AgentBoards.load())))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AgentsEntry>) -> Void) {
        // The app reloads this whenever its agents change; a push from a Mac reloads it while the app is closed,
        // and then the widget asks the Macs itself.
        Task {
            let boards = await AgentsFetch.refresh()
            completion(Timeline(entries: [AgentsEntry(date: .now, overview: AgentsOverview(boards))],
                                policy: .after(.now.addingTimeInterval(30 * 60))))
        }
    }
}

struct AgentsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "agents", provider: AgentsProvider()) { entry in
            AgentsWidgetView(overview: entry.overview)
                .containerBackground(for: .widget) { AgentsBackground() }
                .widgetURL(entry.overview.link)
        }
        .configurationDisplayName("Perla Agents")
        .description("Which agents need you, are working, or are done.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
        .pushHandler(AgentsPushHandler.self)
    }
}

/// Keeps the widget's push token where the app can pass it on to each Mac.
struct AgentsPushHandler: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        WidgetPushToken.current = widgets.isEmpty ? nil : pushInfo.token.hexString
    }
}

/// Asks each paired Mac for its board, briefly. Macs that don't answer keep what the app saw last.
enum AgentsFetch {
    static func refresh() async -> [MacBoard] {
        var boards = AgentBoards.load()
        let macs = WidgetAccess.load()
        guard !macs.isEmpty else { return boards }
        await withTaskGroup(of: (WidgetMac, AgentBoard?).self) { group in
            for (mac, token) in macs { group.addTask { (mac, await board(of: mac, token: token)) } }
            for await (mac, board) in group {
                guard let board else { continue }
                let fresh = MacBoard(id: mac.id, name: mac.name, board: board, updated: .now)
                if let index = boards.firstIndex(where: { $0.id == mac.id }) { boards[index] = fresh } else { boards.append(fresh) }
            }
        }
        boards.removeAll { board in !macs.contains { $0.0.id == board.id } }
        AgentBoards.save(boards)
        return boards
    }

    private static func board(of mac: WidgetMac, token: String) async -> AgentBoard? {
        let host = mac.host.contains(":") ? "[\(mac.host)]" : mac.host
        guard let url = URL(string: "ws://\(host):\(mac.port)") else { return nil }
        let task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        // A widget gets a few seconds; a Mac that's asleep or off Tailscale shouldn't use them all.
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(5))
            task.cancel(with: .goingAway, reason: nil)
        }
        defer {
            watchdog.cancel()
            task.cancel(with: .normalClosure, reason: nil)
        }
        do {
            // The list, not only the few a Live Activity carries. A Mac whose helper is older doesn't
            // answer that, and the widget keeps what the app saw last.
            for frame in [ClientFrame(id: 1, request: .hello(token: token, role: .widget, version: PDProtocol.version)),
                          ClientFrame(id: 2, request: .agentRoster)] {
                try await task.send(.string(String(decoding: try PDProtocol.encoder.encode(frame), as: UTF8.self)))
            }
            while true {
                guard case .string(let text) = try await task.receive(),
                      let frame = try? PDProtocol.decoder.decode(ServerFrame.self, from: Data(text.utf8)),
                      case .response(let id, let result) = frame else { continue }
                if id == 1, case .error = result { return nil }
                if id == 2 {
                    if case .agentBoard(let board) = result { return board }
                    return nil
                }
            }
        } catch {
            return nil
        }
    }
}

// MARK: - Live Activity

struct AgentsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentsActivityAttributes.self) { context in
            AgentsActivityView(macName: context.attributes.macName, macID: context.attributes.macID, board: context.state)
                .activityBackgroundTint(AgentTint.canvas.opacity(0.94))
                .activitySystemActionForegroundColor(AgentTint.accent)
                .widgetURL(link(context))
        } dynamicIsland: { context in
            let board = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AgentsIsland.Leading(board: board).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    AgentsIsland.Trailing(board: board).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    AgentsIsland.Bottom(board: board, macID: context.attributes.macID)
                }
            } compactLeading: {
                AgentsIsland.Symbol(board: board)
            } compactTrailing: {
                AgentsIsland.Counts(board: board)
            } minimal: {
                AgentsIsland.Symbol(board: board)
            }
            .widgetURL(link(context))
            .keylineTint(AgentTint.color(board.headline))
        }
    }

    /// The most urgent agent's terminal, else the inbox.
    private func link(_ context: ActivityViewContext<AgentsActivityAttributes>) -> URL {
        context.state.agents.first.map { AgentLinks.terminal($0.id, mac: context.attributes.macID) } ?? AgentLinks.inbox
    }
}

#Preview("Small", as: .systemSmall) {
    AgentsWidget()
} timeline: {
    AgentsProvider.sample
}

#Preview("Medium", as: .systemMedium) {
    AgentsWidget()
} timeline: {
    AgentsProvider.sample
}

#Preview("Large", as: .systemLarge) {
    AgentsWidget()
} timeline: {
    AgentsProvider.sample
}

#Preview("Lock Screen", as: .content, using: AgentsActivityAttributes(macID: "sample", macName: "MacBook Pro")) {
    AgentsLiveActivity()
} contentStates: {
    AgentBoard.sample
}

#Preview("Island", as: .dynamicIsland(.expanded), using: AgentsActivityAttributes(macID: "sample", macName: "MacBook Pro")) {
    AgentsLiveActivity()
} contentStates: {
    AgentBoard.sample
}
