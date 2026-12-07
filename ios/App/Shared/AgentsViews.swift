import PerlaKit
import SwiftUI
import WidgetKit

// How the agents look at a glance: on the Lock Screen, in StandBy, in the Dynamic Island and in the
// widgets. One agent leads, the one you'd act on first, and the rest stay small: a bar with a segment
// for every agent, and a pill for each of the others. Every status color has a symbol beside it, so
// StandBy's red night tint, which takes the colors away, still reads.

extension AgentBoard {
    /// The most urgent thing on the board, for the places with room for one symbol.
    var headline: Status {
        needsYou > 0 ? .needsYou : working > 0 ? .working : .done
    }

    func count(_ status: Status) -> Int {
        switch status {
        case .needsYou: needsYou
        case .working: working
        case .done: done
        }
    }

    var total: Int { needsYou + working + done }

    /// The agent to lead with: the newest of the most urgent kind.
    var lead: Agent? { agents.first { $0.status == headline } ?? agents.first }

    /// The rest of the few the board carries, in inbox order.
    var others: [Agent] { agents.filter { $0.id != lead?.id } }

    /// "2 need you · 3 working", or "All quiet".
    var summary: String { phrases([.needsYou, .working, .done]) ?? "All quiet" }

    /// The summary without the kind the headline already says.
    var rest: String? { phrases([.needsYou, .working, .done].filter { $0 != headline }) }

    private func phrases(_ statuses: [Status]) -> String? {
        let parts = statuses.filter { count($0) > 0 }.map { "\(count($0)) \(AgentTint.phrase($0, count: count($0)))" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension AgentBoard.Agent {
    /// What it's doing. One named after its space says which app it is instead.
    var detail: String { task == space ? (app ?? AgentTint.label(status)) : task }
}

// MARK: - Pieces

/// Perla's pearl, standing in for the icon where there's room for a dot.
struct Pearl: View {
    var size: CGFloat = 11

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [.white, AgentTint.pearl, AgentTint.pearlShade],
                                 center: UnitPoint(x: 0.36, y: 0.3), startRadius: 0, endRadius: size * 0.8))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The pearl, "Perla" and which Mac, small above everything else.
struct AgentsHeader: View {
    let mac: String?
    var trailing: String?
    var large = false

    var body: some View {
        HStack(spacing: large ? 8 : 6) {
            Pearl(size: large ? 15 : 11)
            Text("Perla").fontWeight(.semibold).foregroundStyle(AgentTint.foreground)
            if let mac {
                Text(mac).foregroundStyle(AgentTint.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing).foregroundStyle(AgentTint.muted)
            }
        }
        .font(large ? .subheadline : .caption)
    }
}

/// A status as a round badge.
struct AgentBadge: View {
    let status: AgentBoard.Status
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: AgentTint.glyph(status))
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(AgentTint.color(status))
            .frame(width: size, height: size)
            .background(AgentTint.color(status).opacity(0.2), in: .circle)
            .widgetAccentable()
            .accessibilityLabel(AgentTint.label(status))
    }
}

/// How long: working and waiting count up live; done says when it finished.
struct AgentTime: View {
    let agent: AgentBoard.Agent
    var leading = false

    var body: some View {
        if let since = agent.since {
            switch agent.status {
            case .working, .needsYou:
                // A timer takes all the width it's offered. This gives it the width of the longest
                // it gets, hours included, since nothing redraws it when it passes the hour.
                Text("0:00:00")
                    .monospacedDigit()
                    .hidden()
                    .overlay(alignment: leading ? .leading : .trailing) {
                        Text(since, style: .timer)
                            .monospacedDigit()
                            .multilineTextAlignment(leading ? .leading : .trailing)
                    }
            case .done:
                // When it finished: short, and never out of date between updates.
                Text(since, style: .time)
            }
        } else {
            Text(AgentTint.label(agent.status))
        }
    }
}

/// The agent that leads: what it is, what it's doing, and for how long.
struct AgentLead: View {
    let agent: AgentBoard.Agent

    var body: some View {
        HStack(spacing: 12) {
            AgentBadge(status: agent.status)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.space)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(AgentTint.foreground)
                Text(agent.detail)
                    .font(.subheadline)
                    .foregroundStyle(AgentTint.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                if agent.since != nil {
                    AgentTime(agent: agent)
                        .font(.system(.title2, design: .rounded, weight: .semibold))
                }
                Text(AgentTint.phrase(agent.status, count: 1)).font(.caption.weight(.medium))
            }
            .foregroundStyle(AgentTint.color(agent.status))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(agent.space), \(agent.detail), \(AgentTint.label(agent.status))")
    }
}

/// Every agent as one segment, most urgent first: how the whole Mac is doing in one line.
struct AgentBar: View {
    let board: AgentBoard
    var height: CGFloat = 5

    /// More segments than this are too thin to tell apart.
    static let most = 14

    var body: some View {
        HStack(spacing: 3) {
            if segments.isEmpty {
                Capsule().fill(AgentTint.muted.opacity(0.3))
            }
            ForEach(segments.indices, id: \.self) { index in
                Capsule().fill(AgentTint.color(segments[index]))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(board.summary)
    }

    /// One each; past `most`, in proportion, with no kind left out.
    private var segments: [AgentBoard.Status] {
        let statuses: [AgentBoard.Status] = [.needsYou, .working, .done]
        return statuses.flatMap { status -> [AgentBoard.Status] in
            let count = board.count(status)
            guard count > 0 else { return [] }
            let share = board.total <= Self.most ? count : max(1, count * Self.most / board.total)
            return Array(repeating: status, count: share)
        }
    }
}

/// One of the other agents: its mark and its space.
struct AgentPill: View {
    let agent: AgentBoard.Agent
    var large = false

    var body: some View {
        HStack(spacing: large ? 7 : 4) {
            Image(systemName: AgentTint.glyph(agent.status))
                .font((large ? Font.subheadline : .caption2).weight(.bold))
                .foregroundStyle(AgentTint.color(agent.status))
                .widgetAccentable()
            Text(agent.space)
                .font((large ? Font.title3 : .caption).weight(.semibold))
                .foregroundStyle(AgentTint.foreground)
                .lineLimit(1)
        }
        .padding(.horizontal, large ? 14 : 9)
        .padding(.vertical, large ? 8 : 5)
        .background(AgentTint.color(agent.status).opacity(0.16), in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(agent.space), \(AgentTint.label(agent.status))")
    }
}

/// The other agents, as many as fit, then how many more there are.
struct AgentPills: View {
    let board: AgentBoard
    var large = false
    let link: (AgentBoard.Agent) -> URL

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach([3, 2, 1], id: \.self) { count in
                row(Array(board.others.prefix(count)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ agents: [AgentBoard.Agent]) -> some View {
        // The lead isn't a pill, so it doesn't count as one more.
        let more = board.total - 1 - agents.count
        return HStack(spacing: large ? 10 : 6) {
            ForEach(agents) { agent in
                Link(destination: link(agent)) { AgentPill(agent: agent, large: large) }
            }
            if more > 0 {
                Text("+\(more)")
                    .font((large ? Font.title3 : .caption).weight(.semibold))
                    .foregroundStyle(AgentTint.muted)
                    .padding(.horizontal, large ? 14 : 9)
                    .padding(.vertical, large ? 8 : 5)
                    .background(AgentTint.muted.opacity(0.16), in: .capsule)
                    .accessibilityLabel("\(more) more")
            }
        }
    }
}

/// One agent on a line of a list: its mark, its space, what it's doing, and for how long.
struct AgentRow: View {
    let agent: AgentBoard.Agent
    /// Two lines, with the task under the space, where there's the height for it.
    var tall = false

    var body: some View {
        HStack(spacing: tall ? 10 : 8) {
            AgentBadge(status: agent.status, size: tall ? 30 : 22)
            if tall {
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.space).font(.subheadline.weight(.semibold)).foregroundStyle(AgentTint.foreground)
                    Text(agent.detail).font(.caption).foregroundStyle(AgentTint.muted)
                }
                .lineLimit(1)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(agent.space).font(.subheadline.weight(.semibold)).foregroundStyle(AgentTint.foreground).layoutPriority(1)
                    Text(agent.detail).font(.caption).foregroundStyle(AgentTint.muted)
                }
                .lineLimit(1)
            }
            Spacer(minLength: 6)
            AgentTime(agent: agent)
                .font(.system(tall ? .subheadline : .caption, design: .rounded, weight: .semibold))
                .foregroundStyle(AgentTint.color(agent.status))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(agent.space), \(agent.detail), \(AgentTint.label(agent.status))")
    }
}

/// Several agents one under another, each opening its own terminal, then how many didn't fit.
struct AgentList: View {
    let overview: AgentsOverview
    /// How many lines there's room for.
    let most: Int
    var tall = false

    var body: some View {
        let rows = Array(overview.bySpace.prefix(most))
        let more = overview.board.total - rows.count
        VStack(alignment: .leading, spacing: tall ? 9 : 6) {
            ForEach(rows) { row in
                Link(destination: row.link) { AgentRow(agent: row.agent, tall: tall) }
            }
            if more > 0 {
                Text("+\(more) more")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AgentTint.muted)
            }
        }
    }
}

/// The Lock Screen card and the medium widget with one agent: who leads, how everyone is doing, and who else.
struct AgentsCard: View {
    let mac: String?
    let board: AgentBoard
    var quietTitle = "All quiet"
    var quiet = "Nothing is working or waiting."
    let link: (AgentBoard.Agent) -> URL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentsHeader(mac: mac, trailing: board.total > 1 ? "\(board.total) agents" : nil)
            if let lead = board.lead {
                Link(destination: link(lead)) { AgentLead(agent: lead) }
                AgentBar(board: board)
                if board.total > 1 {
                    AgentPills(board: board, link: link)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(quietTitle).font(.title3.weight(.semibold)).foregroundStyle(AgentTint.foreground)
                    Text(quiet).font(.subheadline).foregroundStyle(AgentTint.muted)
                }
            }
        }
    }
}

// MARK: - Live Activity

/// The Lock Screen and StandBy. StandBy shows it full screen when the phone charges on its side.
struct AgentsActivityView: View {
    @Environment(\.isActivityFullscreen) private var isFullscreen
    let macName: String
    let macID: String
    let board: AgentBoard
    /// StandBy says so itself; previews say it here.
    var fullscreen: Bool?

    var body: some View {
        if fullscreen ?? isFullscreen { standBy } else { lockScreen }
    }

    private func link(_ agent: AgentBoard.Agent) -> URL { AgentLinks.terminal(agent.id, mac: macID) }

    private var lockScreen: some View {
        AgentsCard(mac: macName, board: board, link: link).padding(16)
    }

    /// The count on the left, big enough to read from across the desk; who it is and for how long beside it.
    private var standBy: some View {
        VStack(alignment: .leading, spacing: 14) {
            AgentsHeader(mac: macName, trailing: board.total > 1 ? "\(board.total) agents" : nil, large: true)
            if let lead = board.lead {
                HStack(alignment: .center, spacing: 32) {
                    VStack(alignment: .leading, spacing: -6) {
                        Text("\(board.count(board.headline))")
                            .font(.system(size: 128, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(AgentTint.foreground)
                            .contentTransition(.numericText())
                        HStack(spacing: 10) {
                            AgentBadge(status: board.headline, size: 34)
                            Text(AgentTint.phrase(board.headline, count: board.count(board.headline)))
                                .font(.title.weight(.semibold))
                                .foregroundStyle(AgentTint.color(board.headline))
                        }
                    }
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                    Link(destination: link(lead)) {
                        HStack(alignment: .center, spacing: 20) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(lead.space)
                                    .font(.system(size: 46, weight: .semibold))
                                    .foregroundStyle(AgentTint.foreground)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                                Text(lead.detail)
                                    .font(.title2)
                                    .foregroundStyle(AgentTint.muted)
                                    .lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if lead.since != nil {
                                AgentTime(agent: lead)
                                    .font(.system(size: 54, weight: .semibold, design: .rounded))
                                    .foregroundStyle(AgentTint.color(lead.status))
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                AgentBar(board: board, height: 8)
                if board.total > 1 {
                    AgentPills(board: board, large: true, link: link)
                }
            } else {
                VStack(spacing: 10) {
                    Pearl(size: 56)
                    Text("All quiet").font(.largeTitle.weight(.semibold)).foregroundStyle(AgentTint.foreground)
                    Text("Nothing is working or waiting.").font(.title3).foregroundStyle(AgentTint.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The Dynamic Island's pieces.
enum AgentsIsland {
    struct Symbol: View {
        let board: AgentBoard

        var body: some View {
            Image(systemName: AgentTint.symbol(board.headline))
                .foregroundStyle(AgentTint.color(board.headline))
                .accessibilityLabel(board.summary)
        }
    }

    /// The counts that matter, in their colors: needs you and working, or done when nothing else is.
    struct Counts: View {
        let board: AgentBoard

        var body: some View {
            HStack(spacing: 6) {
                if board.needsYou > 0 { Text("\(board.needsYou)").foregroundStyle(AgentTint.needsYou) }
                if board.working > 0 { Text("\(board.working)").foregroundStyle(AgentTint.working) }
                if !board.isActive { Text("\(board.done)").foregroundStyle(AgentTint.done) }
            }
            .font(.system(.body, design: .rounded, weight: .semibold))
            .monospacedDigit()
            .accessibilityLabel(board.summary)
        }
    }

    /// Opened up: who leads, beside the camera.
    struct Leading: View {
        let board: AgentBoard

        var body: some View {
            HStack(spacing: 8) {
                if let lead = board.lead {
                    AgentBadge(status: lead.status, size: 32)
                    Text(lead.space).font(.headline).foregroundStyle(AgentTint.foreground).lineLimit(1)
                } else {
                    Pearl(size: 14)
                    Text("Perla").font(.headline).foregroundStyle(AgentTint.foreground)
                }
            }
        }
    }

    struct Trailing: View {
        let board: AgentBoard

        var body: some View {
            if let lead = board.lead {
                AgentTime(agent: lead)
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .foregroundStyle(AgentTint.color(lead.status))
            }
        }
    }

    struct Bottom: View {
        let board: AgentBoard
        let macID: String

        var body: some View {
            VStack(alignment: .leading, spacing: 9) {
                if let lead = board.lead {
                    Text(lead.detail)
                        .font(.subheadline)
                        .foregroundStyle(AgentTint.muted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    AgentBar(board: board)
                    if board.total > 1 {
                        AgentPills(board: board) { AgentLinks.terminal($0.id, mac: macID) }
                    }
                } else {
                    Text("All quiet. Nothing is working or waiting.")
                        .font(.subheadline)
                        .foregroundStyle(AgentTint.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 2)
        }
    }
}

// MARK: - Widgets

/// The shell's charcoal behind the widgets.
struct AgentsBackground: View {
    var body: some View {
        LinearGradient(colors: [AgentTint.graphite, AgentTint.canvas], startPoint: .top, endPoint: .bottom)
    }
}

/// Small: the count that matters most. Medium: the Lock Screen's card for one agent, a list of
/// three for more. Large: the list, each space's agents together, over how everyone is doing.
struct AgentsWidgetView: View {
    @Environment(\.widgetFamily) private var widgetFamily
    let overview: AgentsOverview
    /// WidgetKit says; previews say it here.
    var family: WidgetFamily?

    private var board: AgentBoard { overview.board }

    var body: some View {
        switch family ?? widgetFamily {
        case .accessoryInline:
            Label(board.summary, systemImage: AgentTint.symbol(board.headline))
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: AgentTint.symbol(board.headline)).font(.caption)
                    Text("\(board.count(board.headline))")
                        .font(.system(.title2, design: .rounded, weight: .semibold)).monospacedDigit()
                }
            }
            .accessibilityLabel(board.summary)
        case .accessoryRectangular:
            rectangular
        case .systemMedium:
            if overview.rows.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    AgentsHeader(mac: nil, trailing: board.summary)
                    AgentList(overview: overview, most: board.total > 3 ? 2 : 3)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                card.frame(maxHeight: .infinity)
            }
        case .systemLarge:
            if overview.rows.isEmpty {
                card.frame(maxHeight: .infinity, alignment: .top)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    AgentsHeader(mac: nil, trailing: board.summary)
                    AgentBar(board: board)
                    AgentList(overview: overview, most: board.total > 7 ? 6 : 7, tall: true)
                    Spacer(minLength: 0)
                }
            }
        default:
            small
        }
    }

    /// One agent leading, or what to say when there are none.
    private var card: some View {
        AgentsCard(mac: nil, board: board,
                   quietTitle: overview.macs == 0 ? "No Mac paired" : "All quiet",
                   quiet: overview.macs == 0 ? "Pair a Mac in Perla to see its agents here." : "Agents show up here when they work or need you.",
                   link: link)
    }

    /// Two Macs can both have a `t3`: the row knows which Mac.
    private func link(_ agent: AgentBoard.Agent) -> URL {
        overview.rows.first { $0.agent == agent }?.link ?? overview.link
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let lead = board.lead {
                Label("\(board.count(board.headline)) \(AgentTint.phrase(board.headline, count: board.count(board.headline)))",
                      systemImage: AgentTint.symbol(board.headline))
                    .font(.headline)
                    .widgetAccentable()
                Text("\(lead.space) · \(lead.detail)").font(.caption).lineLimit(1)
                if let rest = board.rest {
                    Text(rest).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                Text("Perla").font(.headline).widgetAccentable()
                Text(overview.macs == 0 ? "No Mac paired" : "All quiet").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if board.lead != nil {
                    AgentBadge(status: board.headline, size: 30)
                }
                Spacer(minLength: 0)
                Pearl(size: 13)
            }
            Spacer(minLength: 0)
            if let lead = board.lead {
                Text("\(board.count(board.headline))")
                    .font(.system(size: 46, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(AgentTint.foreground)
                    .contentTransition(.numericText())
                Text(AgentTint.phrase(board.headline, count: board.count(board.headline)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AgentTint.color(board.headline))
                Text(lead.space)
                    .font(.caption)
                    .foregroundStyle(AgentTint.muted)
                    .lineLimit(1)
                Spacer(minLength: 8)
                AgentBar(board: board)
            } else {
                Text(overview.macs == 0 ? "No Mac paired" : "All quiet")
                    .font(.headline)
                    .foregroundStyle(AgentTint.foreground)
                Text(overview.macs == 0 ? "Pair a Mac in Perla to see its agents here." : "Nothing is working or waiting.")
                    .font(.caption)
                    .foregroundStyle(AgentTint.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

extension AgentsOverview {
    /// The rows with each space's agents together, the spaces in the order of their most urgent agent.
    var bySpace: [Row] {
        var spaces: [String] = []
        for row in rows where !spaces.contains(row.agent.space) { spaces.append(row.agent.space) }
        return spaces.flatMap { space in rows.filter { $0.agent.space == space } }
    }

    /// The totals as one board, for the views that show a board.
    var board: AgentBoard { AgentBoard(needsYou: needsYou, working: working, done: done, agents: rows.map(\.agent)) }
}

// MARK: - Samples

extension AgentBoard {
    /// For previews, the widget gallery and screenshots.
    static let sample = AgentBoard(needsYou: 1, working: 2, done: 1, agents: [
        .init(id: "t3", space: "api", task: "Migrate the users table", app: "Claude Code", status: .needsYou, since: .now.addingTimeInterval(-95)),
        .init(id: "t8", space: "docs", task: "Rewrite the setup guide", app: "Claude Code", status: .done, since: .now.addingTimeInterval(-420)),
        .init(id: "t5", space: "web", task: "Fix the flaky retry test", app: "Codex", status: .working, since: .now.addingTimeInterval(-754)),
        .init(id: "t1", space: "infra", task: "Bump dependencies", app: "Claude Code", status: .working, since: .now.addingTimeInterval(-61)),
    ])
}
