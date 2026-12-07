import PerlaKit
import SwiftUI

/// A space's tabs in a row, as along the top of the Mac's window: what runs in each, and a mark
/// when an agent there works or needs you. Tapping one shows it, the plus starts a terminal or an
/// agent in a new one, and holding one renames or closes it.
/// Needs the space's Mac as `.environment(AppModel)`.
struct HerdrTabStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(HerdrNavigator.self) private var nav
    let store: HerdrStore
    let space: HerdrSpace
    /// The tab on screen.
    let selected: String?
    var inChat = false
    let choose: (HerdrTab) -> Void
    /// Told the terminal a new tab started with.
    var started: (String) -> Void = { _ in }
    /// Told before a tab's terminals end, so a screen showing one of them can move off it.
    var closing: (HerdrTab) -> Void = { _ in }
    /// The tab being renamed or closed.
    @State private var target: HerdrTab?
    @State private var isRenaming = false
    @State private var isClosing = false
    @State private var newName = ""

    var body: some View {
        HStack(spacing: 0) {
            scrollingTabs
            if inChat { newTabMenu.padding(.trailing, 6) }
        }
        .overlay(alignment: .bottom) { if inChat { Divider() } }
        .alert("Rename Tab", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let target else { return }
                let name = newName.trimmingCharacters(in: .whitespaces)
                nav.run { try await store.rename(tab: target.id, to: name) }
            }
        } message: {
            Text("Leave it empty to go back to its number.")
        }
        .confirmationDialog("Close This Tab?", isPresented: $isClosing, titleVisibility: .visible) {
            Button("Close Tab", role: .destructive) {
                guard let target else { return }
                closing(target)
                let all = target.root.terminals
                nav.run { for address in all { try await store.close(address) } }
            }
        } message: {
            Text("Its terminals end, on the Mac too.")
        }
    }

    private var scrollingTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(space.tabs.enumerated()), id: \.element.id) { index, tab in
                        pill(tab, number: index + 1).id(tab.id)
                    }
                    if !inChat { newTabMenu }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, inChat ? 2 : 6)
            }
            .scrollIndicators(.hidden)
            // The tab on screen stays in view, however many there are.
            .onChange(of: selected, initial: true) { _, tab in
                guard let tab else { return }
                withAnimation(.snappy) { proxy.scrollTo(tab, anchor: .center) }
            }
        }
    }

    /// Its own name, else its agent's, else its number.
    private func name(of tab: HerdrTab, number: Int) -> String {
        if !tab.name.isEmpty { return tab.name }
        if let agent = tab.root.terminals.compactMap({ store.terminals[$0] }).first(where: \.isAgent) { return agent.displayName }
        return "\(number)"
    }

    private func pill(_ tab: HerdrTab, number: Int) -> some View {
        let isSelected = tab.id == selected
        let terminals = tab.root.terminals.compactMap { store.terminals[$0] }
        let isAgent = terminals.contains(where: \.isAgent)
        return Button {
            choose(tab)
        } label: {
            HStack(spacing: 6) {
                if inChat {
                    let front = store.front(of: tab).flatMap { store.terminals[$0] }
                    SessionMark(provider: front?.provider).accessibilityHidden(true)
                } else {
                    Image(systemName: isAgent ? "sparkles" : "apple.terminal")
                        .font(.caption)
                        .foregroundStyle(isAgent ? HerdrColor.blocked : HerdrColor.muted)
                        .accessibilityHidden(true)
                }
                Text(name(of: tab, number: number)).lineLimit(1).frame(maxWidth: 170)
                HerdrAttentionDot(attention: terminals.map(\.attention).min())
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(inChat ? (isSelected ? Color.primary : Color.primary.opacity(0.70)) : (isSelected ? HerdrColor.foreground : HerdrColor.muted))
            .padding(.horizontal, 12)
            .frame(minHeight: inChat ? 44 : 36)
            .background(isSelected ? (inChat ? ModernSurface.inset : HerdrColor.raised) : .clear, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? (inChat ? Color(.separator) : HerdrColor.border) : .clear) }
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Group {
                Button("Rename", systemImage: "pencil") {
                    target = tab
                    newName = tab.name
                    isRenaming = true
                }
                Button("Close Tab", systemImage: "xmark", role: .destructive) {
                    target = tab
                    isClosing = true
                }
            }
            .disabled(!store.isConnected)
        }
        .accessibilityIdentifier("herdr-tab")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// New tab: a terminal, or an agent this Mac can start, as the Mac's own menu offers.
    private var newTabMenu: some View {
        Menu {
            Button("Terminal", systemImage: "apple.terminal") {
                nav.run { started(try await store.newTab(in: space.id)) }
            }
            HerdrAgentChoices(mac: model) { program in
                nav.run { started(try await store.newTab(in: space.id, argv: program.launch, name: program.name)) }
            }
        } label: {
            Image(systemName: "plus")
                .font(.subheadline)
                .foregroundStyle(inChat ? Color.primary : HerdrColor.muted)
                .frame(width: inChat ? 44 : 36, height: inChat ? 44 : 36)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!store.isConnected)
        .accessibilityLabel("New Tab")
        .accessibilityIdentifier("new-tab")
        .task { await model.refreshAgentPrograms() }
    }
}
