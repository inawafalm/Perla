import PerlaKit
import PerlaScreenClient
import SwiftUI

@main
struct PerlaDevApp: App {
    @UIApplicationDelegateAdaptor(PerlaAppDelegate.self) private var appDelegate
    @State private var fleet = Fleet.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let page = UserDefaults.standard.string(forKey: "agentsGallery") {
                    AgentsGallery(page: page)
                } else {
                    RootView()
                }
                #else
                RootView()
                #endif
            }
            .environment(fleet)
            .onOpenURL { url in
                if let pairing = Pairing(url: url) {
                    fleet.add(pairing)
                } else if url.scheme == PDProtocol.urlScheme, url.host == "call", let id = url.pathComponents.dropFirst().first,
                          let entry = fleet.bots.first(where: { $0.bot.id == id }) {
                    // perladev://call/<id> calls that bot.
                    Task { await BotCall.shared.start(entry.bot, on: entry.mac) }
                } else if url.scheme == PDProtocol.urlScheme, url.host == "bot" {
                    // perladev://bot/<id> opens that chat; perladev://bot the list of bots.
                    fleet.openBot(macID: nil, bot: url.pathComponents.dropFirst().first)
                } else if let link = AgentLinks.parse(url) {
                    // From the agents widget or Live Activity.
                    fleet.openHerdr(macID: link.macID, address: link.address)
                } else {
                    fleet.current?.open(url)
                }
            }
            #if DEBUG
            // Simulator testing: `simctl launch … -pairURL perladev://pair?…`
            .task {
                if let raw = UserDefaults.standard.string(forKey: "pairURL"), let url = URL(string: raw),
                   let pairing = Pairing(url: url) { fleet.add(pairing) }
            }
            #endif
            .onChange(of: scenePhase, initial: true) { _, phase in
                fleet.setActive(phase == .active)
                switch phase {
                case .background: Notifier.shared.appDidEnterBackground()
                case .active: Notifier.shared.appWillEnterForeground()
                default: break
                }
            }
            .onAppear { Notifier.shared.start(fleet: fleet) }
        }
        .commands { MacCommands() }

        // On an iPad, a terminal, a session or the Mac's screen in a window of its own, beside the rest.
        WindowGroup("Perla", id: PerlaWindowTarget.sceneID, for: PerlaWindowTarget.self) { $target in
            PerlaWindowContent(target: target)
                .environment(fleet)
        }
        .backgroundTask(.appRefresh(Notifier.refreshTask)) {
            await Notifier.shared.backgroundRefresh()
        }
    }
}

/// What a window of its own shows: one terminal or session, or a Mac's screen.
struct PerlaWindowTarget: Codable, Hashable {
    static let sceneID = "perla-window"

    enum Kind: String, Codable { case terminal, screen }
    var kind: Kind
    var macID: String
    var address: String?
}

/// "Open in New Window", where the device has windows (an iPad); nothing elsewhere.
struct OpenInWindowButton: View {
    let target: PerlaWindowTarget
    var title: LocalizedStringKey = "Open in New Window"
    @Environment(\.supportsMultipleWindows) private var supportsWindows
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if supportsWindows {
            Button(title, systemImage: "macwindow.badge.plus") {
                openWindow(id: PerlaWindowTarget.sceneID, value: target)
            }
        }
    }
}

/// A window of its own. It has what the main window gives a terminal screen: the Mac, a
/// navigator and the agents' questions.
struct PerlaWindowContent: View {
    let target: PerlaWindowTarget?
    @Environment(Fleet.self) private var fleet
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage("perla.modernSessions") private var modern = true
    @State private var nav = HerdrNavigator()
    @State private var answers = HerdrAnswers()

    var body: some View {
        NavigationStack {
            if let target, let mac = fleet.mac(target.macID) {
                content(target, mac: mac).environment(mac)
            } else {
                ContentUnavailableView("Nothing to Show", systemImage: "macwindow",
                                       description: Text("Open a session or the Mac's screen in a new window from its menu."))
            }
        }
        .environment(nav)
        .environment(answers)
        .environment(\.systemColorScheme, systemScheme)
        .environment(\.colorScheme, modern ? systemScheme : .dark)
        .tint(modern ? Color.primary : HerdrColor.accent)
        .onChange(of: fleet.herdrWaiting, initial: true) { _, waiting in answers.update(waiting, fleet: fleet) }
    }

    @ViewBuilder
    private func content(_ target: PerlaWindowTarget, mac: AppModel) -> some View {
        switch target.kind {
        case .terminal:
            if let address = target.address {
                HerdrTerminalScreen(address: address)
                    .onAppear { mac.herdr.store?.markSeen(address) }
            }
        case .screen:
            if let pairing = mac.pairing {
                RemoteScreenView(name: mac.hello?.hostname ?? "your Mac", host: pairing.host,
                                 port: pairing.port + 1, token: pairing.token, window: nil,
                                 loadWindows: { try await mac.windowChoices() }) {
                    dismissWindow()
                }
            }
        }
    }
}
