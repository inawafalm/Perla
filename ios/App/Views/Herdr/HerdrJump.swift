import PerlaKit
import SwiftUI

// "Jump to a terminal…": every terminal on every Mac, helpers under the agent that started them.

struct HerdrJumpResults: View {
    @Environment(Fleet.self) private var fleet
    let query: String

    /// A terminal nobody started, and the helpers it started.
    private struct JumpGroup: Identifiable {
        let top: HerdrEntry
        let helpers: [HerdrEntry]
        var id: HerdrPlace { top.id }
    }

    private var groups: [JumpGroup] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return fleet.macs.flatMap { mac -> [JumpGroup] in
            guard let store = mac.herdr.store else { return [] }
            let live = store.terminals.values.filter(\.isLive)
            let tops = live.filter { terminal in
                guard let parent = terminal.parent else { return true }
                return store.terminals[parent]?.isLive != true
            }
            return tops
                .map { top in
                    JumpGroup(top: HerdrEntry(mac: mac, store: store, terminal: top),
                          helpers: store.helpers(of: top.address).map { HerdrEntry(mac: mac, store: store, terminal: $0) })
                }
                .filter { group in words.isEmpty || ([group.top] + group.helpers).contains { Self.matches($0, words) } }
                .sorted { a, b in Self.order(a.top) < Self.order(b.top) }
        }
    }

    /// In the order of the Mac's spaces and tabs, then the rest.
    private static func order(_ entry: HerdrEntry) -> String {
        let spaces = entry.store.layout.spaces
        guard let place = entry.place, let space = spaces.firstIndex(where: { $0.id == place.space.id }),
              let tab = place.space.tabs.firstIndex(where: { $0.id == place.tab.id }) else {
            return "9999-" + entry.terminal.address
        }
        return String(format: "%04d-%04d-", space, tab) + entry.terminal.address
    }

    private static func matches(_ entry: HerdrEntry, _ words: [String]) -> Bool {
        let terminal = entry.terminal
        let haystack = [
            entry.title, entry.place?.tab.name ?? "", terminal.headline, terminal.displayName,
            terminal.program ?? "", terminal.folder, entry.mac.displayName,
        ].joined(separator: " ").lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }

    var body: some View {
        let groups = groups
        Section(query.isEmpty ? "Terminals" : "Matches") {
            ForEach(groups) { group in
                HerdrRowLink(place: group.top.id) { JumpRow(entry: group.top) }
                    .listRowBackground(HerdrCard.fill)
                    .accessibilityIdentifier("jump-row")
                ForEach(group.helpers) { helper in
                    HerdrRowLink(place: helper.id) { HelperRow(entry: helper) }
                        .listRowBackground(HerdrCard.fill)
                        .accessibilityIdentifier("jump-row")
                }
            }
        }
        if groups.isEmpty {
            Text(query.isEmpty ? "No terminals are running." : "No terminal matches “\(query)”.")
                .foregroundStyle(HerdrColor.muted)
                .listRowBackground(SwiftUI.Color.clear)
        }
    }
}

private struct JumpRow: View {
    let entry: HerdrEntry

    var body: some View {
        let terminal = entry.terminal
        let tabName = entry.place.map { tab in tab.tab.name }.flatMap { $0.isEmpty ? nil : $0 }
        let subtitle = [terminal.isAgent ? terminal.headline : terminal.displayName, entry.mac.displayName]
        HStack(spacing: 12) {
            SpaceBadge(name: entry.title)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.title).fontWeight(.semibold).foregroundStyle(HerdrColor.foreground)
                    if let tabName { Text(tabName).foregroundStyle(HerdrColor.muted) }
                }
                .lineLimit(1)
                Text(subtitle.joined(separator: " · ")).font(.subheadline).foregroundStyle(HerdrColor.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            AgentMark(terminal: terminal)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct HelperRow: View {
    let entry: HerdrEntry

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.turn.down.right")
                .font(.footnote)
                .foregroundStyle(HerdrColor.dim)
                .padding(.leading, 14)
                .accessibilityHidden(true)
            Image(systemName: entry.terminal.isAgent ? "sparkles" : "apple.terminal")
                .foregroundStyle(entry.terminal.isAgent ? HerdrColor.blocked : HerdrColor.muted)
                .accessibilityHidden(true)
            Text(entry.terminal.headline).fontWeight(.semibold).foregroundStyle(HerdrColor.foreground).lineLimit(1)
            Spacer(minLength: 4)
            AgentMark(terminal: entry.terminal)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Helper")
    }
}
