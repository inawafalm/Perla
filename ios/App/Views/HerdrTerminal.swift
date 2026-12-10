import PerlaKit
import SwiftUI

/// One terminal, full screen: the agent's headline and where it lives up top (swipe it for the
/// tab's other panes), the tab's map at the top right, its space's tabs under that as on the Mac
/// (tapping one shows that tab here), the live terminal, and the floating key bar with the keyboard
/// and compose buttons.
/// Needs the terminal's Mac as `.environment(AppModel)`.
struct HerdrTerminalScreen: View {
    @Environment(AppModel.self) private var model
    let address: String

    var body: some View {
        if let store = model.herdr.store {
            HerdrTerminalScreenContent(store: store, start: address)
        } else {
            let missing = ContentUnavailableView("Not Connected", systemImage: "bolt.horizontal.circle", description: Text("This Mac's terminals aren't connected."))
            // Just opened, the Mac is still being reached.
            if case .failed = model.state { missing } else { ChatWaiting { missing } }
        }
    }
}

/// A small live view of one terminal, read-only, at the Mac's size scaled to fit. Watching never
/// resizes anything, and it never takes input.
/// Needs the terminal's Mac as `.environment(AppModel)`.
struct HerdrLivePane: View {
    @Environment(AppModel.self) private var model
    let address: String

    var body: some View {
        if let store = model.herdr.store {
            HerdrLivePaneContent(store: store, address: address).id(address)
        } else {
            Rectangle().fill(HerdrColor.terminal)
        }
    }
}

private struct HerdrLivePaneContent: View {
    let store: HerdrStore
    let address: String
    @State private var mirror: HerdrMirror?

    var body: some View {
        ZStack {
            HerdrColor.terminal
            if let mirror { HerdrMirrorHost(mirror: mirror) }
        }
        .onAppear { if mirror == nil { mirror = HerdrMirror(address: address, store: store) } }
        .accessibilityElement()
        .accessibilityLabel("Live view of \(store.terminals[address]?.displayName ?? "the terminal")")
    }
}

// MARK: - The screen

private struct HerdrTerminalScreenContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.systemColorScheme) private var systemScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(HerdrAnswers.self) private var answers
    @Environment(HerdrNavigator.self) private var nav
    let store: HerdrStore
    let start: String
    @AppStorage("perla.modernSessions") private var modern = true
    @State private var inspectingTerminal = false
    private var chat: Bool { modern && !inspectingTerminal }
    @State private var shown: String?
    /// This screen, as opposed to the same terminal's screen built again in the other look.
    @State private var screenID = UUID()
    @State private var showsPanes = false
    @State private var showsCompose = false
    @State private var swipe: CGFloat = 0
    @State private var showsOutput = false
    @State private var showsSize = false
    @State private var sizeTask: Task<Void, Never>?
    @AppStorage(HerdrFont.key) private var fontSize = HerdrFont.standard
    /// The question the person put away to answer in the terminal. Another question shows its sheet again.
    @State private var putAway: HerdrQuestion.Key?

    private var address: String { shown ?? start }
    private var here: HerdrPlace { .terminal(macID: model.macID, address: address) }

    /// What this terminal's agent is asking, until it's answered.
    private var asking: HerdrQuestion? {
        guard let terminal = store.terminals[address], terminal.status == .blocked, !answers.isSent(here),
              let prompt = answers.prompts[here] else { return nil }
        return HerdrQuestion(place: here, prompt: prompt, since: terminal.statusSince)
    }

    /// The question as a sheet, unless it was put away or another sheet is up.
    private var questionSheet: Binding<HerdrQuestion?> {
        Binding {
            guard !chat, let asking, asking.key != putAway, !showsPanes, !showsOutput else { return nil }
            return asking
        } set: { shown in
            if shown == nil, let asking { putAway = asking.key }
        }
    }
    private var place: (space: HerdrSpace, tab: HerdrTab)? { store.layout.place(of: address) }
    private var panes: [String] { place?.tab.root.terminals ?? [address] }

    var body: some View {
        let surface = chat ? nil : model.herdr.surface(for: address)
        ZStack(alignment: .top) {
            if chat, let session = store.terminals[address] {
                ModernSession(store: store, terminal: session) { inspectingTerminal = true }
                    .id(ModernIdentity(address: address, pid: session.foregroundPID, provider: session.provider, bot: session.labels["perla.bot"]))
            } else if chat {
                // The list of terminals arrives a moment after the connection does.
                ChatWaiting(patience: store.isConnected ? 2 : 8) {
                    ContentUnavailableView("Session unavailable", systemImage: "bubble.left")
                }
                .background(ModernSurface.canvas)
            } else { HerdrColor.terminal.ignoresSafeArea() }
            if let surface {
                HerdrTerminalPane(store: store, surface: surface).id(address)
            }
            if !chat, showsSize { sizeBadge }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if chat, let place {
                tabs(of: place.space, showing: place.tab)
                    .background(ModernSurface.canvas)
            }
        }
        .safeAreaBar(edge: .top) {
            if !chat, let place { tabs(of: place.space, showing: place.tab) }
        }
        .safeAreaBar(edge: .bottom) {
            if let surface { bottomBar(surface) }
        }
        // The terminal itself takes the whole screen; its chat sits beside the sidebar.
        .modifier(GrokFullScreen(active: !chat))
        // With a hardware keyboard, typing goes to the terminal at once, as on the Mac.
        .task(id: HardwareKeyboard.shared.isConnected ? surface.map(ObjectIdentifier.init) : nil) {
            // Once the terminal is on screen.
            try? await Task.sleep(for: .milliseconds(400))
            surface?.focusForHardwareKeyboard()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if chat {
                    Menu {
                        if let space = place?.space {
                            Section(space.displayName) {
                                ForEach(space.tabs.flatMap(\.root.terminals), id: \.self) { next in
                                    if let session = store.terminals[next] {
                                        Button {
                                            if let bot = session.labels["perla.bot"], model.bots.bot(bot) != nil {
                                                nav.push(.bot(macID: model.macID, id: bot))
                                            } else { show(next) }
                                        } label: {
                                            if next == address { Label(session.headline, systemImage: "checkmark") }
                                            else { Text(session.headline) }
                                        }
                                    }
                                }
                            }
                        }
                        Button("All workspaces", systemImage: "folder") {
                            nav.selectModernTab(.projects, atRoot: true)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            SessionMark(provider: store.terminals[address]?.provider)
                            if typeSize.isAccessibilitySize {
                                Text("Chats").font(.headline).lineLimit(1)
                            } else {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(store.terminals[address]?.headline ?? "Session").font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(place?.space.displayName ?? model.displayName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        .frame(maxWidth: typeSize.isAccessibilitySize ? 142 : 250)
                    }
                    .accessibilityLabel("Switch chat, " + (store.terminals[address]?.headline ?? "Session"))
                    .accessibilityIdentifier("workspace-chat-switcher")
                } else { header }
            }
            if chat {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let space = place?.space {
                            Button("Workspace chats", systemImage: "bubble.left.and.bubble.right") {
                                nav.selectModernTab(.projects, atRoot: true)
                                nav.open(.space(macID: model.macID, spaceID: space.id))
                            }
                        }
                        Button("Open terminal", systemImage: "terminal") { inspectingTerminal = true }
                        OpenInWindowButton(target: .init(kind: .terminal, macID: model.macID, address: address))
                        if let session = store.terminals[address] {
                            Button(session.isPinned ? "Unpin" : "Pin", systemImage: session.isPinned ? "pin.slash" : "pin") {
                                store.setPinned(address, !session.isPinned)
                            }
                        }
                        SessionModePicker(modern: $modern)
                    } label: { Label("Session options", systemImage: "ellipsis") }
                }
            }
            if let surface {
                ToolbarItem(placement: .topBarTrailing) { terminalMenu(surface) }
            }
            if !chat, let place {
                ToolbarItem(placement: .topBarTrailing) { mapButton(place.tab) }
            }
        }
        .toolbarColorScheme(chat ? systemScheme : .dark, for: .navigationBar)
        .tint(chat ? Color.primary : HerdrColor.accent)
        .environment(\.colorScheme, chat ? systemScheme : .dark)
        .task(id: modern && model.state == .connected) {
            if chat, model.state == .connected { await model.refreshAgentPrograms() }
        }
        .sheet(isPresented: $showsPanes) {
            if let place {
                HerdrTabPanesSheet(store: store, space: place.space, tab: place.tab, current: address) { show($0) }
                    .environment(model)
            }
        }
        .sheet(isPresented: $showsOutput) {
            HerdrOutputSheet(store: store, address: address) { surface?.view.visibleText() ?? "" }
        }
        .sheet(item: questionSheet) { question in
            HerdrQuestionSheet(question: question, terminal: store.terminals[address]) { choice in
                // "Type something" and "Chat about this" are answered in words next.
                if choice.asksForWords { withAnimation(.snappy) { showsCompose = true } }
            }
            .environment(answers)
        }
        .onChange(of: modern) { inspectingTerminal = false }
        .onChange(of: address) { putAway = nil; inspectingTerminal = false }
        // The tabs and pane swipes change the terminal without leaving this screen.
        .onChange(of: address, initial: true) { nav.look(at: here, by: screenID) }
        // Switching looks builds this screen again; the old one going away mustn't clear the new one's.
        .onDisappear { nav.stopLooking(by: screenID) }
        // A new size redraws the question, wrapped for it.
        .onChange(of: store.terminals[address].map { [$0.cols, $0.rows] }) { answers.look(at: here) }
        .onChange(of: fontSize) { flashSize() }
        .onAppear(perform: markSeen)
        .onChange(of: address, markSeen)
        .onChange(of: store.terminals[address]?.turn, markSeen)
        .onChange(of: scenePhase, markSeen)
        .onChange(of: showsPanes, markSeen)
    }

    /// Herdr's rule: only while it's really in front of someone.
    private func markSeen() {
        guard scenePhase == .active, !showsPanes else { return }
        store.markSeen(address)
    }

    // MARK: Header

    private var header: some View {
        let terminal = store.terminals[address]
        let index = panes.firstIndex(of: address) ?? 0
        return VStack(spacing: 2) {
            Text(terminal?.headline ?? "Terminal")
                .font(.headline)
                .foregroundStyle(HerdrColor.foreground)
                .lineLimit(1)
                .accessibilityIdentifier("terminal-title")
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(HerdrColor.muted)
                .lineLimit(1)
            if panes.count > 1 {
                HStack(spacing: 4) {
                    ForEach(panes.indices, id: \.self) { item in
                        Circle()
                            .fill(item == index ? HerdrColor.foreground : HerdrColor.dim)
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.top, 2)
            }
        }
        .offset(x: swipe)
        .padding(.horizontal, 8)
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in swipe = value.translation.width / 3 }
                .onEnded { value in
                    let distance = value.predictedEndTranslation.width
                    withAnimation(.snappy) { swipe = 0 }
                    if distance < -60 { move(1) } else if distance > 60 { move(-1) }
                }
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue(panes.count > 1 ? "Pane \(index + 1) of \(panes.count)" : "")
        .accessibilityHint(panes.count > 1 ? "Swipe up or down for the tab's other panes." : "")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(1)
            case .decrement: move(-1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("terminal-header")
    }

    private var subtitle: String {
        [place?.space.displayName, model.displayName].compactMap { $0 }.joined(separator: " · ")
    }

    private func mapButton(_ tab: HerdrTab) -> some View {
        let waiting = Set(tab.root.terminals.filter { store.terminals[$0]?.attention == .needsYou })
        return Button {
            showsPanes = true
        } label: {
            TabMapView(node: tab.root, highlighted: address, needsYou: waiting)
                .frame(width: 26, height: 22)
        }
        .accessibilityLabel("All Panes of This Tab")
        .accessibilityIdentifier("tab-map")
    }

    /// The next or previous pane of the tab, without wrapping around.
    private func move(_ step: Int) {
        guard let index = panes.firstIndex(of: address) else { return }
        let next = index + step
        guard panes.indices.contains(next) else { return }
        show(panes[next])
    }

    private func show(_ next: String) {
        guard next != address else { return }
        if let place = store.layout.place(of: next) {
            store.selectedTabs[place.space.id] = place.tab.id
            store.focusedTerminals[place.tab.id] = next
        }
        shown = next
    }

    // MARK: Tabs

    /// The space's tabs, as along the top of the Mac's window. Choosing one shows the pane of it
    /// last looked at, here.
    private func tabs(of space: HerdrSpace, showing tab: HerdrTab) -> some View {
        HerdrTabStrip(
            store: store, space: space, selected: tab.id, inChat: chat,
            choose: { tab in
                if let front = store.front(of: tab) { show(front) }
            },
            // A new tab says where it is itself, before the layout has it.
            started: { shown = $0 },
            closing: { leave($0, in: space) })
    }

    /// Moves off a tab that's about to close: to the one after it, else the one before, else back.
    private func leave(_ tab: HerdrTab, in space: HerdrSpace) {
        guard tab.id == place?.tab.id, let index = space.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let others = space.tabs.filter { $0.id != tab.id }
        let next = others.indices.contains(index) ? others[index] : others.last
        if let front = next.flatMap({ store.front(of: $0) }) { show(front) } else { dismiss() }
    }

    // MARK: Menu

    private struct ModernIdentity: Hashable {
        let address: String
        let pid: Int32?
        let provider: SessionProvider?
        let bot: String?
    }

    private func terminalMenu(_ surface: HerdrSurface) -> some View {
        Menu {
            if modern {
                Button("Back to chat", systemImage: "bubble.left") { inspectingTerminal = false }
            }
            SessionModePicker(modern: $modern)
            OpenInWindowButton(target: .init(kind: .terminal, macID: model.macID, address: address))
            ControlGroup {
                Button("Smaller Text", systemImage: "textformat.size.smaller") { surface.setFontSize(CGFloat(fontSize - 1)) }
                    .disabled(fontSize <= HerdrFont.range.lowerBound)
                    .accessibilityIdentifier("text-smaller")
                Button("Larger Text", systemImage: "textformat.size.larger") { surface.setFontSize(CGFloat(fontSize + 1)) }
                    .disabled(fontSize >= HerdrFont.range.upperBound)
                    .accessibilityIdentifier("text-larger")
            }
            Section {
                Button("Copy Visible Text", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = surface.view.visibleText()
                }
                .accessibilityIdentifier("copy-visible")
                Button("Share Output", systemImage: "square.and.arrow.up") { showsOutput = true }
                    .accessibilityIdentifier("share-output")
            }
        } label: {
            Label("Terminal Options", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("terminal-menu")
    }

    /// The text size for a moment after it changes, since a pinch doesn't say.
    private var sizeBadge: some View {
        Text("\(fontSize.formatted()) pt")
            .font(.footnote.monospacedDigit().weight(.semibold))
            .foregroundStyle(HerdrColor.foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
            .environment(\.colorScheme, .dark)
            .padding(.top, 8)
            .transition(.opacity)
            .accessibilityIdentifier("text-size")
    }

    private func flashSize() {
        withAnimation(.snappy) { showsSize = true }
        sizeTask?.cancel()
        sizeTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) { showsSize = false }
        }
    }

    // MARK: Bottom

    private func bottomBar(_ surface: HerdrSurface) -> some View {
        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 8) {
                if let asking, asking.key == putAway {
                    Button {
                        putAway = nil
                    } label: {
                        Label("Show Question", systemImage: "questionmark.bubble").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityIdentifier("show-question")
                }
                if showsCompose {
                    HerdrComposePanel(store: store, address: address) {
                        withAnimation(.snappy) { showsCompose = false }
                    }
                    .id(address)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                HStack(spacing: 10) {
                    // A hardware keyboard has these keys; the bar would only take room.
                    if !HardwareKeyboard.shared.isConnected {
                        HerdrKeyBar(surface: surface)
                    } else {
                        Spacer(minLength: 0)
                    }
                    roundButton(
                        surface.isKeyboardUp ? "Hide Keyboard" : "Show Keyboard",
                        systemImage: surface.isKeyboardUp ? "keyboard.chevron.compact.down" : "keyboard",
                        id: "show-keyboard"
                    ) {
                        if showsCompose, !surface.isKeyboardUp { withAnimation(.snappy) { showsCompose = false } }
                        surface.toggleKeyboard()
                    }
                    roundButton(showsCompose ? "Close Compose" : "Compose", systemImage: "square.and.pencil", id: "compose", isOn: showsCompose) {
                        withAnimation(.snappy) { showsCompose.toggle() }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .environment(\.colorScheme, .dark)
    }

    private func roundButton(_ title: String, systemImage: String, id: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(isOn ? HerdrColor.accent : HerdrColor.foreground)
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

/// The live terminal, with what to say when it can't be shown.
private struct HerdrTerminalPane: View {
    let store: HerdrStore
    let surface: HerdrSurface

    var body: some View {
        HerdrTerminalHost(surface: surface)
            .accessibilityLabel("Terminal")
            .accessibilityValue(surface.mode == .watching ? "Watching" : "Typing")
            .accessibilityIdentifier("herdr-terminal")
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .overlay { ended }
            .overlay(alignment: .top) { status }
            .overlay(alignment: .bottomTrailing) { jumpToBottom }
            .animation(.snappy, value: surface.isScrolledBack)
    }

    @ViewBuilder
    private var jumpToBottom: some View {
        if surface.isScrolledBack, !surface.hasEnded {
            Button {
                surface.scrollToBottom()
            } label: {
                Image(systemName: "arrow.down")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(HerdrColor.foreground)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .environment(\.colorScheme, .dark)
            .padding(12)
            .transition(.scale.combined(with: .opacity))
            .accessibilityLabel("Jump to Bottom")
            .accessibilityIdentifier("jump-to-bottom")
        }
    }

    @ViewBuilder
    private var ended: some View {
        if surface.hasEnded {
            ContentUnavailableView("This Terminal Has Ended", systemImage: "terminal")
                .background(HerdrColor.terminal)
        }
    }

    @ViewBuilder
    private var status: some View {
        if !surface.hasEnded, let message = !store.isConnected ? "Reconnecting…" : surface.problem {
            Label(message, systemImage: store.isConnected ? "exclamationmark.triangle" : "arrow.trianglehead.2.clockwise")
                .font(.footnote)
                .foregroundStyle(HerdrColor.foreground)
                .lineLimit(2)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 8)
                .environment(\.colorScheme, .dark)
        }
    }
}

