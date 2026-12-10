import PerlaKit
import SwiftUI

// Herdr mode: spaces, agents and the Mac's own screens. The width decides the arrangement, not the
// device: the Mac window's sidebar as the whole screen when narrow, beside the terminal when there's
// room. It follows the window as it resizes, folds or rotates, and keeps your place.

struct HerdrRoot: View {
    @Environment(Fleet.self) private var fleet
    @State private var nav = HerdrNavigator()
    @State private var answers = HerdrAnswers()
    @AppStorage("perla.modernSessions") private var modern = true
    @AppStorage("perla.modern.resume") private var savedRoute = Data()
    @State private var didRestore = false
    @State private var width: CGFloat = 0
    /// The phone's own appearance, which the bots' screens follow.
    @Environment(\.colorScheme) private var systemScheme

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isWide: Bool {
        // Modern needs room for both the workspace list and a readable conversation.
        if modern { return horizontalSizeClass == .regular && width >= 720 }
        return width >= 640
    }

    var body: some View {
        @Bindable var nav = nav
        ZStack {
            if width == 0 {
                HerdrColor.canvas.ignoresSafeArea()
            } else if modern {
                ModernLibraryRoot(wide: isWide)
            } else if nav.isWide {
                HerdrSplitView()
            } else {
                HerdrNarrow()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(alignment: .top) { HerdrBanner() }
        .environment(nav)
        .environment(answers)
        .environment(\.systemColorScheme, systemScheme)
        .environment(\.colorScheme, modern ? systemScheme : .dark)
        .tint(modern ? Color.primary : HerdrColor.accent)
        .onChange(of: modern, initial: true) { _, enabled in
            nav.setChatLibrary(enabled)
            guard enabled, !didRestore else { return }
            if fleet.herdrRequest == nil, let saved = try? JSONDecoder().decode(HerdrNavigator.Resume.self, from: savedRoute) {
                nav.restore(saved, macIDs: Set(fleet.macs.map(\.macID)))
            }
            didRestore = true
        }
        .onChange(of: nav.resume) { _, route in
            if modern, didRestore, let data = try? JSONEncoder().encode(route) { savedRoute = data }
        }
        .onChange(of: modern ? false : isWide, initial: true) { _, wide in
            guard width > 0 else { return }
            // Modern's stack is one on any width: wide, the sidebar sits beside it instead of over it.
            nav.setWide(wide, urgent: fleet.herdrInbox.first?.id)
        }
        // Opening on a wide screen shows the most urgent agent, once there is one. Never moves you.
        .onChange(of: fleet.herdrInbox.first?.id, initial: true) { _, urgent in
            if nav.isWide, nav.selection == nil { nav.selection = urgent }
        }
        // Waiting agents' questions, read when one starts waiting or its status changes.
        .onChange(of: fleet.herdrWaiting, initial: true) { _, waiting in answers.update(waiting, fleet: fleet) }
        // Perla's own screens open the Mac part, such as a notification for a Claude session or ⌘1.
        .onChange(of: fleet.current?.showsControls) { _, shown in
            nav.setShowsMac(shown == true, otherwise: fleet.herdrInbox.first?.id)
        }
        // A notification, the widget or the Live Activity asks for a terminal, or the inbox.
        .onChange(of: fleet.herdrRequest, initial: true) { _, request in
            guard let request else { return }
            fleet.herdrRequest = nil
            if let bot = request.bot, let macID = request.macID ?? fleet.bots.first(where: { $0.bot.id == bot })?.mac.macID ?? fleet.macs.first?.macID {
                nav.open(.bot(macID: macID, id: bot))
            } else if request.showsBots {
                if modern { nav.selectModernTab(.agents, atRoot: true) }
                else if nav.isWide { nav.selection = fleet.bots.first.map { .bot(macID: $0.mac.macID, id: $0.bot.id) } } else {
                    nav.section = .bots
                    nav.botsPath = []
                }
            } else if let address = request.address, let macID = request.macID ?? fleet.macs.first?.macID {
                nav.open(.terminal(macID: macID, address: address))
            } else if nav.isWide {
                nav.selection = fleet.herdrInbox.first?.id
            } else {
                nav.section = .home
                nav.homePath = []
            }
        }
        // A bot that's gone, such as one deleted from its own page, takes its chat with it.
        .onChange(of: fleet.bots.map(\.id)) { oldIDs, ids in
            let removed = Set(oldIDs).subtracting(ids)
            let gone: (HerdrPlace) -> Bool = { place in
                if case .bot(let macID, let id) = place { return removed.contains("\(macID):\(id)") }
                return false
            }
            if let index = nav.homePath.firstIndex(where: gone) { nav.homePath.removeSubrange(index...) }
            if let index = nav.botsPath.firstIndex(where: gone) { nav.botsPath.removeSubrange(index...) }
            if let selection = nav.selection, gone(selection) { nav.selection = nil }
        }
        .onChange(of: nav.showsMac) { _, shown in
            if fleet.current?.showsControls != shown { fleet.current?.showsControls = shown }
        }
        .sheet(isPresented: $nav.showsSettings) {
            SettingsView().environment(fleet.current)
        }
        // A call covers everything until it's over, wherever it was started from.
        .fullScreenCover(isPresented: Binding { BotCall.shared.isShown } set: { if !$0 { BotCall.shared.dismiss() } }) {
            BotCallScreen()
        }
        .sheet(isPresented: $nav.showsNewBot) {
            // A sheet starts outside this screen's environment, so it's told the phone's appearance again.
            BotEditor(bot: nil).environment(nav).messagesLook().environment(\.systemColorScheme, systemScheme)
        }
        .sheet(isPresented: $nav.showsApprovals) {
            BotApprovals().environment(nav).messagesLook().environment(\.systemColorScheme, systemScheme)
        }
        .alert("Couldn't Do That", isPresented: Binding(get: { nav.problem != nil }, set: { if !$0 { nav.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(nav.problem ?? "")
        }
        .focusedSceneValue(\.openMac, fleet.current)
    }
}

/// Narrow: three tabs. Terminals is the home list with terminals pushed over it, Bots the chats,
/// Mac the Mac's own screens.
private struct HerdrNarrow: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @Environment(\.systemColorScheme) private var systemScheme

    var body: some View {
        @Bindable var nav = nav
        TabView(selection: $nav.section) {
            Tab("Terminals", systemImage: "terminal", value: HerdrSection.home) {
                NavigationStack(path: $nav.homePath) {
                    HerdrHomeScreen().herdrDestinations()
                }
            }
            .badge(fleet.herdrNeedsYouCount)
            Tab("Bots", systemImage: "bubble.left.and.bubble.right", value: HerdrSection.bots) {
                // The whole stack, bars and side bar included, looks as Messages does.
                NavigationStack(path: $nav.botsPath) {
                    BotsHomeScreen().herdrDestinations()
                }
                .messagesLook()
            }
            .badge(fleet.bots.reduce(0) { $0 + $1.bot.unread })
            Tab("Mac", systemImage: "laptopcomputer", value: HerdrSection.mac) {
                HerdrMacContent()
            }
        }
        // The bars, the tab bar and an iPhone Duo's side bar take their glass from here, so on the
        // Bots tab they're the phone's own, as in Messages, and dark over the terminals.
        .environment(\.colorScheme, nav.section == .bots ? systemScheme : .dark)
        // With one Mac there's no list to choose from: the tab opens it.
        .onChange(of: nav.section, initial: true) { _, section in
            if section == .mac, fleet.macs.count == 1, fleet.openMacID == nil, let mac = fleet.macs.first { fleet.select(mac) }
        }
    }
}

/// Everything Perla does that Herdr doesn't: the Macs list, then a Mac's own screens.
struct HerdrMacContent: View {
    @Environment(Fleet.self) private var fleet

    var body: some View {
        if let mac = fleet.mac(fleet.openMacID) {
            MacScreen()
                .environment(mac)
                .id(mac.macID) // Each Mac has its own screens.
        } else {
            NavigationStack { MacsHomeView() }
        }
    }
}
