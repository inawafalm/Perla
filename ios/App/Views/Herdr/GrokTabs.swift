import PerlaKit
import SwiftUI

// ChatGPT's new layout, fitted to Perla: three places under the message box (Home, Agents, More),
// More as a grid of everything else your Mac has, and any of its cards pinned to the bar.

// MARK: - More's cards

/// A card in More: a place of its own (Projects, Focus, Macs), one of the Mac's screens, or Settings.
struct GrokMoreItem: Identifiable, Hashable {
    enum Target: Hashable { case tab(LibraryTab), route(Route), settings }
    let id: String
    let title: String
    let symbol: String
    let color: Color
    let target: Target

    static let all: [GrokMoreItem] = [
        .init(id: "projects", title: "Projects", symbol: "folder.fill", color: .blue, target: .tab(.spaces)),
        .init(id: "focus", title: "Focus", symbol: "scope", color: .orange, target: .tab(.focus)),
        .init(id: "macs", title: "Macs", symbol: "laptopcomputer", color: .gray, target: .tab(.macs)),
        .init(id: "inbox", title: "Needs You", symbol: "bell.badge.fill", color: .red, target: .route(.inbox)),
        .init(id: "screen", title: "Screen", symbol: "display", color: .indigo, target: .route(.screen)),
        .init(id: "ports", title: "Dev Servers", symbol: "globe", color: .teal, target: .route(.ports)),
        .init(id: "apps", title: "Apps", symbol: "square.grid.2x2.fill", color: .purple, target: .route(.apps)),
        .init(id: "processes", title: "Processes", symbol: "cpu", color: .green, target: .route(.processes)),
        .init(id: "transfer", title: "Clipboard & Files", symbol: "doc.on.clipboard.fill", color: .yellow, target: .route(.transfer)),
        .init(id: "shortcuts", title: "Shortcuts", symbol: "bolt.fill", color: .pink, target: .route(.shortcuts)),
        .init(id: "settings", title: "Settings", symbol: "slider.horizontal.3", color: .purple, target: .settings),
    ]

    static func item(_ id: String) -> GrokMoreItem? { all.first { $0.id == id } }
}

/// What tapping a card or a pinned tab does.
@MainActor
enum GrokPlaces {
    /// The Mac a Mac screen opens on: the one open, else the first.
    static func mac(_ fleet: Fleet) -> AppModel? {
        fleet.mac(fleet.openMacID) ?? fleet.herdrMacs.first ?? fleet.macs.first
    }

    static func open(_ item: GrokMoreItem, fleet: Fleet, nav: HerdrNavigator, fromMore: Bool) {
        switch item.target {
        case .tab(let tab):
            withAnimation(.snappy(duration: 0.3)) { nav.selectModernTab(tab, atRoot: true) }
        case .route(let route):
            guard let mac = mac(fleet) else { return }
            // From More it's pushed over the grid; from a pinned tab it's that tab's first screen.
            if !fromMore { nav.selectModernTab(.more, atRoot: true) }
            nav.push(.route(macID: mac.macID, route: route))
        case .settings:
            nav.showsSettings = true
        }
    }
}

// MARK: - The bar

extension View {
    /// The bar of places along the bottom of a first screen, where the sidebar isn't beside it.
    func grokTabBar() -> some View { modifier(GrokTabBarPlacement()) }
}

private struct GrokTabBarPlacement: ViewModifier {
    func body(content: Content) -> some View {
        content.safeAreaBar(edge: .bottom) { GrokTabBarIfNarrow().padding(.bottom, 2) }
    }
}

/// The bar, where the sidebar is over the screen; beside it, the sidebar has the same places.
struct GrokTabBarIfNarrow: View {
    @Environment(\.grokOpenSidebar) private var narrow

    var body: some View {
        if narrow != nil { GrokTabBar() }
    }
}

/// Home, Agents and More, as icons, with a soft pill behind the one you're in. Cards pinned from More
/// join them.
struct GrokTabBar: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @AppStorage(GrokTabBar.pinsKey) private var pins = ""

    static let pinsKey = "perla.grok.pinnedTabs"

    private var pinned: [GrokMoreItem] { pins.split(separator: ",").compactMap { GrokMoreItem.item(String($0)) } }

    /// The pinned card whose place is showing, if any.
    private var current: String {
        switch nav.modernTab {
        case .projects: return "home"
        case .agents: return "agents"
        default:
            let tab = nav.modernTab
            return pinned.first { $0.target == .tab(tab) }?.id ?? "more"
        }
    }

    var body: some View {
        let unread = fleet.bots.reduce(0) { $0 + $1.bot.unread }
        HStack(spacing: 4) {
            tab("home", title: "Home", symbol: "house") { go(.projects) }
            tab("agents", title: "Agents", symbol: "person.2", badge: unread) { go(.agents) }
            ForEach(pinned) { item in
                tab(item.id, title: item.title, symbol: item.symbol) {
                    GrokPlaces.open(item, fleet: fleet, nav: nav, fromMore: false)
                }
            }
            tab("more", title: "More", symbol: "circle.grid.2x2") { go(.more) }
        }
        .frame(maxWidth: .infinity)
    }

    private func go(_ tab: LibraryTab) {
        withAnimation(.snappy(duration: 0.3)) { nav.selectModernTab(tab, atRoot: true) }
    }

    private func tab(_ id: String, title: String, symbol: String, badge: Int = 0, action: @escaping () -> Void) -> some View {
        let selected = current == id
        return Button(action: action) {
            Image(systemName: selected ? symbol + ".fill" : symbol)
                .font(.system(size: 21, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(width: 76, height: 48)
                .background(selected ? GrokStyle.selected : .clear, in: .capsule)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 { Circle().fill(.blue).frame(width: 8, height: 8).offset(x: -20, y: 10) }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(badge > 0 ? "\(badge) unread" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("grok-tab-" + id)
    }
}

// MARK: - More

/// Everything that isn't a chat, as a grid of cards, with search along the bottom as in ChatGPT.
struct GrokMore: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @AppStorage(GrokTabBar.pinsKey) private var pins = ""
    @State private var query = ""
    @FocusState private var searching: Bool

    private var items: [GrokMoreItem] {
        GrokMoreItem.all.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(items) { card($0) }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            if query.isEmpty {
                Text("Tap and hold an item to pin it to the tab bar")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 20)
            } else if items.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(GrokStyle.page)
        .navigationTitle("More")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            GrokSidebarButton()
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { nav.showsSettings = true }
            }
        }
        .safeAreaBar(edge: .bottom) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.body.weight(.medium)).accessibilityHidden(true)
                TextField("Search", text: $query).focused($searching).autocorrectionDisabled()
                    .submitLabel(.search).accessibilityIdentifier("grok-more-search")
                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary).buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18).frame(height: 52)
            .background(GrokStyle.card, in: .capsule)
            .overlay { Capsule().strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.06), radius: 14, y: 3)
            .frame(maxWidth: 760).padding(.horizontal, 12).padding(.bottom, 4)
        }
        .grokTabBar()
    }

    private func card(_ item: GrokMoreItem) -> some View {
        let pinned = pins.split(separator: ",").contains { $0 == item.id }
        let needsMac = if case .route = item.target { GrokPlaces.mac(fleet) == nil } else { false }
        return Button { GrokPlaces.open(item, fleet: fleet, nav: nav, fromMore: true) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text(item.title).font(.title3).foregroundStyle(.primary).lineLimit(2)
                    Spacer(minLength: 4)
                    if pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
                }
                Spacer(minLength: 24)
                Image(systemName: item.symbol)
                    .font(.system(size: 26, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(item.color.gradient)
                    .accessibilityHidden(true)
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 124, alignment: .topLeading)
            .background(GrokStyle.card, in: .rect(cornerRadius: 26))
            .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(.primary.opacity(0.07)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.04), radius: 10, y: 2)
            .contentShape(.rect(cornerRadius: 26))
        }
        .buttonStyle(.plain)
        .disabled(needsMac)
        .contextMenu {
            Button(pinned ? "Unpin from Tab Bar" : "Pin to Tab Bar", systemImage: pinned ? "pin.slash" : "pin") { togglePin(item) }
        }
        .accessibilityValue(pinned ? "Pinned to the tab bar" : "")
        .accessibilityIdentifier("grok-more-" + item.id)
    }

    /// Two pins at most, so the bar still fits a phone; a third takes the place of the oldest.
    private func togglePin(_ item: GrokMoreItem) {
        var ids = pins.split(separator: ",").map(String.init)
        if let i = ids.firstIndex(of: item.id) { ids.remove(at: i) } else {
            ids.append(item.id)
            if ids.count > 2 { ids.removeFirst() }
        }
        withAnimation(.snappy) { pins = ids.joined(separator: ",") }
    }
}

// MARK: - Projects

/// Every project on every Mac: the pinned first, then the last active.
struct GrokProject: Identifiable {
    let mac: AppModel
    let space: HerdrSpace
    let terminals: [HerdrTerminal]
    var id: String { mac.macID + "/" + space.id }
    var lastActive: Date { terminals.compactMap(\.lastActive).max() ?? .distantPast }
    var place: HerdrPlace { .space(macID: mac.macID, spaceID: space.id) }
}

extension Fleet {
    func grokProjects(pinned: Set<String>) -> [GrokProject] {
        herdrMacs.flatMap { mac -> [GrokProject] in
            guard let store = mac.herdr.store else { return [] }
            return store.layout.spaces.map { space in
                GrokProject(mac: mac, space: space, terminals: Set(space.tabs.flatMap(\.root.terminals)).compactMap { store.terminals[$0] })
            }
        }
        .sorted { a, b in
            let pa = pinned.contains(a.id), pb = pinned.contains(b.id)
            return pa != pb ? pa : a.lastActive > b.lastActive
        }
    }
}

/// Projects as a page of their own, from More: each with its color, how many chats, and how lately.
struct GrokProjects: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @AppStorage("perla.pinnedWorkspaceIDs") private var pinnedProjects = Data()

    var body: some View {
        let pins = (try? JSONDecoder().decode(Set<String>.self, from: pinnedProjects)) ?? []
        let projects = fleet.grokProjects(pinned: pins)
        List(projects) { project in
            Button { nav.push(project.place) } label: {
                HStack(spacing: 14) {
                    Image(systemName: "folder.fill").font(.system(size: 22))
                        .foregroundStyle(GrokSpaceTag.tint(project.space.displayName).gradient)
                        .frame(width: 30).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: project.space.displayName).font(.body)
                        Text(verbatim: detail(project)).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if pins.contains(project.id) { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.tertiary) }
                    if project.terminals.contains(where: { $0.attention == .needsYou }) {
                        Circle().fill(.blue).frame(width: 8, height: 8).accessibilityLabel("Waiting for you")
                    }
                }
                .frame(minHeight: 52).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("grok-projects-" + project.space.displayName)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(GrokStyle.page)
        .overlay {
            if projects.isEmpty {
                ContentUnavailableView {
                    Label("No Projects Yet", systemImage: "folder")
                } description: { Text("A project is a folder on your Mac that chats run in.") } actions: {
                    HerdrNewSpaceButton().buttonStyle(.bordered)
                }
            }
        }
        .navigationTitle("Projects")
        .toolbar {
            GrokSidebarButton()
            ToolbarItem(placement: .topBarTrailing) { HerdrNewSpaceButton() }
        }
        .grokTabBar()
    }

    private func detail(_ project: GrokProject) -> String {
        let count = project.terminals.count
        return [count == 1 ? "1 chat" : "\(count) chats",
                project.terminals.compactMap(\.lastActive).max().map { SessionAge.words($0) },
                fleet.macs.count > 1 ? project.mac.displayName : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Home's message box and suggestions

/// ChatGPT's one-line box: + on the left, the words, the mic or send on the right. It grows as you
/// write.
struct GrokPillComposer<Leading: View, Trailing: View>: View {
    @Binding var text: String
    let placeholder: String
    var focus: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            leading
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...6)
                .focused(focus)
                .submitLabel(.send)
                .onSubmit(onSubmit)
                .padding(.vertical, 12)
                .accessibilityIdentifier("grok-composer-field")
            trailing
        }
        .padding(.horizontal, 6)
        .background(GrokStyle.card, in: .rect(cornerRadius: 26))
        .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.07), radius: 16, y: 3)
        .frame(maxWidth: 760)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }
}

/// A suggestion under the greeting, as ChatGPT shows one: what to pick up next.
struct GrokSuggestion: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let color: Color
    let action: () -> Void
}

/// The suggestions as a deck: the top card with the next ones peeking under it. A swipe goes to the
/// next; a tap opens it.
struct GrokSuggestionDeck: View {
    let cards: [GrokSuggestion]
    @State private var index = 0
    @State private var drag: CGFloat = 0

    var body: some View {
        let count = cards.count
        ZStack {
            ForEach(Array(cards.enumerated().reversed()), id: \.element.id) { offset, card in
                let depth = (offset - index + count) % count
                if depth < 3 {
                    cardView(card, top: depth == 0)
                        .scaleEffect(1 - CGFloat(depth) * 0.04, anchor: .bottom)
                        .offset(x: depth == 0 ? drag : 0, y: CGFloat(depth) * 10)
                        .opacity(depth == 0 ? 1 : 1 - Double(depth) * 0.25)
                        .zIndex(Double(-depth))
                        .allowsHitTesting(depth == 0)
                        .accessibilityHidden(depth != 0)
                }
            }
        }
        .padding(.bottom, CGFloat(min(count, 3) - 1) * 10)
        .gesture(DragGesture(minimumDistance: 16)
            .onChanged { drag = $0.translation.width }
            .onEnded { value in
                withAnimation(.snappy(duration: 0.3)) {
                    if abs(value.translation.width) > 80, count > 1 {
                        index = (index + (value.translation.width < 0 ? 1 : count - 1)) % count
                    }
                    drag = 0
                }
            })
        .onChange(of: count) { index = 0 }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Next suggestion") { if count > 1 { index = (index + 1) % count } }
        .frame(maxWidth: 620)
        .padding(.horizontal, 16)
    }

    private func cardView(_ card: GrokSuggestion, top: Bool) -> some View {
        Button(action: card.action) {
            HStack(spacing: 14) {
                Image(systemName: card.symbol)
                    .font(.system(size: 24, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(card.color.gradient)
                    .frame(width: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: card.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(verbatim: card.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GrokStyle.card, in: .rect(cornerRadius: 24))
            .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(top ? 0.07 : 0.02), radius: 14, y: 3)
            .contentShape(.rect(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("grok-suggestion")
    }
}
