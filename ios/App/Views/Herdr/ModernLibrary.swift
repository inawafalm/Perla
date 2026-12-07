import PerlaKit
import SwiftUI

/// The same library opens as a phone's first screen or beside the selected chat on a larger display.
struct ModernLibraryRoot: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav

    var body: some View {
        // On a wide screen the sidebar has its own switch (`ModernSectionPicker`): a floating tab bar
        // there either covers the chat's title or, with no room, takes a row of its own.
        if nav.isWide {
            library(nav.modernTab)
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { nav.modernTab }, set: { nav.selectModernTab($0) })) {
            ForEach(LibraryTab.allCases, id: \.self) { tab in
                Tab(tab.rawValue, systemImage: tab.symbol, value: tab) {
                    // One active stack owns the shared routing for notifications, chats and Mac controls.
                    if nav.modernTab == tab { library(tab) }
                }
                // From any tab, how much waits on you at the top of Projects.
                .badge(tab == .projects ? fleet.needsYou.count : 0)
            }
        }
    }

    @ViewBuilder private func library(_ tab: LibraryTab) -> some View {
        @Bindable var nav = nav
        if tab == .macs {
            ModernMacsTab()
        } else if nav.isWide {
            NavigationSplitView(columnVisibility: $nav.columns) {
                ModernLibrary(tab: tab, open: nav.push)
                    .navigationSplitViewColumnWidth(min: 260, ideal: 310, max: 370)
            } detail: {
                if let selection = nav.selection, selection != .mac {
                    NavigationStack(path: $nav.detailPath) {
                        HerdrDestination(place: selection).herdrDestinations()
                    }.id(selection)
                } else {
                    ContentUnavailableView(tab == .agents ? "Select an agent" : "Select a project",
                                           systemImage: tab == .agents ? "person.2" : "folder")
                }
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            NavigationStack(path: $nav.homePath) {
                ModernLibrary(tab: tab, open: nav.push).herdrDestinations()
            }
        }
    }
}

/// What Home lists under Needs you, which is also what its tab counts.
struct HomeAttention {
    /// Questions agents asked that wait for an answer.
    var approvals: [BotApproval] = []
    /// Sessions that stopped on a question or an error.
    var waiting: [HerdrEntry] = []
    /// Agents with words you haven't read, or stopped in their terminal. One whose question is listed
    /// isn't listed again for the same thing.
    var calling: [BotEntry] = []
    /// Sessions that finished since anyone looked.
    var unread: [HerdrEntry] = []
    /// The other sessions, the last active first.
    var resting: [HerdrEntry] = []
    var count: Int { approvals.count + waiting.count + calling.count + unread.count }
}

extension Fleet {
    /// The sessions the Modern look lists: agents and what you pinned, the last active first.
    func librarySessions(on macs: [AppModel]) -> [HerdrEntry] {
        macs.flatMap { mac -> [HerdrEntry] in
            guard let store = mac.herdr.store else { return [] }
            return store.terminals.values.filter { ($0.isLive || $0.isPinned) && ($0.provider != nil || $0.isAgent || $0.isPinned) }
                .map { HerdrEntry(mac: mac, store: store, terminal: $0) }
        }.sorted {
            let a = $0.terminal.lastActive ?? .distantPast, b = $1.terminal.lastActive ?? .distantPast
            return a == b ? $0.terminal.address.localizedStandardCompare($1.terminal.address) == .orderedAscending : a > b
        }
    }

    var needsYou: HomeAttention {
        var needs = HomeAttention(approvals: approvals)
        let asking = Set(needs.approvals.map { BotEntry(mac: $0.mac, bot: $0.bot).id })
        needs.calling = bots.filter { !asking.contains($0.id) && ($0.bot.state == .needsYou || $0.bot.unread > 0) }
        // An agent's own terminal is the agent's row, not a session.
        for entry in librarySessions(on: herdrMacs) where entry.terminal.labels["perla.bot"] == nil {
            switch entry.terminal.attention {
            case .needsYou: needs.waiting.append(entry)
            case .done: needs.unread.append(entry)
            case .working, .idle: needs.resting.append(entry)
            }
        }
        return needs
    }
}

enum ModernSurface {
    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.105, alpha: 1) : UIColor(red: 0.992, green: 0.989, blue: 0.977, alpha: 1)
    })
    static let userBubble = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.12, green: 0.22, blue: 0.31, alpha: 1)
            : UIColor(red: 0.89, green: 0.95, blue: 0.99, alpha: 1)
    })
    static let inset = Color.primary.opacity(0.055)
}

/// Modern's tabs, as a normal app's: your projects and their chats, your Macs and what's on them,
/// and your agents. Each goes one level deeper per tap.
enum LibraryTab: String, CaseIterable, Codable {
    case projects = "Projects", macs = "Macs", agents = "Agents"
    var symbol: String {
        switch self {
        case .projects: "folder.fill"
        case .macs: "laptopcomputer"
        case .agents: "person.2.fill"
        }
    }
}

struct ModernLibrary: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    let tab: LibraryTab
    @State private var history = false
    @State private var searchHistory = false
    @State private var search = false
    @State private var query = ""
    @AppStorage("perla.pinnedWorkspaceIDs") private var pinnedIDs = Data()
    @AppStorage(ModernAgentPin.storageKey) private var pinnedAgentIDs = Data()
    @State private var openSettings = false
    @State private var historyDestination: HerdrPlace?
    @FocusState private var searching: Bool
    /// Projects shows either Focus, the sessions you're on now from any project, or every project.
    @AppStorage("perla.projects.mode") private var mode = ProjectsMode.projects
    @State private var addingToFocus = false
    /// Needs you is one line until you open it.
    @AppStorage("perla.needsYou.open") private var needsOpen = false
    let open: (HerdrPlace) -> Void

    enum ProjectsMode: String {
        case focus, projects
    }

    private func matches(_ values: String...) -> Bool {
        query.isEmpty || values.contains { $0.localizedCaseInsensitiveContains(query) }
    }
    private func sessions(on macs: [AppModel]) -> [HerdrEntry] { fleet.librarySessions(on: macs) }

    var body: some View {
        VStack(spacing: 0) {
            if search {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Search " + tab.rawValue.lowercased(), text: $query).focused($searching)
                        .autocorrectionDisabled()
                    Button("Done") { search = false; query = "" }
                }.padding(.horizontal, 20).padding(.bottom, 8)
            }
            List {
                switch tab {
                case .projects: if mode == .focus { focusList } else { projectsList }
                case .agents: agentsList
                case .macs: EmptyView()
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 44)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                for mac in fleet.macs {
                    mac.herdr.resume()
                    if mac.state == .connected { await mac.bots.refresh(includingHistory: false) }
                }
            }
        }
        .background(ModernSurface.canvas)
        .safeAreaBar(edge: .top) {
            if nav.isWide {
                ModernSectionPicker().padding(.horizontal).padding(.bottom, 6)
            } else if tab == .projects {
                Picker("Show", selection: $mode) {
                    Text("Focus").tag(ProjectsMode.focus)
                    Text("Projects").tag(ProjectsMode.projects)
                }
                .pickerStyle(.segmented).labelsHidden()
                .padding(.horizontal).padding(.bottom, 6)
                .accessibilityIdentifier("projects-mode")
            }
        }
        .sheet(isPresented: $addingToFocus) { ModernFocusPicker() }
        .navigationTitle(tab.rawValue)
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Chat history", systemImage: "clock.arrow.circlepath") { searchHistory = false; history = true }
            }
            // What your agents wait on you for, from every tab.
            if fleet.hasBots { BotApprovalsItem(count: fleet.approvals.count) { nav.showsApprovals = true } }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Search", systemImage: "magnifyingglass") { search.toggle(); query = ""; searching = search }
                switch tab {
                case .projects:
                    if mode == .focus {
                        Button("Add to Focus", systemImage: "plus") { addingToFocus = true }
                    } else {
                        HerdrNewSpaceButton()
                    }
                    HerdrSettingsButton()
                case .agents:
                    Button("New agent", systemImage: "plus") { nav.showsNewBot = true }
                        .disabled(!fleet.hasBots)
                case .macs: EmptyView()
                }
            }
        }
        .sheet(isPresented: $history, onDismiss: {
            if let place = historyDestination {
                historyDestination = nil
                open(place)
            } else if openSettings {
                openSettings = false
                nav.showsSettings = true
            }
        }) {
            ModernHistory(entries: sessions(on: fleet.herdrMacs), bots: fleet.bots, searching: searchHistory, open: { place in historyDestination = place; history = false },
                settings: { openSettings = true; history = false })
        }
    }

    // MARK: - Projects

    private struct Workspace: Identifiable {
        let mac: AppModel
        let space: HerdrSpace
        var id: String { mac.macID + "/" + space.id }
    }

    /// Its sessions, each once.
    private func terminals(in workspace: Workspace) -> [HerdrTerminal] {
        guard let store = workspace.mac.herdr.store else { return [] }
        return Set(workspace.space.tabs.flatMap(\.root.terminals)).compactMap { store.terminals[$0] }
    }

    /// How many chats, what they're doing now, and when one was last active.
    private func summary(of workspace: Workspace) -> String {
        let all = terminals(in: workspace)
        let waiting = all.count { $0.attention == .needsYou }, working = all.count { $0.attention == .working }
        return [all.count == 1 ? "1 chat" : "\(all.count) chats",
                waiting > 0 ? "\(waiting) waiting" : nil,
                working > 0 ? "\(working) working" : nil,
                all.compactMap(\.lastActive).max().map { SessionAge.words($0) },
                fleet.macs.count > 1 ? workspace.mac.displayName : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Focus: what agents ask you, then the sessions you're on now, from any project. Each goes to
    /// idle with one tap and comes back by itself once something happens in it.
    @ViewBuilder private var focusList: some View {
        ForEach(fleet.macs, id: \.macID) { mac in
            if let problem = HerdrMacProblem(mac) { macNote(problem) }
        }
        let needs = fleet.needsYou
        if (!needs.approvals.isEmpty || !needs.calling.isEmpty), query.isEmpty {
            Section {
                ForEach(needs.approvals) { approvalRow($0) }
                ForEach(needs.calling) { agentRow($0) }
            } header: { Text("From your agents") }
        }
        let focus = ModernFocus.shared
        let sessions = fleet.focusSessions(focus).filter {
            matches($0.terminal.headline, $0.title, $0.terminal.provider?.name ?? "", $0.mac.displayName)
        }
        Section {
            ForEach(sessions) { entry in
                HStack(spacing: 4) {
                    ModernChatRow(entry: entry, open: open).buttonStyle(.plain)
                    Button { withAnimation { focus.idle(entry) } } label: {
                        Image(systemName: "moon.zzz").font(.body).foregroundStyle(.secondary).frame(width: 40, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Send to Idle")
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button("Idle", systemImage: "moon.zzz") { withAnimation { focus.idle(entry) } }.tint(.indigo)
                }
            }
            if sessions.isEmpty {
                ContentUnavailableView {
                    Label(query.isEmpty ? "Nothing in Focus" : "No Results", systemImage: "scope")
                } description: {
                    Text(query.isEmpty ? "Sessions active in the last few hours show here, from every project. Add others with +." : "No session in Focus matches.")
                } actions: {
                    if query.isEmpty { Button("Add Sessions") { addingToFocus = true }.buttonStyle(.bordered) }
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        } header: {
            if !sessions.isEmpty { Text(sessions.count == 1 ? "1 session" : "\(sessions.count) sessions") }
        }
    }

    /// Projects: what waits on you first, then every project, the last active on top. A project
    /// opens on its chats.
    @ViewBuilder private var projectsList: some View {
        ForEach(fleet.macs, id: \.macID) { mac in
            if let problem = HerdrMacProblem(mac) { macNote(problem) }
        }
        let needs = fleet.needsYou
        if needs.count > 0, query.isEmpty {
            // One quiet line that says what's waiting; open it to see each.
            Section {
                Button { withAnimation(.snappy) { needsOpen.toggle() } } label: { needsSummary(needs) }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .accessibilityIdentifier("needs-you")
                    .accessibilityValue(needsOpen ? "Open" : "Folded")
                if needsOpen {
                    ForEach(needs.approvals) { approvalRow($0) }
                    ForEach(needs.waiting) { ModernChatRow(entry: $0, open: open) }
                    ForEach(needs.calling) { agentRow($0) }
                    ForEach(needs.unread) { ModernChatRow(entry: $0, open: open) }
                }
            }
        }

        let workspaces = fleet.herdrMacs.flatMap { mac in
            (mac.herdr.store?.layout.spaces ?? []).map { Workspace(mac: mac, space: $0) }
        }
        .filter { matches($0.space.displayName, $0.mac.displayName) }
        .map { (workspace: $0, active: terminals(in: $0).compactMap(\.lastActive).max() ?? .distantPast) }
        .sorted { $0.active > $1.active }.map(\.workspace)
        let pins = (try? JSONDecoder().decode(Set<String>.self, from: pinnedIDs)) ?? []
        let pinned = workspaces.filter { pins.contains($0.id) }
        if !pinned.isEmpty {
            Section("Pinned") { ForEach(pinned) { workspaceRow($0, pins: pins) } }
        }
        Section {
            ForEach(workspaces.filter { !pins.contains($0.id) }) { workspaceRow($0, pins: pins) }
            if workspaces.isEmpty {
                if !query.isEmpty { ContentUnavailableView.search(text: query).listRowBackground(Color.clear) }
                else if fleet.herdrMacs.contains(where: { $0.herdr.store?.isConnected == true }) {
                    HerdrNewSpaceButton().listRowBackground(Color.clear)
                }
            }
        } header: {
            if !pinned.isEmpty || needs.count > 0 { Text("Projects") }
        }
    }

    /// "2 waiting · 1 question · 3 finished", under a small bell.
    private func needsSummary(_ needs: HomeAttention) -> some View {
        let parts = [needs.waiting.count > 0 ? "\(needs.waiting.count) waiting" : nil,
                     needs.approvals.count == 1 ? "1 question" : needs.approvals.count > 1 ? "\(needs.approvals.count) questions" : nil,
                     needs.calling.count == 1 ? "1 agent" : needs.calling.count > 1 ? "\(needs.calling.count) agents" : nil,
                     needs.unread.count > 0 ? "\(needs.unread.count) finished" : nil]
        let urgent = needs.waiting.count + needs.approvals.count > 0
        return HStack(spacing: 10) {
            Image(systemName: urgent ? "bell.badge.fill" : "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(urgent ? AnyShapeStyle(.blue) : AnyShapeStyle(.secondary))
                .frame(width: 30).accessibilityHidden(true)
            Text("Needs you").font(.subheadline.weight(.semibold))
            Text(parts.compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "chevron.forward")
                .font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(needsOpen ? 90 : 0))
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44).contentShape(.rect)
    }

    private func workspaceRow(_ workspace: Workspace, pins: Set<String>) -> some View {
        let pinned = pins.contains(workspace.id)
        let all = terminals(in: workspace)
        let pin = Button(pinned ? "Unpin project" : "Pin project", systemImage: pinned ? "pin.slash" : "pin") {
            var changed = pins
            if pinned { changed.remove(workspace.id) } else { changed.insert(workspace.id) }
            if let data = try? JSONEncoder().encode(changed) { pinnedIDs = data }
        }
        return Button { open(.space(macID: workspace.mac.macID, spaceID: workspace.space.id)) } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill").font(.title3).foregroundStyle(.secondary)
                    .frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(workspace.space.displayName).font(.body.weight(.semibold))
                    Text(summary(of: workspace)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if all.contains(where: { $0.attention == .needsYou }) {
                    Circle().fill(.blue).frame(width: 8, height: 8).accessibilityLabel("Waiting for you")
                } else if all.contains(where: { $0.attention == .working }) {
                    ProgressView().controlSize(.mini).accessibilityLabel("Working")
                }
                Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }.frame(minHeight: 52).contentShape(.rect)
        }
        .buttonStyle(.plain).listRowSeparator(.hidden).listRowBackground(Color.clear)
        .multilineTextAlignment(.leading)
        .contextMenu { pin }.swipeActions(edge: .leading, allowsFullSwipe: false) { pin }
        .accessibilityIdentifier("modern-project-" + workspace.space.displayName)
    }

    // MARK: - Agents

    @ViewBuilder private var agentsList: some View {
        let bots = fleet.bots.filter { entry in
            matches(entry.bot.name, entry.bot.about, entry.bot.brain, entry.bot.projectNames.joined(separator: " "), entry.mac.displayName)
        }
        let pins = (try? JSONDecoder().decode(Set<String>.self, from: pinnedAgentIDs)) ?? []
        let pinned = bots.filter { pins.contains($0.id) }
        let remaining = bots.filter { !pins.contains($0.id) }
        if !pinned.isEmpty {
            Section("Pinned") { ForEach(pinned) { agentRow($0) } }
        }
        if !remaining.isEmpty {
            Section("Your agents") { ForEach(remaining) { agentRow($0) } }
        }
        if bots.isEmpty, query.isEmpty {
            ContentUnavailableView {
                Label("No personal agents yet", systemImage: "person.2")
            } description: {
                Text(fleet.hasBots ? "Create an agent to chat with about your projects." : "Connect a Mac that supports agents to get started.")
            } actions: {
                if fleet.hasBots {
                    Button("Create an agent") { nav.showsNewBot = true }.buttonStyle(.bordered)
                }
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if bots.isEmpty {
            ContentUnavailableView.search(text: query).listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }

    private func agentRow(_ entry: BotEntry) -> some View {
        let pin = ModernAgentPin(entry: entry)
        return Button { open(.bot(macID: entry.mac.macID, id: entry.bot.id)) } label: {
            ModernAgentRow(bot: entry.bot, macName: fleet.macs.count > 1 ? entry.mac.displayName : nil)
        }
        .buttonStyle(.plain).listRowBackground(Color.clear).listRowSeparator(.hidden)
        .contextMenu { pin }
        .swipeActions(edge: .leading, allowsFullSwipe: false) { pin }
        .accessibilityIdentifier("modern-agent-row-" + entry.bot.id)
    }

    /// A Mac whose sessions aren't there, so an empty list isn't read as nothing going on.
    private func macNote(_ problem: HerdrMacProblem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: problem.isLoading ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle")
                .frame(width: 24).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(problem.text).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let retry = problem.retry {
                Button("Try Again", action: retry).font(.subheadline).buttonStyle(.borderless)
            }
        }
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    /// A question an agent waits on you for. A tap opens Approvals, where it's answered.
    private func approvalRow(_ approval: BotApproval) -> some View {
        Button { nav.showsApprovals = true } label: {
            HStack(spacing: 12) {
                BotAvatar(name: approval.bot.name, size: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: approval.question.summary).font(.body).lineLimit(2)
                    Text(verbatim: [approval.bot.name, "Asks you", SessionAge.words(approval.question.date)].joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Circle().fill(.blue).frame(width: 7, height: 7).accessibilityLabel("Waiting for you")
            }.frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).multilineTextAlignment(.leading)
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
        .accessibilityIdentifier("home-approval")
    }
}

private struct ModernHistory: View {
    @Environment(\.dismiss) private var dismiss
    let entries: [HerdrEntry]
    let bots: [BotEntry]
    let searching: Bool
    @FocusState private var searchFocused: Bool
    let open: (HerdrPlace) -> Void
    let settings: () -> Void
    @State private var query = ""
    var body: some View {
        let matches = entries.filter { entry in
            query.isEmpty || [entry.terminal.headline, entry.title, entry.terminal.provider?.name ?? "", entry.mac.displayName].contains { $0.localizedCaseInsensitiveContains(query) }
        }
        let named = bots.filter { bot in
            !entries.contains { $0.mac.macID == bot.mac.macID && $0.terminal.labels["perla.bot"] == bot.bot.id } &&
                (query.isEmpty || [bot.bot.name, bot.bot.brain, bot.mac.displayName].contains { $0.localizedCaseInsensitiveContains(query) })
        }
        NavigationStack {
            List {
                let pinned = matches.filter(\.terminal.isPinned)
                if !pinned.isEmpty {
                    Section("Pinned") { ForEach(pinned) { ModernChatRow(entry: $0, open: open) } }
                }
                if !named.isEmpty {
                    Section("Agent chats") {
                        ForEach(named) { item in
                            Button { open(.bot(macID: item.mac.macID, id: item.bot.id)) } label: {
                                HStack { SessionMark(provider: SessionProvider(command: item.bot.brain)); Text(item.bot.name) }
                            }.buttonStyle(.plain).listRowSeparator(.hidden).listRowBackground(Color.clear)
                        }
                    }
                }
                Section("Recent chats") {
                    ForEach(matches.filter { !$0.terminal.isPinned }) { ModernChatRow(entry: $0, open: open) }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(ModernSurface.canvas)
            .overlay { if matches.isEmpty && named.isEmpty { ContentUnavailableView("No chats found", systemImage: "bubble.left") } }
            .searchable(text: $query, prompt: "Search chats")
            .searchFocused($searchFocused)
            .task { if searching { searchFocused = true } }
            .navigationTitle("Chat history")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Settings", systemImage: "gearshape", action: settings) }
                ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
        }
    }
}

/// The first prompt goes through the agent's launcher as one positional argument.
/// Programs with custom arguments can also be opened empty from the workspace toolbar.
private struct ModernStartSession: View {
    @Environment(HerdrNavigator.self) private var nav
    @Environment(\.dynamicTypeSize) private var typeSize
    let mac: AppModel
    /// In a project: chats start there, so there's no project to choose.
    let fixedSpaceID: String?
    let open: (HerdrPlace) -> Void
    @SceneStorage private var spaceID: String?
    @SceneStorage private var agentKey: String?
    @SceneStorage private var prompt: String
    @State private var creating = false
    @FocusState private var focused: Bool

    init(mac: AppModel, spaceID fixed: String? = nil, open: @escaping (HerdrPlace) -> Void) {
        self.mac = mac
        self.open = open
        fixedSpaceID = fixed
        _spaceID = SceneStorage("perla.newSession.workspace." + mac.macID)
        _agentKey = SceneStorage("perla.newSession.agent." + mac.macID)
        // Each project keeps its own unsent words.
        _prompt = SceneStorage(wrappedValue: "", "perla.newSession." + mac.macID + (fixed.map { "." + $0 } ?? ""))
    }

    private var spaces: [HerdrSpace] { mac.herdr.store?.layout.spaces ?? [] }
    private var space: HerdrSpace? {
        if let fixedSpaceID { return spaces.first { $0.id == fixedSpaceID } }
        return spaces.first { $0.id == spaceID } ?? spaces.first
    }
    private var programs: [AgentProgram] { mac.agentPrograms.filter { $0.installed && SessionProvider(command: $0.key) != nil } }
    private var program: AgentProgram? { programs.first { $0.key == agentKey } ?? programs.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if focused || !prompt.isEmpty {
                HStack {
                    if fixedSpaceID == nil { workspaceMenu }
                    agentMenu
                    Spacer(minLength: 0)
                    ComposerDismissButton(focus: $focused)
                }.font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            HStack(spacing: 9) {
                Menu {
                    if fixedSpaceID == nil { workspaceMenu }
                    agentMenu
                    if fixedSpaceID == nil { HerdrNewSpaceButton() }
                } label: { Image(systemName: "plus").frame(width: 38, height: 44) }.accessibilityLabel("Session options")
                TextField(fixedSpaceID == nil ? "Start a coding session" : "New chat in " + (space?.displayName ?? "this project"),
                          text: $prompt, axis: .vertical)
                    .lineLimit(1...(typeSize.isAccessibilitySize ? 2 : 4)).focused($focused)
                    .returnSends($prompt, start)
                Button { start() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2).frame(width: 40, height: 44)
                }.accessibilityLabel("Start session")
                    .disabled(creating || program == nil || space == nil || mac.herdr.store?.isConnected != true || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.disabled(creating).padding(.horizontal, 6).padding(.vertical, 3)
        .background(ModernSurface.inset, in: .rect(cornerRadius: 25))
        .overlay { RoundedRectangle(cornerRadius: 25).strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
        .padding(.horizontal, 12)
        .task(id: mac.herdr.store?.isConnected) { if mac.herdr.store?.isConnected == true { await mac.refreshAgentPrograms() } }
    }

    private var workspaceMenu: some View {
        Menu {
            ForEach(spaces) { item in Button(item.displayName) { spaceID = item.id } }
        } label: { Label(space?.displayName ?? "Choose workspace", systemImage: "folder").lineLimit(1) }
        .accessibilityLabel("Workspace, " + (space?.displayName ?? "None"))
    }

    private var agentMenu: some View {
        Menu {
            ForEach(programs) { item in Button(item.name) { agentKey = item.key } }
            if programs.isEmpty { Text("No agents available") }
        } label: { Label(program?.name ?? "Choose agent", systemImage: "chevron.up.chevron.down").lineLimit(1) }
        .accessibilityLabel("Agent, " + (program?.name ?? "None"))
    }

    private func start() {
        guard !creating, let store = mac.herdr.store, store.isConnected, let space, let program else { return }
        let message = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        creating = true
        nav.run {
            defer { creating = false }
            // The shipped launchers forward the remaining argv directly. End option parsing so a
            // message like "--version" is a prompt. A custom invocation gets an editable draft.
            let command = Array(program.launch.dropFirst(4))
            let executable = command.first.map { ($0 as NSString).lastPathComponent }
            let options = Array(command.dropFirst())
            let positional = executable == program.key && (options.isEmpty || (program.key == "codex" && options == ["--no-daemon"]))
            let address = try await store.newTab(in: space.id, argv: program.launch + (positional ? ["--", message] : []), name: program.name)
            if !positional { HerdrDrafts.shared[HerdrDrafts.key(store, address)].text = message }
            prompt = ""; focused = false
            open(.terminal(macID: mac.macID, address: address))
        }
    }
}

/// A project: its chats, its files and what changed in it, with a new chat started at the bottom.
struct ModernWorkspace: View {
    @Environment(AppModel.self) private var mac
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    let spaceID: String
    @State private var query = ""
    /// What this project serves now, such as `npm run dev`.
    @State private var servers: [DevServer] = []
    @SceneStorage private var pane: ProjectPane
    @AppStorage("perla.pinnedWorkspaceIDs") private var pinnedIDs = Data()

    init(spaceID: String) {
        self.spaceID = spaceID
        _pane = SceneStorage(wrappedValue: .chats, "perla.project.pane." + spaceID)
    }

    enum ProjectPane: String, CaseIterable {
        case chats = "Chats", files = "Files", changes = "Changes"
    }

    /// The sessions under one heading.
    private struct Group: Identifiable {
        let id: String
        var sessions: [HerdrTerminal]
    }

    /// What needs you and what's working now come first. The rest goes by when it was last active,
    /// the newest on top, so what's new and what's old are never mixed.
    private func groups(_ terminals: [HerdrTerminal]) -> [Group] {
        let newestFirst = terminals.sorted {
            let a = $0.lastActive ?? .distantPast, b = $1.lastActive ?? .distantPast
            return a == b ? $0.address.localizedStandardCompare($1.address) == .orderedAscending : a > b
        }
        var groups = [Group(id: "Waiting for you", sessions: newestFirst.filter { $0.attention == .needsYou }),
                      Group(id: "Working", sessions: newestFirst.filter { $0.attention == .working }),
                      Group(id: "Pinned", sessions: newestFirst.filter { $0.isPinned && $0.attention != .needsYou && $0.attention != .working })]
        let resting = newestFirst.filter { $0.attention != .needsYou && $0.attention != .working && !$0.isPinned }
        for age in SessionAge.allCases {
            groups.append(Group(id: age.title, sessions: resting.filter { SessionAge($0.lastActive) == age }))
        }
        return groups.filter { !$0.sessions.isEmpty }
    }

    /// The project's own folder: where it was made, else where its first chat is now.
    private func folder(of space: HerdrSpace) -> String { space.folder.isEmpty ? space.liveFolder : space.folder }

    var body: some View {
        if let store = mac.herdr.store, let space = store.layout.spaces.first(where: { $0.id == spaceID }) {
            let folder = folder(of: space)
            content(store: store, space: space, folder: folder)
                .environment(\.routeLink) { nav.push(.route(macID: mac.macID, route: $0)) }
                .safeAreaBar(edge: .top) {
                    Picker("Show", selection: $pane) {
                        ForEach(ProjectPane.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .padding(.horizontal).padding(.bottom, 8)
                    .accessibilityIdentifier("project-pane")
                }
                .background(ModernSurface.canvas)
                .navigationTitle(space.displayName)
                .navigationSubtitle([folder.abbreviatingHome(mac.hello?.home), fleet.macs.count > 1 ? mac.displayName : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar(store: store, space: space, folder: folder) }
                .task { await mac.refreshAgentPrograms() }
                .task(id: folder) { await watchServers(in: folder) }
        } else {
            ContentUnavailableView("Project unavailable", systemImage: "folder")
        }
    }

    @ViewBuilder
    private func content(store: HerdrStore, space: HerdrSpace, folder: String) -> some View {
        switch pane {
        case .chats: chats(store: store, space: space)
        case .files:
            if folder.isEmpty { ContentUnavailableView("No folder", systemImage: "folder") }
            else { DirectoryList(path: folder).id(folder) }
        case .changes:
            if folder.isEmpty { ContentUnavailableView("No folder", systemImage: "folder") }
            else { RepositoryContent(repo: folder, section: .changes).id(folder) }
        }
    }

    private func chats(store: HerdrStore, space: HerdrSpace) -> some View {
        // Each session once, even if the layout has its terminal in two places.
        let addresses = space.tabs.flatMap(\.root.terminals).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let terminals = addresses.compactMap { store.terminals[$0] }
            .filter { query.isEmpty || [$0.headline, $0.provider?.name ?? "", $0.displayName].contains { $0.localizedCaseInsensitiveContains(query) } }
        return List {
            if !servers.isEmpty, query.isEmpty {
                Section("Running") {
                    ForEach(servers) { ModernServerRow(server: $0, showsPlace: false).listRowBackground(Color.clear) }
                }
            }
            ForEach(groups(terminals)) { group in
                Section(group.id) {
                    ForEach(group.sessions) { terminal in
                        ModernChatRow(entry: HerdrEntry(mac: mac, store: store, terminal: terminal), inWorkspace: true, open: nav.push)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .searchable(text: $query, prompt: "Search chats")
        .overlay {
            if terminals.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No chats yet", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("Start one below. It runs on \(mac.displayName) in this project's folder."))
                } else { ContentUnavailableView.search(text: query) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ModernStartSession(mac: mac, spaceID: space.id, open: nav.push)
                .buttonStyle(.plain).padding(.bottom, 6).background(ModernSurface.canvas)
        }
    }

    /// The Mac doesn't say when a server starts or stops, so it's asked while the project is open.
    private func watchServers(in folder: String) async {
        guard !folder.isEmpty else { return }
        while !Task.isCancelled {
            if mac.state == .connected, let found = try? await mac.devServers(sitesOnly: true) {
                // /tmp and /private/tmp are one folder on a Mac.
                let plain = { (path: String) in path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path }
                let root = plain(folder)
                servers = found.filter { server in
                    guard let place = server.folder.map(plain) else { return false }
                    return place == root || place.hasPrefix(root + "/")
                }
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    @ToolbarContentBuilder
    private func toolbar(store: HerdrStore, space: HerdrSpace, folder: String) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            SessionNewChatMenu(mac: mac) { program in
                nav.run {
                    let address = try await store.newTab(in: space.id, argv: program.launch, name: program.name)
                    nav.push(.terminal(macID: mac.macID, address: address))
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            let pins = (try? JSONDecoder().decode(Set<String>.self, from: pinnedIDs)) ?? []
            let id = mac.macID + "/" + space.id
            Menu("More", systemImage: "ellipsis") {
                Button(pins.contains(id) ? "Unpin Project" : "Pin Project", systemImage: pins.contains(id) ? "pin.slash" : "pin") {
                    var changed = pins
                    if pins.contains(id) { changed.remove(id) } else { changed.insert(id) }
                    if let data = try? JSONEncoder().encode(changed) { pinnedIDs = data }
                }
                if !folder.isEmpty {
                    Section {
                        Button("History", systemImage: "clock") { nav.push(.route(macID: mac.macID, route: .repository(folder, .history))) }
                        Button("Branches", systemImage: "arrow.triangle.branch") { nav.push(.route(macID: mac.macID, route: .repository(folder, .branches))) }
                    }
                }
            }
        }
    }
}

/// How long ago a session was last active, as a list groups it.
enum SessionAge: CaseIterable {
    case today, yesterday, week, earlier

    init(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) {
        guard let date else { self = .earlier; return }
        if calendar.isDate(date, inSameDayAs: now) || date > now {
            self = .today
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            self = .yesterday
        } else if let weekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)), date >= weekAgo {
            self = .week
        } else {
            self = .earlier
        }
    }

    var title: String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .week: "Previous 7 days"
        case .earlier: "Earlier"
        }
    }

    /// When, in a few characters: how long ago today, the time yesterday, the day this week, the date before that.
    static func words(_ date: Date, now: Date = Date()) -> String {
        switch SessionAge(date, now: now) {
        case .today:
            now.timeIntervalSince(date) < 60 ? "Just now" : date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
        case .yesterday: "Yesterday " + date.formatted(date: .omitted, time: .shortened)
        case .week: date.formatted(.dateTime.weekday(.wide))
        case .earlier: date.formatted(date: .abbreviated, time: .omitted)
        }
    }
}

fileprivate struct ModernChatRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: HerdrEntry
    var inWorkspace = false
    let open: (HerdrPlace) -> Void

    private var pin: some View {
        Button(entry.terminal.isPinned ? "Unpin" : "Pin", systemImage: entry.terminal.isPinned ? "pin.slash" : "pin") {
            entry.store.setPinned(entry.terminal.address, !entry.terminal.isPinned)
        }
    }

    private var focusButton: some View {
        let inFocus = ModernFocus.shared.contains(entry)
        return Button(inFocus ? "Send to Idle" : "Add to Focus", systemImage: inFocus ? "moon.zzz" : "scope") {
            withAnimation { ModernFocus.shared.toggle(entry) }
        }
    }

    /// What it's doing and since when: how long it has worked, or how it stands and when it was last active.
    private func state(of session: HerdrTerminal) -> String {
        if session.status == .working {
            guard let since = session.lastActive, Date().timeIntervalSince(since) >= 60 else { return "Working" }
            return "Working for " + Duration.seconds(Date().timeIntervalSince(since))
                .formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 1))
        }
        return [inWorkspace ? nil : session.status?.label, session.lastActive.map { SessionAge.words($0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let session = entry.terminal
        Button {
            if let bot = session.labels["perla.bot"], entry.mac.bots.bot(bot) != nil {
                open(.bot(macID: entry.mac.macID, id: bot))
            } else { open(entry.id) }
        } label: {
            HStack(spacing: 12) {
                SessionMark(provider: session.provider).frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.headline).font(.body).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    // When it was last active closes the line, so new and old are told apart at a glance.
                    Text([inWorkspace ? nil : entry.place?.space.displayName, session.provider?.name ?? session.displayName, state(of: session)]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                }
                Spacer(minLength: 4)
                if session.attention == .needsYou || session.isUnread {
                    Circle().fill(.blue).frame(width: 7, height: 7).accessibilityLabel(session.attention == .needsYou ? "Waiting for you" : "Unread")
                } else if session.status == .working {
                    ProgressView().controlSize(.mini).accessibilityLabel("Working")
                } else if session.isPinned {
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Pinned")
                }
            }.frame(minHeight: 44).contentShape(.rect)
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(.primary)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .contextMenu {
            pin
            focusButton
            if !inWorkspace, let space = entry.place?.space {
                Button("Show Project", systemImage: "folder") { open(.space(macID: entry.mac.macID, spaceID: space.id)) }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) { pin.tint(.indigo); focusButton.tint(.teal) }
    }
}

// MARK: - Macs

/// The Macs tab: every paired Mac, then one Mac's page, then its screens (the screen, files, apps…).
/// The open Mac and its own path are the stack, so a notification that opens a Mac screen lands here.
struct ModernMacsTab: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav

    var body: some View {
        @Bindable var nav = nav
        if nav.isWide {
            NavigationSplitView(columnVisibility: $nav.columns) {
                ModernMacsList()
                    .navigationSplitViewColumnWidth(min: 260, ideal: 310, max: 370)
            } detail: {
                if let mac = fleet.mac(fleet.openMacID) {
                    @Bindable var mac = mac
                    NavigationStack(path: $mac.path) {
                        ModernMacOverview()
                            .navigationDestination(for: Route.self) { RouteView(route: $0).environment(mac) }
                    }
                    .environment(mac).id(mac.macID)
                } else {
                    ContentUnavailableView("Select a Mac", systemImage: "laptopcomputer")
                }
            }
            .navigationSplitViewStyle(.balanced)
            .onAppear { if fleet.openMacID == nil, let first = fleet.macs.first { fleet.select(first) } }
        } else {
            NavigationStack(path: path) {
                ModernMacsList()
                    .navigationDestination(for: Route.self) { route in
                        if let mac = fleet.mac(fleet.openMacID) {
                            SwiftUI.Group {
                                if route == .mac { ModernMacOverview() } else { RouteView(route: route) }
                            }.environment(mac)
                        }
                    }
            }
        }
    }

    /// The open Mac's page, then what's pushed over it.
    private var path: Binding<[Route]> {
        Binding {
            guard let mac = fleet.mac(fleet.openMacID) else { return [] }
            return [.mac] + mac.path
        } set: { next in
            guard next.first == .mac, let mac = fleet.mac(fleet.openMacID) else {
                fleet.openMacID = nil
                return
            }
            mac.path = Array(next.dropFirst())
        }
    }
}

/// Each paired Mac: whether it's there, what its chats are doing, and how busy it is.
private struct ModernMacsList: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav

    var body: some View {
        List {
            ForEach(fleet.macs, id: \.macID) { mac in
                Button { fleet.select(mac) } label: {
                    HStack {
                        MacRow(mac: mac)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.forward")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .frame(minHeight: 56).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(nav.isWide && fleet.openMacID == mac.macID ? ModernSurface.inset : Color.clear)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("mac-row")
            }
            Button("Add a Mac", systemImage: "plus") { fleet.showsAddMac = true }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background(ModernSurface.canvas)
        .safeAreaBar(edge: .top) {
            if nav.isWide { ModernSectionPicker().padding(.horizontal).padding(.bottom, 6) }
        }
        .refreshable { for mac in fleet.macs { mac.herdr.resume() } }
        .navigationTitle("Macs")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { HerdrSettingsButton() } }
        .task {
            // Keeps each Mac's CPU and memory current.
            while !Task.isCancelled {
                for mac in fleet.macs where mac.state == .connected { await mac.refreshStatus() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

/// One Mac: how it is, its screen a tap away, what's running on it now, and its tools.
private struct ModernMacOverview: View {
    @Environment(AppModel.self) private var mac
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @State private var servers: [DevServer] = []
    @State private var showSettings = false

    private var system: String? {
        guard let status = mac.status else { return nil }
        return [status.osVersion.replacingOccurrences(of: "Version ", with: "macOS "), "up " + status.uptime.durationString]
            .joined(separator: " · ")
    }

    var body: some View {
        let active = fleet.librarySessions(on: [mac]).filter { $0.terminal.attention == .needsYou || $0.terminal.attention == .working }
        List {
            Section { hero }
            if !active.isEmpty || !servers.isEmpty {
                Section("Running now") {
                    ForEach(active) { ModernChatRow(entry: $0, open: nav.open) }
                    ForEach(servers) { ModernServerRow(server: $0) }
                }
            }
            Section("Usage") { MacMetricsSection() }
            Section("Sound and power") {
                SoundPowerCard()
                KeepAwakeRow()
                Button { Task { await mac.macAction(.sleepDisplay) } } label: {
                    RowLabel(title: "Sleep display", subtitle: "Screen off", systemImage: "moon")
                }.foregroundStyle(.primary)
            }
            OpenWindowsSection()
            Section("On this Mac") {
                if let home = mac.hello?.home { link(.directory(home), "Files", "Browse, open and save", "folder") }
                link(.transfer, "Send & Receive", "Files, photos and the clipboard", "arrow.up.arrow.down.square")
                link(.apps, "Apps", "Open, switch, quit", "square.grid.3x3")
                link(.ports, "Dev Servers", "Preview on this device", "globe")
                link(.processes, "Processes", "What's using the CPU", "cpu")
                link(.shortcuts, "Shortcuts", "Run Mac shortcuts", "square.2.layers.3d")
            }
            MacPermissionsSection(model: mac)
        }
        .listStyle(.insetGrouped)
        .navigationTitle(mac.displayName)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Mac Settings", systemImage: "slider.horizontal.3") { showSettings = true }
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                MacSettingsView().environment(mac)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } } }
            }
        }
        .refreshable { await mac.refreshAll(); await loadServers() }
        .task {
            var tick = 0
            while !Task.isCancelled {
                await mac.refreshStatus()
                // A Mac doesn't say when a server starts or stops, so it's asked while this is on screen.
                if tick % 5 == 0 { await loadServers() }
                tick += 1
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// How the Mac is, and the way to its screen: the first thing you'd want from it.
    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(mac.connectionTone.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        StatusDot(tone: mac.connectionTone, pulsing: mac.state == .connecting)
                        Text(mac.connectionText).font(.subheadline.weight(.medium))
                    }
                    if let system { Text(system).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            // A button, not a row: the one thing most people open a Mac for.
            Button { mac.path.append(.screen) } label: {
                Label("Show Screen", systemImage: "display")
                    .font(.headline)
                    // Modern's tint is the text color, so the label takes the background's: dark
                    // on a light button in dark mode, light on a dark one in light mode.
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(mac.state != .connected)
            .accessibilityIdentifier("show-screen")
        }
        .padding(.vertical, 6)
    }

    private func link(_ route: Route, _ title: String, _ subtitle: String, _ icon: String) -> some View {
        NavigationLink(value: route) { RowLabel(title: title, subtitle: subtitle, systemImage: icon) }
    }

    private func loadServers() async {
        guard mac.state == .connected, let found = try? await mac.devServers(sitesOnly: true) else { return }
        servers = found.filter { $0.place != nil }
    }
}

/// Something a project serves, such as `npm run dev` on port 3000. A tap opens it in the browser
/// here, at the Mac's Tailscale address, or through a port the Mac passes on when the server only
/// listens on the Mac itself.
struct ModernServerRow: View {
    @Environment(AppModel.self) private var mac
    @Environment(\.openURL) private var openURL
    let server: DevServer
    var showsPlace = true
    @State private var opening = false
    @State private var problem: String?

    var body: some View {
        Button {
            opening = true
            Task {
                defer { opening = false }
                do { openURL(try await mac.address(ofPort: server.port, localOnly: server.listener.localOnly)) }
                catch { problem = error.localizedDescription }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "globe").frame(width: 30).foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: showsPlace ? (server.place ?? server.process) : "localhost:\(server.port)").font(.body)
                    Text(verbatim: showsPlace ? "\(server.process) · localhost:\(server.port)" : server.process)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if opening { ProgressView().controlSize(.mini) }
                else { Text("Open").font(.subheadline.weight(.semibold)).foregroundStyle(.blue) }
            }.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(opening)
        .accessibilityHint("Opens in your browser")
        .accessibilityIdentifier("dev-server-\(server.port)")
        .alert("Couldn't Open It", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }
}

// MARK: - Focus

/// Focus: the sessions you're working on now, from any project. What was active in the last few
/// hours joins by itself, you can add any other, and one tap sends one to idle until it's active
/// again. Kept on this device.
@MainActor
@Observable
final class ModernFocus {
    static let shared = ModernFocus()
    /// How long after its last change a session still counts as recent.
    static let recent: TimeInterval = 3 * 3600
    private static let addedKey = "perla.focus.added"
    private static let idledKey = "perla.focus.idled"

    private(set) var added: Set<String>
    private(set) var idled: [String: Date]

    private init() {
        let defaults = UserDefaults.standard
        added = Set(defaults.stringArray(forKey: Self.addedKey) ?? [])
        idled = (defaults.dictionary(forKey: Self.idledKey) as? [String: Date]) ?? [:]
    }

    static func key(_ entry: HerdrEntry) -> String { entry.mac.macID + "|" + entry.terminal.address }

    func contains(_ entry: HerdrEntry, now: Date = Date()) -> Bool {
        let key = Self.key(entry), session = entry.terminal
        let last = session.lastActive ?? .distantPast
        // Sent to idle, and nothing has happened in it since.
        if let since = idled[key], last <= since { return false }
        if added.contains(key) { return true }
        guard session.provider != nil || session.isAgent || session.isPinned else { return false }
        return session.attention == .needsYou || session.attention == .working || now.timeIntervalSince(last) < Self.recent
    }

    func add(_ entry: HerdrEntry) {
        let key = Self.key(entry)
        added.insert(key)
        idled[key] = nil
        save()
    }

    func idle(_ entry: HerdrEntry) {
        let key = Self.key(entry)
        added.remove(key)
        idled[key] = Date()
        save()
    }

    func toggle(_ entry: HerdrEntry) {
        if contains(entry) { idle(entry) } else { add(entry) }
    }

    private func save() {
        // A week on, what was idled has long since moved on or gone.
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        idled = idled.filter { $0.value > weekAgo }
        UserDefaults.standard.set(Array(added), forKey: Self.addedKey)
        UserDefaults.standard.set(idled, forKey: Self.idledKey)
    }
}

extension Fleet {
    /// Every open session on every Mac but the agents' own, each with its Mac.
    func allSessions() -> [HerdrEntry] {
        herdrMacs.flatMap { mac -> [HerdrEntry] in
            guard let store = mac.herdr.store else { return [] }
            return store.terminals.values.filter { $0.isLive && $0.labels["perla.bot"] == nil }
                .map { HerdrEntry(mac: mac, store: store, terminal: $0) }
        }
    }

    /// What's in Focus: waiting first, then working, then the most recent.
    func focusSessions(_ focus: ModernFocus) -> [HerdrEntry] {
        allSessions().filter { focus.contains($0) }.sorted { a, b in
            let rank: (HerdrTerminal) -> Int = { $0.attention == .needsYou ? 0 : $0.attention == .working ? 1 : 2 }
            if rank(a.terminal) != rank(b.terminal) { return rank(a.terminal) < rank(b.terminal) }
            return (a.terminal.lastActive ?? .distantPast) > (b.terminal.lastActive ?? .distantPast)
        }
    }
}

/// Adds sessions to Focus, or takes them out: every open session, by project.
private struct ModernFocusPicker: View {
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    private var focus: ModernFocus { .shared }

    private struct Project: Identifiable {
        let id: String
        let title: String
        var entries: [HerdrEntry]
    }

    private var projects: [Project] {
        var groups: [String: Project] = [:]
        var order: [String] = []
        let entries = fleet.allSessions().filter { entry in
            query.isEmpty || [entry.terminal.headline, entry.title, entry.terminal.provider?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }.sorted { ($0.terminal.lastActive ?? .distantPast) > ($1.terminal.lastActive ?? .distantPast) }
        for entry in entries {
            let id = entry.mac.macID + "/" + (entry.place?.space.id ?? "-")
            if groups[id] == nil {
                order.append(id)
                groups[id] = Project(id: id, title: entry.place?.space.displayName ?? "Other", entries: [])
            }
            groups[id]?.entries.append(entry)
        }
        return order.compactMap { groups[$0] }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(projects) { project in
                    Section(project.title) {
                        ForEach(project.entries) { entry in
                            let inFocus = focus.contains(entry)
                            Button { focus.toggle(entry) } label: {
                                HStack(spacing: 12) {
                                    SessionMark(provider: entry.terminal.provider).frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.terminal.headline).lineLimit(2)
                                        Text([entry.terminal.provider?.name ?? entry.terminal.displayName,
                                              entry.terminal.lastActive.map { SessionAge.words($0) }].compactMap { $0 }.joined(separator: " · "))
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: inFocus ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(inFocus ? Color.accentColor : Color.secondary)
                                }.contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(inFocus ? "In Focus" : "Not in Focus")
                        }
                    }
                }
            }
            .overlay { if projects.isEmpty { ContentUnavailableView("No open sessions", systemImage: "bubble.left.and.bubble.right") } }
            .searchable(text: $query, prompt: "Search sessions")
            .navigationTitle("Add to Focus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// A wide screen's way between Focus, Projects, Macs and Agents, at the top of the sidebar.
struct ModernSectionPicker: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @AppStorage("perla.projects.mode") private var mode = ModernLibrary.ProjectsMode.projects

    private enum Section: String, CaseIterable {
        case focus = "Focus", projects = "Projects", macs = "Macs", agents = "Agents"
    }

    private var selection: Binding<Section> {
        Binding {
            switch nav.modernTab {
            case .projects: mode == .focus ? .focus : .projects
            case .macs: .macs
            case .agents: .agents
            }
        } set: { next in
            switch next {
            case .focus, .projects:
                mode = next == .focus ? .focus : .projects
                nav.selectModernTab(.projects)
            case .macs: nav.selectModernTab(.macs)
            case .agents: nav.selectModernTab(.agents)
            }
        }
    }

    var body: some View {
        Picker("Show", selection: selection) {
            ForEach(Section.allCases, id: \.self) { Text($0.rawValue) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .accessibilityIdentifier("modern-sections")
    }
}
