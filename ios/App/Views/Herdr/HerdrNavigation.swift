import PerlaKit
import SwiftUI

// Where you are in Herdr mode, on any width. Narrow: the home list with a stack over it, or the
// Mac's own screens. Wide: the same list as a sidebar and one detail. Both read the same state, so
// resizing keeps your place.

/// A place in Herdr mode: one terminal, one space, the chat with a bot, or the Mac's own screens.
enum HerdrPlace: Hashable, Codable {
    case terminal(macID: String, address: String)
    case space(macID: String, spaceID: String)
    case bot(macID: String, id: String)
    /// One of a Mac's own screens, such as a project's files or a diff, pushed in Modern's stacks.
    case route(macID: String, route: Route)
    case mac

    var macID: String? {
        switch self {
        case .terminal(let macID, _), .space(let macID, _), .bot(let macID, _), .route(let macID, _): macID
        case .mac: nil
        }
    }
}

/// A narrow screen's tabs: the terminals (spaces and agents), the bots, and the Mac's own screens.
enum HerdrSection: Hashable {
    case home, bots, mac
}

@MainActor
@Observable
final class HerdrNavigator {
    private(set) var chatLibrary = false

    func setChatLibrary(_ enabled: Bool) {
        guard chatLibrary != enabled else { return }
        // The other look builds its screens again from the path: the one you're on, not the first opened.
        settleLooking()
        chatLibrary = enabled
        if enabled, section == .bots {
            homePath = botsPath
            section = .home
        } else if !enabled, let i = homePath.firstIndex(where: { if case .bot = $0 { return true }; return false }) {
            botsPath = Array(homePath[i...])
            homePath.removeSubrange(i...)
            section = .bots
        }
    }

    struct Resume: Codable, Equatable {
        var tab: LibraryTab
        var path: [HerdrPlace]
    }

    var resume: Resume {
        var path = isWide ? (selection.map { [$0] + detailPath } ?? []) : homePath
        if case .terminal? = path.last, let looking { path[path.count - 1] = looking }
        return Resume(tab: modernTab, path: path.prefix { $0 != .mac }.map { $0 })
    }

    func restore(_ saved: Resume, macIDs: Set<String>) {
        let path = saved.path.prefix { $0.macID.map(macIDs.contains) == true }
        modernTab = saved.tab
        if isWide {
            selection = path.first
            detailPath = Array(path.dropFirst())
        } else { homePath = Array(path) }
    }

    /// Perla opens on Projects, where what needs you is listed first.
    private(set) var modernTab = LibraryTab.projects
    private var savedTabPaths: [LibraryTab: [HerdrPlace]] = [:]

    /// Narrow Modern: the sidebar is over the screen, as Grok's slides in from the left.
    var sidebarOpen = false

    func selectModernTab(_ next: LibraryTab, atRoot: Bool = false) {
        sidebarOpen = false
        guard next != modernTab || atRoot else { return }
        var current = isWide ? (selection.map { [$0] + detailPath } ?? []) : homePath
        if case .terminal? = current.last, let looking {
            current[current.count - 1] = looking
        }
        savedTabPaths[modernTab] = current
        let path = atRoot ? [] : savedTabPaths[next] ?? []
        modernTab = next
        looking = nil
        section = .home
        if isWide {
            selection = path.first
            detailPath = Array(path.dropFirst())
            columns = .all
        } else {
            homePath = path
        }
    }

    var section = HerdrSection.home
    /// Narrow: screens pushed over the home list.
    var homePath: [HerdrPlace] = []
    /// Narrow: screens pushed over the list of bots: a chat.
    var botsPath: [HerdrPlace] = []
    /// Wide: what the detail shows. Choosing something else starts its own stack.
    var selection: HerdrPlace? {
        didSet { if selection != oldValue { detailPath = [] } }
    }
    /// Wide: screens pushed over the selection, such as a pane opened from a space.
    var detailPath: [HerdrPlace] = []
    /// The terminal a terminal screen is showing now. Its tab strip and pane swipes change it
    /// without pushing anything.
    var looking: HerdrPlace?
    @ObservationIgnored private var lookingScreen: UUID?

    func look(at place: HerdrPlace, by screen: UUID) {
        looking = place
        lookingScreen = screen
    }

    func stopLooking(by screen: UUID) {
        guard lookingScreen == screen else { return }
        looking = nil
        lookingScreen = nil
    }
    var isWide = false
    var columns = NavigationSplitViewVisibility.all
    var showsSettings = false
    /// The sheet that makes a bot is up.
    var showsNewBot = false
    /// The list of what bots wait on you for is up.
    var showsApprovals = false
    var problem: String?

    /// The screen in front, so a banner never announces what you're already looking at.
    var onScreen: HerdrPlace? {
        if showsMac { return .mac }
        if sidebarOpen { return nil }
        if isWide { return looking ?? detailPath.last ?? selection }
        if section == .bots { return botsPath.last }
        return looking ?? homePath.last
    }

    /// The Mac's own screens are showing (Perla's `showsControls`). In Modern they're the Macs tab.
    var showsMac: Bool {
        if chatLibrary { return modernTab == .macs }
        return isWide ? selection == .mac : section == .mac
    }

    /// A terminal's tabs and pane swipes change what it shows without touching the path. This writes
    /// the one showing into the path, where the screen came in, so a screen made again opens on it.
    func settleLooking() {
        guard let looking, case .terminal = looking else { return }
        if isWide {
            if case .terminal? = detailPath.last { detailPath[detailPath.count - 1] = looking }
            else if detailPath.isEmpty, case .terminal? = selection { selection = looking }
        } else if section == .bots {
            if case .terminal? = botsPath.last { botsPath[botsPath.count - 1] = looking }
        } else if case .terminal? = homePath.last {
            homePath[homePath.count - 1] = looking
        }
    }

    /// Opens a place over what's showing, as tapping a row does.
    func push(_ place: HerdrPlace) {
        if chatLibrary, place == .mac { return selectModernTab(.macs) }
        if isWide {
            if case .terminal = place, case .space = selection { detailPath.append(place) } else { selection = place }
            return
        }
        if place == .mac { return section = .mac }
        if chatLibrary { section = .home; homePath.append(place); return }
        // A chat opens in the Bots tab. A terminal opened from a chat goes to the Terminals tab,
        // where the bars are dark as a terminal needs; the chat is still there under Bots.
        if case .bot = place {
            section = .bots
            botsPath.append(place)
        } else if section == .bots {
            section = .home
            homePath = [place]
        } else {
            section = .home
            homePath.append(place)
        }
    }

    /// Opens a place from anywhere, such as a banner.
    func open(_ place: HerdrPlace) {
        if chatLibrary {
            sidebarOpen = false
            if place == .mac { return selectModernTab(.macs) }
            // As in Grok, every chat and project opens in the main area, in place of what was there.
            if modernTab != .projects { selectModernTab(.projects, atRoot: true) }
        }
        if isWide { return selection = place }
        if place == .mac { return section = .mac }
        if chatLibrary { section = .home; homePath = [place]; return }
        if case .bot = place {
            section = .bots
            botsPath = [place]
        } else {
            section = .home
            homePath = [place]
        }
    }

    func setShowsMac(_ shown: Bool, otherwise fallback: HerdrPlace?) {
        guard shown != showsMac else { return }
        if chatLibrary { return selectModernTab(shown ? .macs : .projects) }
        if isWide { selection = shown ? .mac : fallback } else { section = shown ? .mac : .home }
    }

    /// Carries what's on screen across a resize between the stack and the sidebar.
    func setWide(_ wide: Bool, urgent: HerdrPlace?) {
        guard wide != isWide else { return }
        if wide {
            if section == .mac {
                selection = .mac
            } else if section == .bots, let first = botsPath.first {
                selection = first
                detailPath = Array(botsPath.dropFirst())
            } else if let first = homePath.first {
                selection = first
                detailPath = Array(homePath.dropFirst())
            } else if selection == nil || selection == .mac {
                selection = urgent
            }
        } else if let selection {
            if selection == .mac {
                section = .mac
            } else if case .bot = selection, !chatLibrary {
                section = .bots
                botsPath = [selection] + detailPath
            } else {
                section = .home
                homePath = [selection] + detailPath
            }
        }
        isWide = wide
    }

    func showChatLibrary() {
        if isWide { columns = .all }
        else { section = .home; homePath = [] }
    }

    func run(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}

extension HerdrStore {
    /// The terminal a tab opens on: the pane last looked at here, else its first.
    func front(of tab: HerdrTab) -> String? {
        let all = tab.root.terminals
        return focusedTerminals[tab.id].flatMap { all.contains($0) ? $0 : nil } ?? all.first
    }

    /// The terminal a space opens on: its tab last shown here, else its first.
    func front(of space: HerdrSpace) -> String? {
        (space.tabs.first { $0.id == selectedTabs[space.id] } ?? space.tabs.first).flatMap { front(of: $0) }
    }
}

extension EnvironmentValues {
    /// Rows in the wide sidebar select; elsewhere they push.
    @Entry var herdrInSidebar = false
}

// MARK: - Every Mac's agents

/// One terminal, with the Mac it runs on.
struct HerdrEntry: Identifiable {
    let mac: AppModel
    let store: HerdrStore
    let terminal: HerdrTerminal
    let id: HerdrPlace

    @MainActor
    init(mac: AppModel, store: HerdrStore, terminal: HerdrTerminal) {
        self.mac = mac
        self.store = store
        self.terminal = terminal
        id = .terminal(macID: mac.macID, address: terminal.address)
    }

    @MainActor var place: (space: HerdrSpace, tab: HerdrTab)? { store.layout.place(of: terminal.address) }
    /// The space's name, or the terminal's own when it isn't in one.
    @MainActor var title: String { place?.space.displayName ?? terminal.displayName }
}

extension Fleet {
    func mac(_ id: String?) -> AppModel? {
        macs.first { $0.macID == id }
    }

    /// Macs whose terminals are reachable first, so one that's offline doesn't push the rest down.
    var herdrMacs: [AppModel] {
        macs.filter { $0.herdr.store?.isConnected == true } + macs.filter { $0.herdr.store?.isConnected != true }
    }

    /// Every agent on every Mac, as Herdr's inbox sorts them: pinned, needs you, done, working, idle.
    /// Helpers sit under the agent that started them, unless they need you themselves.
    var herdrInbox: [HerdrEntry] {
        macs.flatMap { mac -> [HerdrEntry] in
            guard let store = mac.herdr.store else { return [] }
            return store.inbox
                .filter { terminal in
                    guard let parent = terminal.parent, store.terminals[parent]?.isLive == true else { return true }
                    return terminal.attention == .needsYou
                }
                .map { HerdrEntry(mac: mac, store: store, terminal: $0) }
        }
        .sorted { a, b in
            if a.terminal.isPinned != b.terminal.isPinned { return a.terminal.isPinned }
            if a.terminal.attention != b.terminal.attention { return a.terminal.attention < b.terminal.attention }
            return (a.terminal.statusSince ?? .distantPast) > (b.terminal.statusSince ?? .distantPast)
        }
    }

    /// How many agents need you, on every Mac.
    var herdrNeedsYouCount: Int {
        macs.reduce(0) { count, mac in
            count + (mac.herdr.store?.terminals.values.count { $0.isLive && $0.attention == .needsYou } ?? 0)
        }
    }
}

// MARK: - Pushed screens

/// A pushed terminal or space, with its Mac in the environment. Pushed and collapsed screens are built
/// outside the view that pushed them, so they get it here.
struct HerdrDestination: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    let place: HerdrPlace
    @AppStorage("perla.modernSessions") private var modern = true

    var body: some View {
        if let mac = fleet.mac(place.macID) {
            content(mac).environment(mac).toolbarVisibility(modern ? .automatic : .hidden, for: .tabBar)
                .modifier(GrokFirstScreen(place: place))
        } else {
            ContentUnavailableView("This Mac Isn't Paired", systemImage: "laptopcomputer.slash")
        }
    }

    @ViewBuilder
    private func content(_ mac: AppModel) -> some View {
        switch place {
        case .terminal(_, let address):
            HerdrTerminalScreen(address: address)
                .onAppear { mac.herdr.store?.markSeen(address) }
                .onChange(of: mac.herdr.store?.terminals[address]?.turn) { mac.herdr.store?.markSeen(address) }
        case .space(_, let spaceID):
            if modern { ModernWorkspace(spaceID: spaceID) } else { HerdrSpaceScreen(spaceID: spaceID) }
        case .bot(_, let id):
            BotChatScreen(botID: id)
        case .route(_, let route):
            RouteView(route: route)
                .environment(\.routeLink) { nav.push(.route(macID: mac.macID, route: $0)) }
        case .mac:
            EmptyView()
        }
    }
}

extension View {
    /// Herdr's dark list: cards on the canvas.
    func herdrList() -> some View {
        listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(HerdrColor.canvas.ignoresSafeArea())
            .listRowSeparatorTint(HerdrColor.border)
    }

    /// Opens `place` in any of Herdr mode's stacks.
    func herdrDestinations() -> some View {
        navigationDestination(for: HerdrPlace.self) { HerdrDestination(place: $0) }
    }
}

enum HerdrCard {
    /// The rows' card color, a step above the canvas as in Herdr's lists.
    static let fill = SwiftUI.Color(hex: 0x212327)
}
