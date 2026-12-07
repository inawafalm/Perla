import PerlaKit
import SwiftUI

// One space from the Herdr window: its tabs along the top and every pane of the tab on screen, live.
// The home list (HerdrHome.swift) lists the spaces, and starts new ones with the button here.

/// How many agents need you, as Herdr's orange square.
struct HerdrCountBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(HerdrColor.working)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(HerdrColor.working.opacity(0.16), in: .rect(cornerRadius: 6))
            .accessibilityLabel("\(count) need\(count == 1 ? "s" : "") you")
    }
}

/// New Space, on the Mac you pick when there are several.
struct HerdrNewSpaceButton: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    /// The Mac whose folders are being picked from.
    @State private var picking: AppModel?

    private var ready: [AppModel] { fleet.macs.filter { $0.herdr.store?.isConnected == true } }

    var body: some View {
        Group {
            if fleet.macs.count > 1 {
                Menu("New Space", systemImage: "plus") {
                    Section("New Space On") {
                        ForEach(fleet.macs, id: \.macID) { mac in
                            Button(mac.displayName, systemImage: "laptopcomputer") { start(on: mac) }
                                .disabled(mac.herdr.store?.isConnected != true)
                        }
                    }
                }
            } else {
                Button("New Space", systemImage: "plus") { if let mac = fleet.macs.first { start(on: mac) } }
            }
        }
        .disabled(ready.isEmpty)
        .accessibilityIdentifier("new-space")
        .sheet(isPresented: Binding { picking != nil } set: { if !$0 { picking = nil } }) {
            if let mac = picking {
                HerdrFolderPicker(mac: mac) { folder, program in create(on: mac, in: folder, starting: program) }
            }
        }
    }

    /// Asks where first, so it doesn't start somewhere you have to `cd` out of.
    private func start(on mac: AppModel) { picking = mac }

    /// With an agent, the space's first tab starts it in place of a plain terminal.
    private func create(on mac: AppModel, in folder: String, starting program: AgentProgram?) {
        guard let store = mac.herdr.store else { return }
        nav.run {
            let address = try await store.newSpace(folder: folder, argv: program?.launch ?? [], tabName: program?.name ?? "")
            // Beside the sidebar the whole space shows; on a narrow screen, its terminal.
            if nav.isWide || (nav.chatLibrary && program == nil), case .space(let id)? = store.selection {
                nav.open(.space(macID: mac.macID, spaceID: id))
            } else {
                nav.open(.terminal(macID: mac.macID, address: address))
            }
        }
    }
}

/// The agents a Mac has installed, as menu items. Nothing while the Mac hasn't said which it has.
struct HerdrAgentChoices: View {
    let mac: AppModel
    let start: (AgentProgram) -> Void

    var body: some View {
        let installed = mac.agentPrograms.filter(\.installed)
        if !mac.agentPrograms.isEmpty {
            Section("Start an Agent") {
                ForEach(installed) { program in
                    Button(program.name, systemImage: "sparkles") { start(program) }
                }
                if installed.isEmpty {
                    Button("No Agents Installed on This Mac") {}.disabled(true)
                }
            }
        }
    }
}

// MARK: - One space

/// Every pane of a tab, live, in its real arrangement. Needs the space's Mac in the environment.
struct HerdrSpaceScreen: View {
    @Environment(AppModel.self) private var model
    let spaceID: String

    var body: some View {
        if let store = model.herdr.store, let space = store.layout.spaces.first(where: { $0.id == spaceID }) {
            HerdrSpaceContent(store: store, space: space)
        } else if model.herdr.store?.isConnected == true {
            ContentUnavailableView("This Space Is Gone", systemImage: "rectangle.stack", description: Text("It was closed on the Mac."))
                .background(HerdrColor.canvas.ignoresSafeArea())
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(HerdrColor.canvas.ignoresSafeArea())
        }
    }
}

private struct HerdrSpaceContent: View {
    @Environment(AppModel.self) private var model
    @Environment(HerdrNavigator.self) private var nav
    let store: HerdrStore
    let space: HerdrSpace
    @State private var isRenaming = false
    @State private var newName = ""
    @State private var isClosing = false

    private var tab: HerdrTab? {
        space.tabs.first { $0.id == store.selectedTabs[space.id] } ?? space.tabs.first
    }

    /// The pane new ones go beside: the one last looked at, else the last.
    private var focused: String? {
        guard let tab else { return nil }
        let all = tab.root.terminals
        return store.focusedTerminals[tab.id].flatMap { all.contains($0) ? $0 : nil } ?? all.last
    }

    var body: some View {
        Group {
            if let tab {
                HerdrPaneTree(store: store, node: tab.root, tabID: tab.id, macID: model.macID)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .id(tab.id)
            } else {
                ContentUnavailableView("No Tabs", systemImage: "rectangle.stack")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HerdrColor.canvas.ignoresSafeArea())
        .safeAreaBar(edge: .top) {
            HerdrTabStrip(store: store, space: space, selected: tab?.id) { store.selectedTabs[space.id] = $0.id }
        }
        .safeAreaBar(edge: .bottom) { actions }
        .navigationTitle(space.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Rename Tab", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let tab else { return }
                let name = newName.trimmingCharacters(in: .whitespaces)
                nav.run { try await store.rename(tab: tab.id, to: name) }
            }
        } message: {
            Text("Leave it empty to go back to its number.")
        }
        .confirmationDialog("Close This Tab?", isPresented: $isClosing, titleVisibility: .visible) {
            Button("Close Tab", role: .destructive) {
                guard let tab else { return }
                let all = tab.root.terminals
                nav.run { for address in all { try await store.close(address) } }
            }
        } message: {
            Text("Its terminals end, on the Mac too.")
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                guard let focused, let tab else { return }
                // Beside the first pane, then under the last, as the Herdr window fills a tab.
                let below = tab.root.terminals.count > 1
                nav.run { _ = try await store.split(focused, vertically: below) }
            } label: {
                Label("Terminal", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("add-terminal")
            Button {
                newName = tab?.name ?? ""
                isRenaming = true
            } label: {
                Label("Rename", systemImage: "pencil").frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("rename-tab")
            Menu {
                if let focused {
                    Button("Split Right", systemImage: "rectangle.split.2x1") { nav.run { _ = try await store.split(focused, vertically: false) } }
                    Button("Split Down", systemImage: "rectangle.split.1x2") { nav.run { _ = try await store.split(focused, vertically: true) } }
                }
                Divider()
                Button("Close Tab", systemImage: "xmark", role: .destructive) { isClosing = true }
            } label: {
                Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).frame(minWidth: 28)
            }
            .accessibilityIdentifier("tab-actions")
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(HerdrColor.foreground)
        .disabled(tab == nil || !store.isConnected)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// A tab's panes in the arrangement the Herdr window gave them.
private struct HerdrPaneTree: View {
    let store: HerdrStore
    let node: HerdrNode
    let tabID: String
    let macID: String

    var body: some View {
        switch node {
        case .terminal(_, let address):
            HerdrPaneCard(store: store, address: address, tabID: tabID, macID: macID)
        case .row(_, let children):
            HStack(spacing: 10) { ForEach(children, id: \.self) { HerdrPaneTree(store: store, node: $0, tabID: tabID, macID: macID) } }
        case .column(_, let children):
            VStack(spacing: 10) { ForEach(children, id: \.self) { HerdrPaneTree(store: store, node: $0, tabID: tabID, macID: macID) } }
        case .other:
            RoundedRectangle(cornerRadius: 12).fill(HerdrColor.terminal)
                .overlay { Text("Only on the Mac").font(.footnote).foregroundStyle(HerdrColor.dim) }
        }
    }
}

/// One pane, live and small. Tapping it opens it full screen.
private struct HerdrPaneCard: View {
    let store: HerdrStore
    let address: String
    let tabID: String
    let macID: String

    var body: some View {
        let terminal = store.terminals[address]
        let waiting = terminal?.attention == .needsYou
        NavigationLink(value: HerdrPlace.terminal(macID: macID, address: address)) {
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
                RoundedRectangle(cornerRadius: 12).strokeBorder(waiting ? HerdrColor.working : HerdrColor.border, lineWidth: waiting ? 2 : 1)
            }
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded { store.focusedTerminals[tabID] = address })
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens this terminal")
        .accessibilityIdentifier("herdr-pane")
    }
}

/// The mark on a tab: orange when an agent there needs you, a spinner while one works.
struct HerdrAttentionDot: View {
    let attention: HerdrTerminal.Attention?

    var body: some View {
        switch attention {
        case .needsYou?: Circle().fill(HerdrColor.working).frame(width: 7, height: 7).accessibilityLabel("Needs you")
        case .done?: Circle().fill(HerdrColor.done).frame(width: 7, height: 7).accessibilityLabel("Unread")
        case .working?: ProgressView().controlSize(.mini).tint(HerdrColor.working).accessibilityLabel("Working")
        case .idle?, nil: EmptyView()
        }
    }
}
