import PerlaKit
import SwiftUI

// Modern, laid out as Grok lays itself out: one main area that opens on a new chat, and a sidebar
// with everything else. Narrow, the sidebar slides in over the screen from ≡ or a swipe from the
// left edge; wide, it sits beside the main area. Grok has no spaces, so Perla's projects take the
// place of its Tasks and Companions: a section of their own at the top of the sidebar, and the pill
// at the top of a new chat that says where it will run.

enum GrokStyle {
    /// The page: white, or black in dark mode.
    static let page = Color(uiColor: .systemBackground)
    /// What floats over the page: the message box, the search field.
    static let card = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.1, alpha: 1) : .white
    })
    /// A chip or a small round button inside a card.
    static let chip = Color.primary.opacity(0.06)
    /// The row of what's open, in the sidebar.
    static let selected = Color.primary.opacity(0.07)
}

extension EnvironmentValues {
    /// Narrow Modern: slides the sidebar in. Nil where the sidebar is beside the screen.
    @Entry var grokOpenSidebar: (() -> Void)? = nil
    /// Wide Modern: shows or hides the sidebar beside the screen, and whether it's showing.
    @Entry var grokToggleSidebar: (() -> Void)? = nil
    @Entry var grokSidebarShown = true
    /// Wide Modern: a full-screen view (a terminal, the Mac's screen) is showing or has gone, by its id.
    @Entry var grokFullScreen: ((UUID, Bool) -> Void)? = nil
}

/// A view that wants the whole screen: beside a sidebar, the sidebar steps aside while it shows and
/// comes back when it goes, unless you showed or hid it yourself in between.
struct GrokFullScreen: ViewModifier {
    @Environment(\.grokFullScreen) private var report
    let active: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { report?(id, active) }
            .onChange(of: active) { _, on in report?(id, on) }
            .onDisappear { report?(id, false) }
    }
}

/// ≡ at the top left of a first screen, as Grok has it; where the sidebar is beside the screen, the
/// iPad's own button to hide it and bring it back.
struct GrokSidebarButton: ToolbarContent {
    @Environment(\.grokOpenSidebar) private var openSidebar
    @Environment(\.grokToggleSidebar) private var toggleSidebar
    @Environment(\.grokSidebarShown) private var sidebarShown

    var body: some ToolbarContent {
        if let openSidebar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Menu", systemImage: "line.3.horizontal", action: openSidebar)
                    .accessibilityIdentifier("grok-menu")
            }
        } else if let toggleSidebar {
            ToolbarItem(placement: .topBarLeading) {
                Button(sidebarShown ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left", action: toggleSidebar)
                    .accessibilityIdentifier("grok-sidebar-toggle")
            }
        }
    }
}

// MARK: - The shell

/// The main area, with the sidebar over it or beside it.
struct ModernLibraryRoot: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    let wide: Bool
    @State private var columns = NavigationSplitViewVisibility.all
    /// Full-screen views showing now, and whether the sidebar was hidden for them (not by you).
    @State private var fullScreens: Set<UUID> = []
    @State private var hidForFullScreen = false

    var body: some View {
        if wide {
            NavigationSplitView(columnVisibility: $columns) {
                GrokSidebar(inColumn: true)
                    .navigationSplitViewColumnWidth(min: 270, ideal: 320, max: 380)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(removing: .sidebarToggle)
            } detail: {
                main
            }
            .navigationSplitViewStyle(.balanced)
            // The sidebar's bar is hidden, and the system's button with it; this one stands in. Set on
            // the split view, so screens pushed in the detail's stack have it too.
            .environment(\.grokSidebarShown, columns != .detailOnly)
            .environment(\.grokToggleSidebar) {
                hidForFullScreen = false
                withAnimation(.snappy(duration: 0.3)) { columns = columns == .detailOnly ? .all : .detailOnly }
            }
            .environment(\.grokFullScreen) { id, on in fullScreen(id, on) }
        } else {
            GeometryReader { area in
                ZStack(alignment: .leading) {
                    main
                        .environment(\.grokOpenSidebar) { show(true) }
                        .accessibilityHidden(nav.sidebarOpen)
                    if nav.sidebarOpen {
                        // ChatGPT's drawer: the screen stays in sight, dimmed; a tap on it closes the drawer.
                        Color.black.opacity(0.22).ignoresSafeArea()
                            .onTapGesture { show(false) }
                            .transition(.opacity)
                            .accessibilityLabel("Close menu")
                            .accessibilityAddTraits(.isButton)
                            .zIndex(1)
                        GrokSidebar(inColumn: false)
                            .frame(width: min(area.size.width * 0.86, 380))
                            .background {
                                UnevenRoundedRectangle(bottomTrailingRadius: 24, topTrailingRadius: 24)
                                    .fill(GrokStyle.page)
                                    .shadow(color: .black.opacity(0.12), radius: 24, x: 4)
                                    .ignoresSafeArea()
                            }
                            .transition(.move(edge: .leading))
                            .zIndex(2)
                            .accessibilityAction(.escape) { show(false) }
                            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                                if drag.translation.width < -70, abs(drag.translation.height) < 60 { show(false) }
                            })
                    }
                }
            }
            .overlay(alignment: .leading) {
                // A swipe in from the left edge opens the sidebar, where a swipe wouldn't go back.
                if !nav.sidebarOpen, atFirstScreen {
                    Color.clear.frame(width: 14).contentShape(.rect)
                        .gesture(DragGesture(minimumDistance: 12).onEnded { drag in
                            if drag.translation.width > 50 { show(true) }
                        })
                }
            }
        }
    }

    private func show(_ open: Bool) {
        withAnimation(.snappy(duration: 0.3)) { nav.sidebarOpen = open }
    }

    /// The sidebar steps aside for a full-screen view, and comes back once none is left.
    private func fullScreen(_ id: UUID, _ on: Bool) {
        if on { fullScreens.insert(id) } else { fullScreens.remove(id) }
        if !fullScreens.isEmpty, columns != .detailOnly {
            hidForFullScreen = true
            withAnimation(.snappy(duration: 0.3)) { columns = .detailOnly }
        } else if fullScreens.isEmpty, hidForFullScreen {
            hidForFullScreen = false
            withAnimation(.snappy(duration: 0.3)) { columns = .all }
        }
    }

    /// Nothing is pushed that a swipe from the edge would go back from.
    private var atFirstScreen: Bool {
        switch nav.modernTab {
        case .projects: nav.homePath.count <= 1
        case .focus, .agents, .more, .spaces: nav.homePath.isEmpty
        case .macs: fleet.openMacID == nil
        }
    }

    @ViewBuilder private var main: some View {
        @Bindable var nav = nav
        switch nav.modernTab {
        case .macs:
            ModernMacsTab()
        case .projects:
            NavigationStack(path: $nav.homePath) { GrokHome().herdrDestinations() }
        case .focus, .agents:
            NavigationStack(path: $nav.homePath) {
                ModernLibrary(tab: nav.modernTab, open: nav.push).grokTabBar().herdrDestinations()
            }
            .id(nav.modernTab)
        case .more:
            NavigationStack(path: $nav.homePath) { GrokMore().herdrDestinations() }.id(nav.modernTab)
        case .spaces:
            NavigationStack(path: $nav.homePath) { GrokProjects().herdrDestinations() }.id(nav.modernTab)
        }
    }
}

/// A chat or project opened from the sidebar is the main area's first screen, as a conversation is
/// in Grok: ≡ in place of Back, and no swipe back to an empty new chat.
struct GrokFirstScreen: ViewModifier {
    @Environment(HerdrNavigator.self) private var nav
    let place: HerdrPlace

    func body(content: Content) -> some View {
        if nav.chatLibrary, nav.modernTab == .projects, nav.homePath.first == place {
            content
                .navigationBarBackButtonHidden(true)
                .toolbar { GrokSidebarButton() }
        } else {
            content
        }
    }
}

// MARK: - Pieces

/// Grok's message box: a rounded card floating over the page with the words on top and a row of
/// controls under them, its own options on the left and send on the right.
struct GrokComposer<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var text: String
    var placeholder = "Ask Anything"
    var focus: FocusState<Bool>.Binding
    var onSubmit: () -> Void
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...(typeSize.isAccessibilitySize ? 3 : 6))
                .focused(focus)
                .returnSends($text, onSubmit)
                .padding(.horizontal, 6)
                .accessibilityIdentifier("grok-composer-field")
            HStack(spacing: 8) {
                leading
                Spacer(minLength: 4)
                trailing
            }
        }
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 10)
        .background(GrokStyle.card, in: .rect(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.07), radius: 18, y: 4)
        // Wide, it keeps a line's length a reader can follow, in the middle.
        .frame(maxWidth: 760)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
    }
}

/// A chip in the message box, such as which agent a new chat starts.
struct GrokChip: View {
    let title: String
    var image: Image? = nil

    var body: some View {
        HStack(spacing: 6) {
            image?.resizable().scaledToFit().frame(width: 16, height: 16)
            Text(verbatim: title).lineLimit(1)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 12).frame(minHeight: 36)
        .background(GrokStyle.chip, in: .capsule)
        .contentShape(.capsule)
    }
}

/// Send: an arrow in a dark circle, gray until there's something to send.
struct GrokSendButton: View {
    let enabled: Bool
    var label = "Send"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(GrokStyle.page)
                .frame(width: 36, height: 36)
                .background(enabled ? Color.primary : Color.primary.opacity(0.22), in: .circle)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/// Stop, while an agent works: a dark pill with a square, in place of send.
struct GrokStopButton: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                Text("Stop").font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(GrokStyle.page)
            .padding(.horizontal, 14).frame(height: 36)
            .background(enabled ? Color.primary : Color.primary.opacity(0.22), in: .capsule)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier("grok-stop")
    }
}

/// Speak: a call with the agent, where Grok starts its voice mode.
struct GrokSpeakButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "waveform").font(.system(size: 14, weight: .semibold))
                Text("Speak").font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(GrokStyle.page)
            .padding(.horizontal, 14).frame(height: 36)
            .background(Color.primary, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bot-call-button")
    }
}

/// "⁘ Thinking • 12s": what an agent is doing, and for how long, over the end of the chat.
struct GrokThinking: View {
    let label: String
    let since: Date?
    var action: (() -> Void)? = nil

    var body: some View {
        let row = HStack(spacing: 8) {
            Image(systemName: "circle.grid.3x3.fill")
                .font(.system(size: 11))
                .symbolEffect(.pulse, options: .repeating)
                .accessibilityHidden(true)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(verbatim: [label, since.map { Self.elapsed(context.date.timeIntervalSince($0)) }].compactMap { $0 }.joined(separator: " • "))
                    .lineLimit(2)
            }
            if action != nil { Image(systemName: "chevron.forward").font(.caption2).accessibilityHidden(true) }
        }
        .font(.subheadline).foregroundStyle(.secondary)
        .frame(minHeight: 44, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        if let action {
            Button(action: action) { row }.buttonStyle(.plain)
        } else {
            row
        }
    }

    static func elapsed(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(s % 60)s" : "\(s / 3600)h \(s / 60 % 60)m"
    }
}

/// Copy, share and read aloud, small and gray under a reply, as under Grok's.
struct GrokReplyActions: View {
    let text: String
    var speak: (() -> Void)? = nil
    @State private var copied = false

    var body: some View {
        HStack(spacing: 4) {
            Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                UIPasteboard.general.string = text
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
            if let speak { Button("Read Aloud", systemImage: "speaker.wave.2", action: speak) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.system(size: 15))
        .foregroundStyle(.secondary)
        .frame(minHeight: 32)
        .environment(\.controlSize, .small)
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
        .modifier(GrokActionHitAreas())
    }
}

/// Each small action keeps a finger-sized target.
private struct GrokActionHitAreas: ViewModifier {
    func body(content: Content) -> some View {
        content.buttonStyle(GrokActionStyle())
    }
}

private struct GrokActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 36, height: 32)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// A round floating button, as along the bottom of Grok's sidebar.
private struct GrokCircleButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 48, height: 48)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(title)
    }
}

/// A dot when something waits on you, a spinner while it works.
private struct GrokMark: View {
    let attention: HerdrTerminal.Attention?

    var body: some View {
        switch attention {
        case .needsYou?, .done?: Circle().fill(.blue).frame(width: 8, height: 8).accessibilityLabel(attention == .needsYou ? "Waiting for you" : "Unread")
        case .working?: ProgressView().controlSize(.mini).accessibilityLabel("Working")
        default: EmptyView()
        }
    }
}

// MARK: - The sidebar

/// Grok's sidebar: who you are at the top, the places under it, then the conversations, and search,
/// settings and a new chat floating along the bottom. Perla's are: your Mac at the top, what needs
/// you, Focus, Agents and Macs, then your projects, then every chat with an agent or a session.
struct GrokSidebar: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    let inColumn: Bool
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var findOpen = false
    @AppStorage("perla.grok.projectsOpen") private var projectsOpen = true
    @AppStorage("perla.grok.chatsOpen") private var chatsOpen = true
    @AppStorage("perla.grok.needsOpen") private var needsOpen = true
    @AppStorage("perla.grok.pinnedOpen") private var pinnedOpen = true
    @AppStorage("perla.pinnedWorkspaceIDs") private var pinnedProjects = Data()
    @AppStorage(ModernAgentPin.storageKey) private var pinnedAgents = Data()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if query.isEmpty { browse } else { results }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(GrokStyle.page)
        .safeAreaBar(edge: .bottom) { footer }
        .refreshable {
            for mac in fleet.macs {
                mac.herdr.resume()
                if mac.state == .connected { await mac.bots.refresh(includingHistory: false) }
            }
        }
    }

    // MARK: Top and bottom

    private var findBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search", text: $query)
                    .focused($searching)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("grok-search-field")
                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary).buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).frame(height: 48)
            .glassEffect(.regular.interactive(), in: .capsule)
            Button("Cancel") { query = ""; searching = false; findOpen = false }.buttonStyle(.plain).padding(.horizontal, 6)
        }
        .padding(.horizontal, 16).padding(.bottom, 8).padding(.top, 4)
    }

    /// ChatGPT's: a blue New, then search and settings together in one capsule. Search opens a field.
    @ViewBuilder private var footer: some View {
        if findOpen || !query.isEmpty {
            findBar
        } else {
            HStack(spacing: 10) {
                Button { go(.projects) } label: {
                    Label("New", systemImage: "square.and.pencil")
                        .font(.body.weight(.semibold)).padding(.horizontal, 8).frame(height: 36)
                }
                .buttonStyle(.glassProminent).tint(.blue)
                .accessibilityIdentifier("grok-new-chat")
                HStack(spacing: 22) {
                    Button("Search", systemImage: "magnifyingglass") { findOpen = true; searching = true }
                        .accessibilityIdentifier("grok-search")
                    Button("Settings", systemImage: "gearshape") { nav.showsSettings = true }
                }
                .labelStyle(.iconOnly).font(.system(size: 19, weight: .medium)).buttonStyle(.plain)
                .padding(.horizontal, 20).frame(height: 48)
                .glassEffect(.regular.interactive(), in: .capsule)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.bottom, 8).padding(.top, 4)
        }
    }

    // MARK: Browsing

    /// ChatGPT's order: the places, then what needs you, your projects, what you pinned, and the chats
    /// by when, the newest first. Agents are in their own place, not among the chats.
    @ViewBuilder private var browse: some View {
        ForEach(fleet.macs, id: \.macID) { mac in
            if let problem = HerdrMacProblem(mac) { macNote(problem, mac: mac) }
        }
        placeRow("Home", symbol: "house", tab: .projects, selected: nav.modernTab == .projects, count: 0)
        placeRow("Agents", symbol: "person.2", tab: .agents, selected: nav.modernTab == .agents,
                 count: fleet.bots.reduce(0) { $0 + $1.bot.unread })
        placeRow("More", symbol: "circle.grid.2x2", tab: .more,
                 selected: [.more, .focus, .macs, .spaces].contains(nav.modernTab), count: 0)

        let needs = fleet.needsYou
        if needs.count > 0 { needsYou(needs) }

        let projects = allProjects
        sectionHeader("Projects", open: $projectsOpen) { HerdrNewSpaceButton().labelStyle(.iconOnly) }
        if projectsOpen {
            ForEach(projects.prefix(5)) { projectRow($0) }
            if projects.count > 5 {
                Button { go(.spaces) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "ellipsis").frame(width: 22).accessibilityHidden(true)
                        Text("All projects (\(projects.count))")
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("grok-all-projects")
            }
            if projects.isEmpty {
                quiet(fleet.herdrMacs.contains { $0.herdr.store?.isConnected == true } ? "No projects yet. Make one with +." : "Projects show here once your Mac is connected.")
            }
        }

        let all = conversations
        let pinned = all.filter(\.pinned)
        if !pinned.isEmpty {
            sectionHeader("Pinned", open: $pinnedOpen) { EmptyView() }
            if pinnedOpen { ForEach(pinned) { conversationRow($0) } }
        }
        let chats = all.filter { !$0.pinned }
        sectionHeader("Chats", open: $chatsOpen) { EmptyView() }
        if chatsOpen {
            let ages: [SessionAge] = [.today, .yesterday, .week, .earlier]
            let byAge = Dictionary(grouping: chats) { SessionAge($0.date) }
            ForEach(ages.compactMap { age in byAge[age].map { (age: age, items: $0) } }, id: \.age) { group in
                Text(group.age.title).font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                ForEach(group.items) { conversationRow($0) }
            }
            if chats.isEmpty, pinned.isEmpty { quiet("Chats in your projects show here.") }
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 8)
    }

    @ViewBuilder private var results: some View {
        let projects = allProjects.filter { matches($0.space.displayName, $0.mac.displayName) }
        let chats = conversations.filter { matches(([$0.title, $0.detail] + $0.tags).joined(separator: "\n")) }
        let count = projects.count + chats.count
        Text(count == 1 ? "1 result for ‘\(query)’" : "\(count) results for ‘\(query)’")
            .font(.subheadline).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
        ForEach(projects) { projectRow($0) }
        ForEach(chats) { conversationRow($0) }
    }

    private func matches(_ values: String...) -> Bool {
        values.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    /// Where a row takes you: one of the places, which starts its own stack.
    private func go(_ tab: LibraryTab) {
        withAnimation(.snappy(duration: 0.3)) { nav.selectModernTab(tab, atRoot: true) }
    }

    private func open(_ place: HerdrPlace) {
        withAnimation(.snappy(duration: 0.3)) { nav.open(place) }
    }

    /// What's open in the main area, so its row is marked.
    private var current: HerdrPlace? {
        nav.modernTab == .projects ? nav.homePath.first : nil
    }

    private func placeRow(_ title: String, symbol: String, tab: LibraryTab, selected: Bool, count: Int) -> some View {
        Button { go(tab) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17)).frame(width: 26).accessibilityHidden(true)
                Text(title).font(.body)
                Spacer(minLength: 4)
                if count > 0 {
                    Text(count, format: .number).font(.caption.bold().monospacedDigit())
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(GrokStyle.chip, in: .capsule)
                        .accessibilityLabel("\(count) unread")
                }
            }
            .padding(.horizontal, 10).frame(minHeight: 46)
            .background(selected ? GrokStyle.selected : .clear, in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("grok-place-" + title)
    }

    /// "Conversations ⌄" in Grok: a quiet title that folds what's under it.
    private func sectionHeader<Trailing: View>(_ title: String, open: Binding<Bool>, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 6) {
            Button { withAnimation(.snappy) { open.wrappedValue.toggle() } } label: {
                HStack(spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Image(systemName: "chevron.forward").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open.wrappedValue ? 90 : 0))
                        .accessibilityHidden(true)
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 36).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(open.wrappedValue ? "Open" : "Folded")
            trailing().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).padding(.top, 18)
    }

    // MARK: Needs you

    private func needsYou(_ needs: HomeAttention) -> some View {
        let urgent = needs.waiting.count + needs.approvals.count > 0
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy) { needsOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("Needs you").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(needs.count, format: .number).font(.caption.bold().monospacedDigit())
                        .foregroundStyle(urgent ? .white : .secondary)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(urgent ? AnyShapeStyle(.blue) : AnyShapeStyle(GrokStyle.chip), in: .capsule)
                    Image(systemName: "chevron.forward").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(needsOpen ? 90 : 0)).accessibilityHidden(true)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10).padding(.top, 18).frame(minHeight: 36).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("needs-you")
            .accessibilityValue(needsOpen ? "Open" : "Folded")
            if needsOpen {
                // Split by who's asking: sessions in your projects, the latest first, then your agents.
                let sessions = (needs.waiting + needs.unread).sorted {
                    ($0.terminal.lastActive ?? .distantPast) > ($1.terminal.lastActive ?? .distantPast)
                }
                if !sessions.isEmpty {
                    needsGroup("Sessions", symbol: "terminal", count: sessions.count)
                    ForEach(sessions.map(Conversation.init(session:))) { conversationRow($0) }
                }
                let agents = needs.approvals.count + needs.calling.count
                if agents > 0 {
                    needsGroup("Agents", symbol: "person.2", count: agents)
                    ForEach(needs.approvals) { approval in
                        Button { nav.showsApprovals = true } label: {
                            GrokRowLabel(title: approval.question.summary,
                                         detail: [approval.bot.name, "Asks you", SessionAge.words(approval.question.date)].joined(separator: " · "),
                                         tags: approval.bot.projectNames, attention: .needsYou, selected: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home-approval")
                    }
                    ForEach(needs.calling.map { Conversation(bot: $0) }) { conversationRow($0) }
                }
            }
        }
        .padding(.bottom, 2)
    }

    /// A kind of thing inside Needs you, in small gray type with how many.
    private func needsGroup(_ title: String, symbol: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Text(verbatim: "· \(count)").monospacedDigit()
            Spacer(minLength: 4)
        }
        .font(.caption.weight(.medium)).foregroundStyle(.tertiary)
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("needs-group-" + title)
    }

    // MARK: Projects

    private var allProjects: [GrokProject] {
        fleet.grokProjects(pinned: (try? JSONDecoder().decode(Set<String>.self, from: pinnedProjects)) ?? [])
    }

    private func projectRow(_ project: GrokProject) -> some View {
        let pins = (try? JSONDecoder().decode(Set<String>.self, from: pinnedProjects)) ?? []
        let pinned = pins.contains(project.id)
        let place = HerdrPlace.space(macID: project.mac.macID, spaceID: project.space.id)
        let waiting = project.terminals.contains { $0.attention == .needsYou }
        let working = project.terminals.contains { $0.attention == .working }
        return Button { open(place) } label: {
            GrokLineRow(title: project.space.displayName, icon: Image(systemName: "folder.fill"),
                        tint: GrokSpaceTag.tint(project.space.displayName),
                        trailing: fleet.macs.count > 1 ? project.mac.displayName : nil, pinned: pinned,
                        attention: waiting ? .needsYou : working ? .working : nil, selected: current == place)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(pinned ? "Unpin Project" : "Pin Project", systemImage: pinned ? "pin.slash" : "pin") {
                var changed = pins
                if pinned { changed.remove(project.id) } else { changed.insert(project.id) }
                if let data = try? JSONEncoder().encode(changed) { pinnedProjects = data }
            }
        }
        .accessibilityIdentifier("modern-project-" + project.space.displayName)
    }

    // MARK: Chats

    /// A chat with an agent or a session, as one row.
    private struct Conversation: Identifiable {
        let id: String
        let place: HerdrPlace
        let title: String
        let detail: String
        /// The projects it works in, shown as tags: a session's own, an agent's hired ones.
        let tags: [String]
        let date: Date
        let attention: HerdrTerminal.Attention?
        let pinned: Bool
        var session: HerdrEntry?
        var bot: BotEntry?

        @MainActor init(session entry: HerdrEntry) {
            let terminal = entry.terminal
            id = "session|" + entry.mac.macID + "|" + terminal.address
            place = entry.id
            title = terminal.headline
            date = terminal.lastActive ?? .distantPast
            detail = terminal.status == .working ? "Working" : terminal.lastActive.map { SessionAge.short($0) } ?? ""
            tags = [entry.place?.space.displayName].compactMap { $0 }.filter { !$0.isEmpty }
            attention = terminal.attention == .idle ? nil : terminal.attention
            pinned = terminal.isPinned
            session = entry
        }

        @MainActor init(bot entry: BotEntry, pinned: Bool = false) {
            id = "bot|" + entry.id
            place = .bot(macID: entry.mac.macID, id: entry.bot.id)
            title = entry.bot.name
            date = entry.bot.last?.date ?? .distantPast
            let preview = entry.bot.last.map { $0.text.isEmpty && $0.voice != nil ? "Voice message" : $0.summary }
            detail = [preview ?? "Agent", entry.bot.last.map { SessionAge.words($0.date) }].compactMap { $0 }.joined(separator: " · ")
            tags = entry.bot.projectNames
            attention = entry.bot.state == .needsYou ? .needsYou : entry.bot.unread > 0 ? .done : entry.bot.state == .working ? .working : nil
            self.pinned = pinned
            bot = entry
        }
    }

    /// Every session and every agent's chat, the last active first. An agent's own terminal is its chat.
    private var conversations: [Conversation] {
        let pins = (try? JSONDecoder().decode(Set<String>.self, from: pinnedAgents)) ?? []
        let sessions = fleet.librarySessions(on: fleet.herdrMacs)
            .filter { $0.terminal.labels["perla.bot"] == nil }
            .map(Conversation.init(session:))
        // An agent's chat is under Agents; one you pinned stays in reach here too.
        let bots = fleet.bots.filter { pins.contains($0.id) }.map { Conversation(bot: $0, pinned: true) }
        return (sessions + bots).sorted { $0.date > $1.date }
    }

    private func conversationRow(_ chat: Conversation) -> some View {
        Button { open(chat.place) } label: {
            GrokRowLabel(title: chat.title, detail: chat.detail, symbol: chat.bot != nil ? "person.crop.circle" : nil,
                         tags: chat.tags, attention: chat.attention, selected: current == chat.place)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let entry = chat.session {
                Button(entry.terminal.isPinned ? "Unpin" : "Pin", systemImage: entry.terminal.isPinned ? "pin.slash" : "pin") {
                    entry.store.setPinned(entry.terminal.address, !entry.terminal.isPinned)
                }
                let inFocus = ModernFocus.shared.contains(entry)
                Button(inFocus ? "Send to Idle" : "Add to Focus", systemImage: inFocus ? "moon.zzz" : "scope") {
                    withAnimation { ModernFocus.shared.toggle(entry) }
                }
                if let space = entry.place?.space {
                    Button("Show Project", systemImage: "folder") { open(.space(macID: entry.mac.macID, spaceID: space.id)) }
                }
            } else if let entry = chat.bot {
                ModernAgentPin(entry: entry)
            }
        }
        .accessibilityIdentifier(chat.bot.map { "modern-agent-row-" + $0.bot.id } ?? "grok-chat-row")
    }

    /// A Mac whose chats aren't there, so a short list isn't read as nothing going on.
    private func macNote(_ problem: HerdrMacProblem, mac: AppModel) -> some View {
        HStack(spacing: 10) {
            Image(systemName: problem.isLoading ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle")
                .frame(width: 26).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(verbatim: mac.displayName + ": " + problem.text).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let retry = problem.retry { Button("Try Again", action: retry).font(.subheadline).buttonStyle(.borderless) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }
}

/// A row of Grok's sidebar: the title, and when under it in small gray type.
private struct GrokRowLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let detail: String
    var symbol: String? = nil
    var tags: [String] = []
    let attention: HerdrTerminal.Attention?
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.body).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                HStack(spacing: 4) {
                    // At most two projects, so the rest of the line still shows.
                    ForEach(tags.prefix(2), id: \.self) { GrokSpaceTag(name: $0) }
                    if tags.count > 2 { Text(verbatim: "+\(tags.count - 2)").font(.caption2.weight(.medium)) }
                    if let symbol { Image(systemName: symbol).imageScale(.small).accessibilityHidden(true) }
                    Text(verbatim: detail).lineLimit(1).layoutPriority(-1)
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            GrokMark(attention: attention)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(selected ? GrokStyle.selected : .clear, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
        .multilineTextAlignment(.leading)
    }
}

/// A project's name as a small tag. The same name gets the same color everywhere, so a project is
/// known at a glance down a long list of chats.
struct GrokSpaceTag: View {
    let name: String

    var body: some View {
        let tint = Self.tint(name)
        HStack(spacing: 3) {
            Image(systemName: "folder.fill").imageScale(.small).accessibilityHidden(true)
            // Cut short by hand: a frame would stretch every tag to its widest.
            Text(verbatim: name.count > 18 ? name.prefix(17) + "…" : name).lineLimit(1)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(tint.opacity(0.14), in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Project \(name)")
    }

    /// A color picked from the name itself, not Swift's hash, which changes every launch.
    static func tint(_ name: String) -> Color {
        let colors: [Color] = [.blue, .purple, .pink, .orange, .teal, .green, .indigo, .mint, .cyan, .brown, .red]
        let sum = name.lowercased().unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF }
        return colors[sum % colors.count]
    }
}

/// One line of the sidebar, as ChatGPT's: an icon in its color, the name, and a mark when it wants you.
private struct GrokLineRow: View {
    let title: String
    let icon: Image
    let tint: Color
    var trailing: String? = nil
    var pinned = false
    let attention: HerdrTerminal.Attention?
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            icon.font(.system(size: 16)).foregroundStyle(tint.gradient).frame(width: 22).accessibilityHidden(true)
            Text(verbatim: title).font(.body).lineLimit(1)
            if pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.tertiary).accessibilityLabel("Pinned") }
            Spacer(minLength: 4)
            if let trailing { Text(verbatim: trailing).font(.footnote).foregroundStyle(.tertiary).lineLimit(1) }
            GrokMark(attention: attention)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(selected ? GrokStyle.selected : .clear, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
    }
}

// MARK: - A new chat

/// What the main area opens on: a new chat, as ChatGPT's Home. A greeting, a card of what to pick up
/// next, the one-line message box, and Home, Agents and More under it. The pill at the top says which
/// project the chat runs in; + in the box picks the agent.
struct GrokHome: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    /// The project a new chat runs in, as "macID/spaceID": the last active until you choose one.
    @AppStorage("perla.grok.project") private var chosenProject = ""
    @AppStorage("perla.grok.agent") private var chosenAgent = ""
    @SceneStorage("perla.grok.prompt") private var prompt = ""
    @State private var creating = false
    @State private var dictation = HerdrDictation()
    @State private var beforeDictation = ""
    /// The chosen project's past chats, newest first, from its Mac.
    @State private var recent: [PastSession] = []
    @State private var resuming: String?
    @FocusState private var focused: Bool

    private struct Choice: Identifiable {
        let mac: AppModel
        let space: HerdrSpace
        let lastActive: Date
        var id: String { mac.macID + "/" + space.id }
    }

    private var choices: [Choice] {
        fleet.herdrMacs.flatMap { mac -> [Choice] in
            guard let store = mac.herdr.store else { return [] }
            return store.layout.spaces.map { space in
                let terminals = Set(space.tabs.flatMap(\.root.terminals)).compactMap { store.terminals[$0] }
                return Choice(mac: mac, space: space, lastActive: terminals.compactMap(\.lastActive).max() ?? .distantPast)
            }
        }
        .sorted { $0.lastActive > $1.lastActive }
    }

    private var choice: Choice? { choices.first { $0.id == chosenProject } ?? choices.first }
    private var programs: [AgentProgram] {
        choice?.mac.agentPrograms.filter { $0.installed && SessionProvider(command: $0.key) != nil } ?? []
    }
    private var program: AgentProgram? { programs.first { $0.key == chosenAgent } ?? programs.first }
    private var canSend: Bool {
        !creating && program != nil && choice?.mac.herdr.store?.isConnected == true
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack {
            Spacer()
            middle
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(GrokStyle.page)
        .contentShape(.rect)
        .onTapGesture { focused = false }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 8) {
                composer
                if !focused { GrokTabBarIfNarrow() }
            }
            .padding(.bottom, 2)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            GrokSidebarButton()
            ToolbarItem(placement: .principal) { projectMenu }
        }
        .task(id: choice?.mac.macID) {
            if let mac = choice?.mac, mac.herdr.store?.isConnected == true { await mac.refreshAgentPrograms() }
        }
        .task(id: "\(choice?.id ?? "")-\(choice?.mac.herdr.store?.isConnected == true)") { await loadRecent() }
        .onDisappear { dictation.cancel() }
        .onChange(of: dictation.transcript) { _, words in
            if !words.isEmpty { prompt = HerdrDrafts.joined(beforeDictation, words) }
        }
    }

    /// The greeting and what to pick up next; or why there's nothing to start.
    @ViewBuilder private var middle: some View {
        if let mac = fleet.macs.first, fleet.macs.count == 1, let problem = HerdrMacProblem(mac) {
            ContentUnavailableView {
                Label(mac.displayName, systemImage: problem.isLoading ? "arrow.triangle.2.circlepath" : "laptopcomputer.slash")
            } description: { Text(problem.text) } actions: {
                if let retry = problem.retry { Button("Try Again", action: retry).buttonStyle(.bordered) }
            }
        } else if fleet.macs.isEmpty {
            ContentUnavailableView {
                Label("No Mac Yet", systemImage: "laptopcomputer")
            } description: { Text("Pair your Mac to start chats in its projects.") } actions: {
                Button("Add a Mac") { fleet.showsAddMac = true }.buttonStyle(.bordered)
            }
        } else if choices.isEmpty {
            ContentUnavailableView {
                Label("No Projects Yet", systemImage: "folder")
            } description: { Text("A chat runs in a project's folder on your Mac.") } actions: {
                HerdrNewSpaceButton().buttonStyle(.bordered)
            }
        } else {
            GeometryReader { area in
                ScrollView {
                    VStack(spacing: 22) {
                        VStack(spacing: 4) {
                            Text("Happy \(Date.now.formatted(.dateTime.weekday(.wide)))").font(.title3.weight(.medium))
                            Text("What should we build today?").font(.title3).foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.center)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                        let cards = suggestions
                        if !cards.isEmpty, !focused { GrokSuggestionDeck(cards: cards) }
                        if !recent.isEmpty { recentChats }
                    }
                    .padding(.vertical, 24)
                    // Short, it sits in the middle as ChatGPT's greeting does; long, it scrolls.
                    .frame(maxWidth: .infinity, minHeight: area.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    /// The project's past chats, to pick one up again where it was left.
    private var recentChats: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Recent in \(choice?.space.displayName ?? "this project")")
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(recent) { session in
                Button { open(session) } label: {
                    HStack(spacing: 12) {
                        Image("provider-" + session.provider.rawValue).resizable().renderingMode(.template).scaledToFit()
                            .frame(width: 18, height: 18).foregroundStyle(.secondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: session.title).font(.body).foregroundStyle(.primary).lineLimit(1)
                            Text(verbatim: [session.provider.name, SessionAge.words(session.date)].joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        if resuming == session.id {
                            ProgressView().controlSize(.small)
                        } else if session.pid != nil {
                            Text("Open").font(.caption.weight(.semibold)).foregroundStyle(.green)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(.green.opacity(0.12), in: .capsule)
                        }
                    }
                    .padding(.horizontal, 12).frame(minHeight: 56)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(resuming != nil)
                .accessibilityHint(session.pid != nil ? "Opens the chat" : "Resumes the chat in a new tab")
                .accessibilityIdentifier("grok-recent-chat")
            }
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 12)
    }

    private func loadRecent() async {
        guard let choice, let store = choice.mac.herdr.store, store.isConnected,
              let version = choice.mac.hello?.agentVersion, version.compare("0.9.4", options: .numeric) != .orderedAscending
        else { recent = []; return }
        let folder = choice.space.folder
        if case .pastSessions(let sessions)? = try? await choice.mac.connection.request(.sessionList(folder: folder, limit: 24)) {
            recent = sessions
        }
    }

    /// One still running opens; one that ended starts again with its agent, in a new tab.
    private func open(_ session: PastSession) {
        guard let choice, let store = choice.mac.herdr.store else { return }
        if let pid = session.pid, let terminal = store.terminals.values.first(where: { $0.foregroundPID == pid }) {
            return nav.open(.terminal(macID: choice.mac.macID, address: terminal.address))
        }
        guard let program = programs.first(where: { SessionProvider(command: $0.key) == session.provider }) else {
            nav.problem = "\(session.provider.name) isn't set up on \(choice.mac.displayName)."
            return
        }
        resuming = session.id
        nav.run {
            defer { resuming = nil }
            let address = try await store.resumeChat(in: choice.space.id, program: program, session: session)
            nav.open(.terminal(macID: choice.mac.macID, address: address))
        }
    }

    /// What to pick up next, most pressing first: questions waiting on you, sessions stopped on you or
    /// finished, then your agents, then the last chat.
    private var suggestions: [GrokSuggestion] {
        var cards: [GrokSuggestion] = []
        let needs = fleet.needsYou
        for approval in needs.approvals.prefix(3) {
            cards.append(GrokSuggestion(id: "a" + approval.id, title: approval.question.summary,
                                        detail: approval.bot.name + " asks you", symbol: "questionmark.bubble.fill", color: .orange) {
                nav.showsApprovals = true
            })
        }
        for entry in needs.waiting.prefix(3) {
            let project = entry.place?.space.displayName
            cards.append(GrokSuggestion(id: "w" + entry.terminal.address, title: (entry.terminal.provider?.name ?? "A session") + " is waiting for you",
                                        detail: [project, entry.terminal.headline].compactMap { $0 }.joined(separator: " · "),
                                        symbol: "hand.raised.fill", color: .blue) { nav.open(entry.id) })
        }
        for entry in needs.unread.prefix(2) {
            cards.append(GrokSuggestion(id: "u" + entry.terminal.address, title: "Finished: " + entry.terminal.headline,
                                        detail: [entry.place?.space.displayName, entry.terminal.lastActive.map { SessionAge.words($0) }]
                                            .compactMap { $0 }.joined(separator: " · "),
                                        symbol: "checkmark.circle.fill", color: .green) { nav.open(entry.id) })
        }
        for entry in fleet.bots.sorted(by: { ($0.bot.last?.date ?? .distantPast) > ($1.bot.last?.date ?? .distantPast) }).prefix(3) {
            cards.append(GrokSuggestion(id: "b" + entry.id, title: "Chat with " + entry.bot.name,
                                        detail: entry.bot.last.map { $0.summary } ?? "Your agent",
                                        symbol: "person.crop.circle.fill", color: .purple) {
                nav.open(.bot(macID: entry.mac.macID, id: entry.bot.id))
            })
        }
        if recent.isEmpty, let last = fleet.librarySessions(on: fleet.herdrMacs).first(where: { $0.terminal.labels["perla.bot"] == nil }),
           !cards.contains(where: { $0.id.hasSuffix(last.terminal.address) }) {
            cards.append(GrokSuggestion(id: "l" + last.terminal.address, title: "Pick up “\(last.terminal.headline)”",
                                        detail: [last.place?.space.displayName, last.terminal.lastActive.map { SessionAge.words($0) }]
                                            .compactMap { $0 }.joined(separator: " · "),
                                        symbol: "arrow.uturn.forward.circle.fill", color: .teal) { nav.open(last.id) })
        }
        return cards
    }

    /// "Ask · Imagine" in Grok; here, the project the chat runs in.
    private var projectMenu: some View {
        Menu {
            let macs = fleet.herdrMacs.filter { mac in choices.contains { $0.mac === mac } }
            ForEach(macs, id: \.macID) { mac in
                Section(macs.count > 1 ? mac.displayName : "") {
                    ForEach(choices.filter { $0.mac === mac }) { item in
                        Button { chosenProject = item.id } label: {
                            if item.id == choice?.id { Label(item.space.displayName, systemImage: "checkmark") } else { Text(item.space.displayName) }
                        }
                    }
                }
            }
            Section { HerdrNewSpaceButton() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim: choice?.space.displayName ?? "No project").font(.subheadline.weight(.semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .contentShape(.capsule)
        }
        .disabled(choices.isEmpty)
        .accessibilityLabel("Project, " + (choice?.space.displayName ?? "None"))
        .accessibilityIdentifier("grok-project")
    }

    /// ChatGPT's one-line box. + holds the agent the chat starts with; the mic dictates until
    /// there are words to send.
    private var composer: some View {
        GrokPillComposer(text: $prompt, placeholder: "Ask " + (program?.name ?? "anything"), focus: $focused, onSubmit: start) {
            Menu {
                Section("Agent") {
                    ForEach(programs) { item in
                        Button { chosenAgent = item.key } label: {
                            if item.key == program?.key { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                        }
                    }
                    if programs.isEmpty { Text("No agents on this Mac") }
                }
                Section { HerdrNewSpaceButton() }
            } label: {
                Image(systemName: "plus").font(.system(size: 20, weight: .regular))
                    .frame(width: 40, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Agent, " + (program?.name ?? "None"))
            .accessibilityIdentifier("grok-agent")
        } trailing: {
            if creating {
                ProgressView().frame(width: 40, height: 44)
            } else if prompt.isEmpty || dictation.isActive {
                Button {
                    Task {
                        if dictation.isActive { await dictation.stop() }
                        else { beforeDictation = prompt; await dictation.start() }
                    }
                } label: {
                    Image(systemName: dictation.isActive ? "stop.circle.fill" : "mic")
                        .font(.system(size: 20)).foregroundStyle(dictation.isActive ? .red : .primary)
                        .frame(width: 40, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dictation.isActive ? "Stop dictation" : "Dictate")
            } else {
                GrokSendButton(enabled: canSend, label: "Start chat", action: start).padding(.bottom, 4)
            }
        }
        .disabled(choice == nil)
    }

    private func start() {
        guard canSend, let choice, let store = choice.mac.herdr.store, let program else { return }
        let message = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        creating = true
        nav.run {
            defer { creating = false }
            let address = try await store.startChat(in: choice.space.id, program: program, message: message)
            prompt = ""
            focused = false
            nav.open(.terminal(macID: choice.mac.macID, address: address))
        }
    }
}
