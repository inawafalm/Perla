import PerlaKit
import SwiftUI

/// Every pane of a tab, live, in the tab's own arrangement. Tapping one shows it.
struct HerdrTabPanesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: HerdrStore
    let space: HerdrSpace
    let tab: HerdrTab
    let current: String
    let choose: (String) -> Void

    var body: some View {
        NavigationStack {
            HerdrPaneArrangement(node: tab.root) { address in card(address) }
                .padding(12)
                .background(HerdrColor.canvas.ignoresSafeArea())
                .navigationTitle(title)
                .navigationSubtitle(space.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", systemImage: "checkmark") { dismiss() }
                            .accessibilityIdentifier("tab-panes-done")
                    }
                }
        }
        .preferredColorScheme(.dark)
    }

    private var title: String {
        if !tab.name.isEmpty { return tab.name }
        let number = (space.tabs.firstIndex { $0.id == tab.id } ?? 0) + 1
        return "Tab \(number)"
    }

    private func card(_ address: String) -> some View {
        let terminal = store.terminals[address]
        let isCurrent = address == current
        let waiting = terminal?.attention == .needsYou
        return Button {
            choose(address)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(terminal.map { $0.isAgent ? $0.headline : $0.displayName } ?? "Terminal")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(HerdrColor.foreground)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let terminal { AgentMark(terminal: terminal) }
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                HerdrLivePane(address: address)
                    .allowsHitTesting(false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(HerdrColor.terminal)
            .clipShape(.rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(waiting ? HerdrColor.working : isCurrent ? HerdrColor.accent : HerdrColor.border, lineWidth: waiting || isCurrent ? 2 : 1)
            }
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityHint("Shows this pane")
        .accessibilityIdentifier("tab-pane")
    }
}

/// A tab's tree of panes laid out as rows and columns, sharing room evenly.
struct HerdrPaneArrangement<Pane: View>: View {
    let node: HerdrNode
    let pane: (String) -> Pane
    var spacing: CGFloat = 8

    var body: some View {
        content(node)
    }

    private func content(_ node: HerdrNode) -> AnyView {
        switch node {
        case .terminal(_, let address):
            AnyView(pane(address))
        case .row(_, let children):
            AnyView(HStack(spacing: spacing) { ForEach(children, id: \.self) { content($0) } })
        case .column(_, let children):
            AnyView(VStack(spacing: spacing) { ForEach(children, id: \.self) { content($0) } })
        case .other:
            AnyView(
                RoundedRectangle(cornerRadius: 12)
                    .fill(HerdrColor.raised)
                    .overlay { Text("Only on the Mac").font(.footnote).foregroundStyle(HerdrColor.dim) })
        }
    }
}
