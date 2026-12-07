import PerlaKit
import SwiftUI

// Herdr mode's front page, laid out as the Mac window's sidebar: the spaces, then every agent by
// what it's doing, then Settings, Add Mac and the Mac's own screens. Narrow, it's the whole screen
// and a row pushes its terminal. Wide, it's the sidebar and a row selects.

struct HerdrHomeScreen: View {
    @Environment(HerdrNavigator.self) private var nav
    @Environment(\.herdrInSidebar) private var inSidebar
    @State private var query = ""

    var body: some View {
        HerdrHomeList(query: query)
            .navigationTitle("Perla")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Jump to a terminal…")
            // Narrow, the tab bar has the bots and the Mac, and Settings moves up here.
            .safeAreaBar(edge: .bottom) { if inSidebar { HerdrHomeFooter() } }
            .toolbar {
                if !inSidebar {
                    ToolbarItem(placement: .topBarTrailing) { HerdrSettingsButton() }
                }
            }
    }
}

/// Settings, from the top of a tab's first screen. Adding a Mac is in there.
struct HerdrSettingsButton: View {
    @Environment(HerdrNavigator.self) private var nav

    var body: some View {
        Button("Settings", systemImage: "gearshape") { nav.showsSettings = true }
            .accessibilityIdentifier("herdr-settings")
    }
}

private struct HerdrHomeList: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @Environment(HerdrAnswers.self) private var answers
    @Environment(\.herdrInSidebar) private var inSidebar
    @Environment(\.isSearching) private var isSearching
    @AppStorage(HerdrGrouping.key) private var grouping = HerdrGrouping.spaces
    let query: String

    /// The agents' groups, in the order they want you: as the Mac's sidebar titles them.
    private static let groups: [(title: String, attention: HerdrTerminal.Attention, color: SwiftUI.Color)] = [
        ("Needs you", .needsYou, HerdrColor.blocked), ("Done", .done, HerdrColor.done),
        ("Working", .working, HerdrColor.working), ("Idle", .idle, HerdrColor.muted),
    ]

    var body: some View {
        @Bindable var nav = nav
        Group {
            if inSidebar {
                List(selection: $nav.selection) { rows }.listStyle(.sidebar)
            } else {
                List { rows }
                    .listStyle(.plain)
                    .environment(\.defaultMinListRowHeight, 30)
            }
        }
        .scrollContentBackground(.hidden)
        .background(HerdrColor.chrome.ignoresSafeArea())
        .refreshable { for mac in fleet.macs { mac.herdr.resume() } }
    }

    @ViewBuilder
    private var rows: some View {
        if isSearching || !query.isEmpty {
            HerdrJumpResults(query: query)
        } else {
            // Narrow, bots have a tab of their own.
            if inSidebar, fleet.hasBots { BotsSection() }
            HStack {
                HerdrGroupingMenu()
                Spacer()
                HerdrNewSpaceButton().labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(HerdrColor.muted)
            }
            .herdrHomeRow(isLabel: true)
            if grouping == .folders { HerdrFolderSections() } else { spaces }
            title("Agents").padding(.top, 10)
            agents
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(HerdrColor.muted)
            .accessibilityAddTraits(.isHeader)
            .herdrHomeRow(isLabel: true)
    }

    /// Every Mac's spaces, under the Mac's name when there are several.
    @ViewBuilder
    private var spaces: some View {
        ForEach(fleet.herdrMacs, id: \.macID) { mac in
            if fleet.macs.count > 1 {
                Label(mac.displayName, systemImage: "laptopcomputer")
                    .font(.footnote)
                    .foregroundStyle(HerdrColor.dim)
                    .herdrHomeRow(isLabel: true)
            }
            if let store = mac.herdr.store, store.isConnected {
                ForEach(store.layout.spaces) { space in
                    HerdrHomeSpaceRow(mac: mac, store: store, space: space)
                }
                if store.layout.spaces.isEmpty {
                    Text("No spaces yet. The plus starts one.")
                        .font(.subheadline)
                        .foregroundStyle(HerdrColor.dim)
                        .herdrHomeRow(isLabel: true)
                }
            } else {
                HerdrMacNote(mac: mac).herdrHomeRow(isLabel: true)
            }
        }
    }

    /// Every Mac's agents: pinned, then by what they need from you.
    @ViewBuilder
    private var agents: some View {
        let entries = fleet.herdrInbox
        let pinned = entries.filter(\.terminal.isPinned)
        if !pinned.isEmpty { group("Pinned", HerdrColor.muted, pinned) }
        ForEach(Self.groups, id: \.title) { item in
            let matching = entries.filter { !$0.terminal.isPinned && $0.terminal.attention == item.attention }
            if !matching.isEmpty { group(item.title, item.color, matching) }
        }
        if entries.isEmpty {
            Text("Agents on your Macs show up here when they report what they're doing.")
                .font(.subheadline)
                .foregroundStyle(HerdrColor.dim)
                .herdrHomeRow(isLabel: true)
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ color: SwiftUI.Color, _ entries: [HerdrEntry]) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(color)
            Text("\(entries.count)").foregroundStyle(HerdrColor.dim).monospacedDigit()
        }
        .font(.footnote.weight(.medium))
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("agents-group")
        .herdrHomeRow(isLabel: true)
        ForEach(entries) { entry in
            HerdrRowLink(place: entry.id) {
                HerdrHomeAgentRow(entry: entry, showsMac: fleet.macs.count > 1)
            }
            .herdrAgentSwipes(entry)
            .herdrHomeRow()
            .accessibilityIdentifier(inSidebar ? "sidebar-agent-row" : "inbox-row")
            // Its own row, so its buttons don't open the terminal the way the row does.
            if answers.asks(entry) {
                HerdrAnswerBar(entry: entry)
                    .herdrHomeRow(isLabel: true)
                    .accessibilityIdentifier(inSidebar ? "sidebar-answer-bar" : "answer-bar")
            }
        }
    }
}

/// A space, as the Mac's sidebar lists it. Narrow, it opens straight on the terminal of its tab
/// last shown here, with the space's tabs along the top.
private struct HerdrHomeSpaceRow: View {
    @Environment(HerdrNavigator.self) private var nav
    @Environment(\.herdrInSidebar) private var inSidebar
    let mac: AppModel
    let store: HerdrStore
    let space: HerdrSpace

    var body: some View {
        let place = HerdrPlace.space(macID: mac.macID, spaceID: space.id)
        if inSidebar {
            label.tag(place).accessibilityIdentifier("sidebar-space-row")
        } else {
            Button {
                nav.push(store.front(of: space).map { .terminal(macID: mac.macID, address: $0) } ?? place)
            } label: {
                label.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .herdrHomeRow()
            .accessibilityIdentifier("space-row")
        }
    }

    private var label: some View {
        let addresses = space.tabs.flatMap(\.root.terminals)
        let waiting = addresses.count { store.terminals[$0]?.attention == .needsYou }
        let working = addresses.contains { store.terminals[$0]?.attention == .working }
        return HStack(spacing: 12) {
            SpaceBadge(name: space.displayName, size: 28)
            Text(space.displayName).fontWeight(.medium).foregroundStyle(HerdrColor.foreground).lineLimit(1)
            Spacer(minLength: 4)
            if waiting > 0 {
                HerdrCountBadge(count: waiting)
            } else if working {
                ProgressView().controlSize(.small).tint(HerdrColor.working).accessibilityLabel("Working")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One agent on one line, as the Mac's sidebar draws it: its space, what it's doing, how long ago, and a mark.
private struct HerdrHomeAgentRow: View {
    let entry: HerdrEntry
    let showsMac: Bool

    var body: some View {
        let terminal = entry.terminal
        let title = entry.title
        // What it's doing, unless that's only its name again, and whose it is when there are several Macs.
        let detail = [terminal.headline == title ? nil : terminal.headline, showsMac ? entry.mac.displayName : nil]
            .compactMap { $0 }.joined(separator: " · ")
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.subheadline)
                .foregroundStyle(HerdrColor.blocked)
                .frame(width: 28)
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if terminal.isPinned {
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(HerdrColor.muted).accessibilityLabel("Pinned")
                }
                Text(title).fontWeight(.medium).foregroundStyle(HerdrColor.foreground).layoutPriority(1)
                if !detail.isEmpty { Text("· \(detail)").foregroundStyle(HerdrColor.muted) }
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if let since = terminal.statusSince {
                Text(since.herdrAge).font(.subheadline).foregroundStyle(HerdrColor.muted).monospacedDigit()
            }
            HerdrHomeMark(attention: terminal.attention)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// The mark at the end of an agent's line: a dot when it needs you or finished, a spinner while it
/// works, a ring when it's idle.
private struct HerdrHomeMark: View {
    let attention: HerdrTerminal.Attention

    var body: some View {
        Group {
            switch attention {
            case .needsYou: Circle().fill(HerdrColor.blocked).frame(width: 9, height: 9).accessibilityLabel("Needs you")
            case .done: UnreadDot()
            case .working: ProgressView().controlSize(.small).tint(HerdrColor.working).accessibilityLabel("Working")
            case .idle: Circle().strokeBorder(HerdrColor.dim, lineWidth: 1.5).frame(width: 9, height: 9).accessibilityHidden(true)
            }
        }
        .frame(width: 20)
    }
}

/// "Spaces" or "Folders" over the list's first part, and the menu that switches between them.
struct HerdrGroupingMenu: View {
    @AppStorage(HerdrGrouping.key) private var grouping = HerdrGrouping.spaces

    var body: some View {
        Menu {
            Picker("Group By", selection: $grouping) {
                Label("Spaces", systemImage: "square.grid.2x2").tag(HerdrGrouping.spaces)
                Label("Folders", systemImage: "folder").tag(HerdrGrouping.folders)
            }
        } label: {
            HStack(spacing: 4) {
                Text(grouping == .folders ? "Folders" : "Spaces")
                Image(systemName: "chevron.up.chevron.down").font(.caption2).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(HerdrColor.muted)
            .frame(minHeight: 36)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityHint("Groups terminals by space or by folder")
        .accessibilityIdentifier("grouping")
    }
}

/// Settings, Add Mac and the Mac's own screens, in one row under the list.
struct HerdrHomeFooter: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(HerdrColor.border)
            HStack(spacing: 4) {
                button("Settings", "gearshape", id: "herdr-settings") { nav.showsSettings = true }
                button("Add Mac", "plus", id: "add-mac") { fleet.showsAddMac = true }
                button("Mac", "laptopcomputer", id: "show-mac", selected: nav.showsMac) {
                    // With one Mac there's no list to choose from.
                    if fleet.macs.count == 1, fleet.openMacID == nil, let mac = fleet.macs.first { fleet.select(mac) }
                    nav.open(.mac)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .background(HerdrColor.chrome)
    }

    private func button(_ title: String, _ symbol: String, id: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.body).frame(height: 22)
                Text(title).font(.caption2).lineLimit(1)
            }
            .foregroundStyle(selected ? HerdrColor.foreground : HerdrColor.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? HerdrColor.selected : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

extension View {
    /// A row of the home list: flat on the chrome with no rule under it, as in the Mac's sidebar.
    /// A label is a heading or a note, which the wide sidebar must not select.
    func herdrHomeRow(isLabel: Bool = false) -> some View {
        modifier(HerdrHomeRowStyle(isLabel: isLabel))
    }
}

private struct HerdrHomeRowStyle: ViewModifier {
    @Environment(\.herdrInSidebar) private var inSidebar
    let isLabel: Bool

    func body(content: Content) -> some View {
        if !inSidebar {
            content
                .listRowBackground(SwiftUI.Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        } else if isLabel {
            content.selectionDisabled().listRowBackground(SwiftUI.Color.clear)
        } else {
            content
        }
    }
}
