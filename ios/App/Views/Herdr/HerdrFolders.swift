import PerlaKit
import SwiftUI

// Terminals and agents by the folder they run in, such as every session working on "hiking",
// as the old app grouped them. The home list's first part switches between this and spaces.

/// How the home list arranges terminals. Remembered on this device.
enum HerdrGrouping: String {
    case spaces, folders

    static let key = "herdr.grouping"
}

/// One section per folder, on every Mac.
struct HerdrFolderSections: View {
    @Environment(Fleet.self) private var fleet

    var body: some View {
        let several = fleet.macs.count > 1
        ForEach(fleet.herdrMacs, id: \.macID) { mac in
            if let store = mac.herdr.store, store.isConnected {
                ForEach(store.folders) { folder in
                    Section {
                        ForEach(folder.items) { item in
                            folderRow(item.terminal, store: store, mac: mac, isHelper: false)
                            ForEach(item.helpers) { folderRow($0, store: store, mac: mac, isHelper: true) }
                        }
                    } header: {
                        HStack {
                            Label(folder.name, systemImage: "folder")
                            if several {
                                Spacer()
                                Text(mac.displayName)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("folder-header")
                    }
                }
                if store.folders.isEmpty {
                    Section(mac.displayName) {
                        Text("No terminals are running.").foregroundStyle(HerdrColor.muted).herdrHomeRow(isLabel: true)
                    }
                }
            } else {
                Section {
                    HerdrMacNote(mac: mac).herdrHomeRow(isLabel: true)
                } header: {
                    Label(mac.displayName, systemImage: "laptopcomputer")
                }
            }
        }
    }

    private func folderRow(_ terminal: HerdrTerminal, store: HerdrStore, mac: AppModel, isHelper: Bool) -> some View {
        let entry = HerdrEntry(mac: mac, store: store, terminal: terminal)
        return HerdrRowLink(place: entry.id) { HerdrFolderRow(entry: entry, isHelper: isHelper) }
            .modifier(AgentSwipesIfAgent(entry: entry))
            .herdrHomeRow()
            .accessibilityIdentifier("folder-row")
    }
}

/// An agent (status, task, how long) or a plain terminal, in its folder.
private struct HerdrFolderRow: View {
    let entry: HerdrEntry
    let isHelper: Bool

    var body: some View {
        let terminal = entry.terminal
        let title = terminal.isAgent ? terminal.headline : terminal.displayName
        // Who it is when the title is its task, and its space when that isn't just the folder again.
        let space = entry.place?.space.displayName
        let parts = [
            terminal.isAgent && title != terminal.displayName ? terminal.displayName : nil,
            space == HerdrFolder.name(of: terminal.folder, home: entry.store.home) ? nil : space,
        ].compactMap { $0 }
        HStack(spacing: 12) {
            if isHelper {
                Image(systemName: "arrow.turn.down.right").font(.footnote).foregroundStyle(HerdrColor.dim).accessibilityHidden(true)
            }
            Image(systemName: terminal.isAgent ? "sparkles" : "apple.terminal")
                .foregroundStyle(terminal.isAgent ? HerdrColor.blocked : HerdrColor.muted)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold).foregroundStyle(HerdrColor.foreground).lineLimit(1)
                if !parts.isEmpty {
                    Text(parts.joined(separator: " · ")).font(.subheadline).foregroundStyle(HerdrColor.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            AgentMark(terminal: terminal)
            if terminal.isAgent, let since = terminal.statusSince {
                Text(since.herdrAge).font(.subheadline).foregroundStyle(HerdrColor.muted).monospacedDigit()
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityHint(isHelper ? "Helper" : "")
    }
}

/// Pin, mark read and Esc, on agents only: a plain terminal has none of those.
private struct AgentSwipesIfAgent: ViewModifier {
    let entry: HerdrEntry

    func body(content: Content) -> some View {
        if entry.terminal.isAgent { content.herdrAgentSwipes(entry) } else { content }
    }
}
