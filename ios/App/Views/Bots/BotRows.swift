import PerlaKit
import SwiftUI

// Bots on the home list, above the spaces: who you talk to comes first. A row is a chat, as in any
// messages app: the bot, its last words, and whether there's something new.

extension EnvironmentValues {
    /// The appearance the phone is in. Herdr's screens are dark whatever it is; the bots' follow it, as Messages does.
    @Entry var systemColorScheme = ColorScheme.dark
}

extension View {
    /// The look of Messages: the phone's own appearance and the system's blue.
    func messagesLook() -> some View { modifier(MessagesLook()) }
}

private struct MessagesLook: ViewModifier {
    @Environment(\.systemColorScheme) private var scheme

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, scheme).tint(.blue)
    }
}

/// The Bots tab, laid out as Messages lays out its conversations: a face, a name, the time, the last
/// words on two lines, and a blue dot by what you haven't read.
struct BotsHomeScreen: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    /// The bot a swipe asked to delete, until you say yes or no.
    @State private var deleting: BotEntry?
    /// The list is shown under the projects the bots are hired for.
    @AppStorage("botsByProject") private var byProject = false

    /// A project and the bots hired for it.
    private struct Group: Identifiable {
        let id: String
        let name: String
        let isProject: Bool
        var rows: [Row]
    }

    /// A bot under a project: it can be under several, so its place there is what names it.
    private struct Row: Identifiable {
        let id: String
        let entry: BotEntry
    }

    /// The projects by name, each with its bots, then the bots hired for none.
    private var groups: [Group] {
        var byPath: [String: Group] = [:]
        var free: [Row] = []
        for entry in fleet.bots {
            if entry.bot.projects.isEmpty { free.append(Row(id: "none|\(entry.id)", entry: entry)) }
            for path in entry.bot.projects {
                // Two Macs can each have a folder at the same path.
                let key = "\(entry.mac.macID)|\(path)"
                byPath[key, default: Group(id: key, name: (path as NSString).lastPathComponent, isProject: true, rows: [])]
                    .rows.append(Row(id: "\(key)|\(entry.id)", entry: entry))
            }
        }
        let projects = byPath.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return projects + (free.isEmpty ? [] : [Group(id: "none", name: "No Project", isProject: false, rows: free)])
    }

    private func row(_ entry: BotEntry) -> some View {
        Button { nav.push(.bot(macID: entry.mac.macID, id: entry.bot.id)) } label: {
            BotChatRow(bot: entry.bot, macName: fleet.macs.count > 1 ? entry.mac.displayName : nil)
        }
        .buttonStyle(.plain)
        // The rule starts where the words do, under the name.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 72 }
        .listRowSeparator(.hidden, edges: .top)
        .listRowBackground(Color(.systemBackground))
        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 16))
        .swipeActions(edge: .leading) {
            if entry.bot.unread > 0 {
                Button("Read", systemImage: "message") { entry.mac.bots.markRead(entry.bot.id) }.tint(.blue)
            }
        }
        // Asked first, and not on a full swipe: a bot takes its memory with it.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash") { deleting = entry }.tint(.red)
        }
        .accessibilityIdentifier("bot-row")
    }

    var body: some View {
        List {
            if byProject {
                // Each project with the bots hired for it. A bot hired for two is under both.
                ForEach(groups) { group in
                    Section {
                        ForEach(group.rows) { row($0.entry) }
                    } header: {
                        HStack {
                            Label(group.name, systemImage: group.isProject ? "folder" : "tray")
                            Spacer()
                            Text(group.rows.count == 1 ? "1 bot" : "\(group.rows.count) bots")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("bot-project")
                    }
                }
            } else {
                ForEach(fleet.bots) { row($0) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemBackground).ignoresSafeArea())
        .overlay {
            if fleet.bots.isEmpty {
                if fleet.hasBots {
                    ContentUnavailableView {
                        Label("No Bots Yet", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("A bot is an agent with its own memory that you message like a person. Hire one for a project and it keeps up with it for you.")
                    } actions: {
                        Button("New Bot") { nav.showsNewBot = true }.buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView("Bots Need a Newer Perla on Your Mac", systemImage: "laptopcomputer.trianglebadge.exclamationmark",
                                           description: Text("Update Perla on the Mac, or wait for it to connect."))
                }
            }
        }
        .confirmationDialog("Delete \(deleting?.bot.name ?? "this bot")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                            titleVisibility: .visible, presenting: deleting) { entry in
            Button("Delete Bot", role: .destructive) {
                nav.run { try await entry.mac.bots.delete(entry.bot.id) }
            }
        } message: { entry in
            Text("Its folder on \(entry.mac.displayName), with its memory and your chat, moves to the Trash there.")
        }
        .refreshable { for mac in fleet.macs { await mac.bots.refresh() } }
        .navigationTitle("Bots")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { HerdrSettingsButton().tint(.primary) }
            if fleet.hasBots { BotApprovalsItem(count: fleet.approvals.count) { nav.showsApprovals = true } }
            ToolbarItem(placement: .topBarTrailing) {
                // The two ways to see them: one list, or under the projects they're hired for.
                Menu("Show", systemImage: byProject ? "folder" : "line.3.horizontal.decrease") {
                    Picker("Show", selection: $byProject) {
                        Label("Bots", systemImage: "bubble.left.and.bubble.right").tag(false)
                        Label("By Project", systemImage: "folder").tag(true)
                    }
                }
                .tint(.primary)
                .disabled(fleet.bots.isEmpty)
                .accessibilityIdentifier("bots-show")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Bot", systemImage: "square.and.pencil") { nav.showsNewBot = true }
                    .tint(.primary)
                    .disabled(!fleet.hasBots)
                    .accessibilityIdentifier("new-bot")
            }
        }
    }
}

/// One conversation in the list.
private struct BotChatRow: View {
    let bot: Bot
    let macName: String?

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(bot.unread > 0 ? Color.blue : .clear)
                .frame(width: 10, height: 10)
                .accessibilityLabel(bot.unread > 0 ? "\(bot.unread) unread" : "")
            BotAvatar(name: bot.name, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(bot.name).font(.headline).lineLimit(1)
                    // Set to look and tell, not to change things.
                    if bot.access == .readOnly {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Read only")
                    }
                    Spacer(minLength: 4)
                    if bot.state == .needsYou {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Needs you in its terminal")
                    }
                    if let date = bot.last?.date {
                        Text(Self.when(date)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                // Two lines, always, so every row is as tall as the next.
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// Its last words; while it works, that it's working; before any, what it's for.
    private var preview: String {
        if bot.state == .working, bot.last?.from != .bot { return "Working…" }
        if let last = bot.last { return last.from == .you ? "You: \(last.summary)" : last.summary }
        return [bot.about.isEmpty ? "Say hello" : bot.about, bot.projectNames.isEmpty ? nil : bot.projectNames.joined(separator: ", "), macName]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The time today, "Yesterday", the weekday this week, then the date, as Messages puts it.
    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 6 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(date: .numeric, time: .omitted)
    }
}

/// The bots of every Mac, and the button that makes one.
struct BotsSection: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @Environment(\.herdrInSidebar) private var inSidebar

    var body: some View {
        HStack {
            Text("Bots")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HerdrColor.muted)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("New Bot", systemImage: "plus") { nav.showsNewBot = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(HerdrColor.muted)
                .frame(minWidth: 44, minHeight: 36)
                .accessibilityIdentifier("new-bot")
        }
        .herdrHomeRow(isLabel: true)
        ForEach(fleet.bots) { entry in
            HerdrRowLink(place: .bot(macID: entry.mac.macID, id: entry.bot.id)) {
                BotRow(bot: entry.bot, macName: fleet.macs.count > 1 ? entry.mac.displayName : nil)
            }
            .herdrHomeRow()
            .accessibilityIdentifier(inSidebar ? "sidebar-bot-row" : "bot-row")
        }
        if fleet.bots.isEmpty {
            Text("No bots yet. The plus makes one: an agent with its own memory that you message like a person.")
                .font(.subheadline)
                .foregroundStyle(HerdrColor.dim)
                .padding(.bottom, 6)
                .herdrHomeRow(isLabel: true)
        }
    }
}

/// One chat: the bot's face and name, its last words, when, and what's new.
struct BotRow: View {
    let bot: Bot
    let macName: String?

    var body: some View {
        HStack(spacing: 10) {
            BotAvatar(name: bot.name, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(bot.name).fontWeight(.medium).foregroundStyle(HerdrColor.foreground).layoutPriority(1)
                    // The projects it's hired for.
                    if !bot.projects.isEmpty {
                        Text(bot.projectNames.joined(separator: ", ")).font(.subheadline).foregroundStyle(HerdrColor.dim)
                    }
                }
                Text(preview).font(.subheadline).foregroundStyle(HerdrColor.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if let date = bot.last?.date {
                Text(date.herdrAge).font(.subheadline).foregroundStyle(HerdrColor.muted).monospacedDigit()
            }
            mark.frame(minWidth: 20)
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }

    /// Its last words, else what it's for.
    private var preview: String {
        if let last = bot.last {
            let text = last.summary.replacingOccurrences(of: "\n", with: " ")
            return last.from == .you ? "You: \(text)" : text
        }
        return [bot.about.isEmpty ? "Say hello" : bot.about, macName].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var mark: some View {
        if bot.state == .needsYou {
            Circle().fill(HerdrColor.blocked).frame(width: 9, height: 9).accessibilityLabel("Needs you in its terminal")
        } else if bot.unread > 0 {
            Text("\(bot.unread)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(HerdrColor.done, in: .capsule)
                .accessibilityLabel("\(bot.unread) new")
        } else if bot.state == .working {
            ProgressView().controlSize(.small).tint(HerdrColor.working).accessibilityLabel("Working")
        }
    }
}

/// A bot's face: its initial on its own color, round where a space's badge is square.
struct BotAvatar: View {
    let name: String
    var size: CGFloat = 34

    var body: some View {
        let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        let color = SwiftUI.Color(hex: SpaceBadge.palette[Int(hash % UInt32(SpaceBadge.palette.count))])
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

extension BotState {
    /// Under a bot's name in its chat.
    var label: String {
        switch self {
        case .asleep: "Asleep"
        case .idle: "Here"
        case .working: "Working…"
        case .needsYou: "Needs you in its terminal"
        }
    }
}

struct ModernAgentPin: View {
    static let storageKey = "perla.pinnedAgentIDs"
    @AppStorage(Self.storageKey) private var stored = Data()
    let entry: BotEntry

    var body: some View {
        let pins = (try? JSONDecoder().decode(Set<String>.self, from: stored)) ?? []
        let pinned = pins.contains(entry.id)
        Button(pinned ? "Unpin agent" : "Pin agent", systemImage: pinned ? "pin.slash" : "pin") {
            var updated = pins
            if pinned { updated.remove(entry.id) } else { updated.insert(entry.id) }
            if let data = try? JSONEncoder().encode(updated) { stored = data }
        }
    }
}

struct ModernAgentRow: View {
    let bot: Bot
    let macName: String?
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 40

    private var preview: String {
        if let last = bot.last {
            let text = last.text.isEmpty && last.voice != nil ? "Voice message" : last.summary
            return last.from == .you ? "You: " + text : text
        }
        return bot.about
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            BotAvatar(name: bot.name, size: min(avatarSize, 58))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(bot.name).font(.headline)
                    if bot.access == .readOnly {
                        Image(systemName: "lock").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Read only")
                    }
                    Spacer(minLength: 4)
                    if bot.unread > 0 {
                        Text(bot.unread, format: .number)
                            .font(.caption.bold().monospacedDigit()).padding(.horizontal, 7).padding(.vertical, 2)
                            .background(ModernSurface.userBubble, in: .capsule)
                            .accessibilityLabel("\(bot.unread) unread")
                    }
                }
                if !preview.isEmpty {
                    Text(verbatim: preview).font(.subheadline).lineLimit(2)
                }
                HStack(spacing: 5) {
                    if let provider = SessionProvider(command: bot.brain) {
                        Image("provider-" + provider.rawValue).resizable().scaledToFit().frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    }
                    let summary = [SessionProvider(command: bot.brain)?.name ?? bot.brain] + bot.projectNames + [macName].compactMap { $0 }
                    Text(verbatim: summary.joined(separator: " · ")).lineLimit(2)
                }.font(.caption).foregroundStyle(.secondary)
                if bot.state == .needsYou || bot.state == .working {
                    Label(bot.state == .needsYou ? "Needs your input" : "Working…",
                          systemImage: bot.state == .needsYou ? "exclamationmark.bubble" : "ellipsis")
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .padding(.vertical, 5).multilineTextAlignment(.leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
