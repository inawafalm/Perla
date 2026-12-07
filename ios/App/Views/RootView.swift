import PerlaKit
import SwiftUI

struct RootView: View {
    @Environment(Fleet.self) private var fleet
    @AppStorage("perla.didChooseAppLayout") private var didChooseLayout = false
    @AppStorage("perla.modernSessions") private var modern = true
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        @Bindable var fleet = fleet
        Group {
            if !didChooseLayout {
                PerlaLayoutChoice { choice in
                    modern = choice
                    didChooseLayout = true
                }
            } else if fleet.macs.isEmpty {
                OnboardingView()
            } else {
                HerdrRoot().modifier(TailscaleConnectionHelp())
            }
        }
        .sheet(isPresented: $fleet.showsAddMac) { OnboardingView(isAddingMac: true) }
        .tint(Theme.accent)
        .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
    }
}

private struct TailscaleConnectionHelp: ViewModifier {
    @Environment(Fleet.self) private var fleet
    @Environment(\.scenePhase) private var phase
    @State private var showing = false
    @State private var promptedMacID: String?

    private var unavailableID: String? {
        guard let mac = fleet.current, mac.needsTailscaleHelp,
              !fleet.macs.contains(where: { $0.state == .connected }) else { return nil }
        return mac.macID
    }

    func body(content: Content) -> some View {
        content
            .task(id: phase == .active && !fleet.showsAddMac ? unavailableID : nil) {
                guard phase == .active, !fleet.showsAddMac, let id = unavailableID, promptedMacID != id else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                promptedMacID = id
                showing = true
            }
            .onChange(of: unavailableID) { _, _ in
                promptedMacID = nil
                showing = false
            }
            .onChange(of: phase) { _, phase in
                if phase == .background, !showing { promptedMacID = nil }
            }
            .sheet(isPresented: $showing) {
                if let mac = fleet.current { TailscaleHelpSheet(mac: mac) }
            }
    }
}

struct TailscaleHelpSheet: View {
    let mac: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var showStoreLink = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "laptopcomputer.trianglebadge.exclamationmark").font(.largeTitle)
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Can’t reach your Mac").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Perla connects to \(mac.displayName) over Tailscale. Turn it on in the Tailscale app, then return here.")
                if showStoreLink {
                    Link("Tailscale on the App Store", destination: URL(string: "https://apps.apple.com/app/id1470499037")!)
                }
                Button { openTailscale() } label: {
                    Label("Open Tailscale", systemImage: "arrow.up.right.square").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Button {
                    Task { if mac.state != .connected { await mac.connect() } }
                } label: {
                    Text(mac.state == .connecting ? "Connecting…" : "Try again").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large).disabled(mac.state == .connecting)
                Button("Not now") { dismiss() }.frame(maxWidth: .infinity, minHeight: 44)
            }.frame(maxWidth: 480).padding(24).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: mac.state, initial: true) { _, state in if state == .connected { dismiss() } }
    }

    private func openTailscale() {
        openURL(URL(string: "tailscale://")!) { opened in
            if !opened {
                openURL(URL(string: "io.tailscale.ipn.ios://")!) { opened in showStoreLink = !opened }
            }
        }
    }
}

private struct PerlaLayoutChoice: View {
    let choose: (Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("How do you want to use Perla?").font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("You can switch layouts in Settings.").foregroundStyle(.secondary)
                }
                choice("Modern", icon: "bubble.left.and.bubble.right", detail: "Start coding sessions, browse workspaces, and message your agents.", modern: true)
                choice("Classic", icon: "terminal", detail: "The terminal dashboard with live panes, tabs, and keyboard controls.", modern: false)
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(24).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(Color(.systemBackground))
    }

    private func choice(_ name: String, icon: String, detail: String, modern: Bool) -> some View {
        Button { choose(modern) } label: {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.title2).frame(width: 34)
                VStack(alignment: .leading, spacing: 5) {
                    Text(name).font(.title3.weight(.semibold))
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.secondary)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(modern ? "choose-modern" : "choose-classic")
    }
}

/// Everything Perla does with a Mac: streaming, volume, apps, projects and the rest.
/// It takes the place of the home list on a narrow screen, or is the Mac part of the sidebar's detail.
struct MacScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            Group {
                switch model.tab {
                case .projects: ProjectsHome()
                case .mac: MacDashboardView()
                }
            }
            .navigationTitle(model.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaBar(edge: .top) {
                Picker("Section", selection: $model.tab) {
                    Text("Mac").tag(MacTab.mac)
                    Text("Projects").tag(MacTab.projects)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.bottom, 8)
                .accessibilityIdentifier("mac-section")
            }
            .toolbar {
                // With one Mac there's no list to go back to, and the tab bar leads everywhere else.
                if nav.isWide || fleet.macs.count > 1 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Macs", systemImage: "chevron.backward") { fleet.openMacID = nil }
                            .accessibilityLabel("All Macs")
                            .accessibilityIdentifier("leave-mac")
                    }
                }
            }
            // A collapsed split view builds pushed screens outside this view, so they need the Mac passed in.
            .navigationDestination(for: Route.self) { RouteView(route: $0).environment(model) }
        }
        .focusedSceneValue(\.openMac, model)
        .sheet(isPresented: $model.showsPalette) { CommandPalette() }
        .overlay(alignment: .top) { BannerView() }
    }
}

struct RouteView: View {
    @Environment(AppModel.self) private var model
    let route: Route

    var body: some View {
        switch route {
        // Older links can name it, but it's the Mac section's root now.
        case .mac: MacDashboardView()
        case .project(let path): ProjectView(path: path)
        case .claude(let name): ClaudeSessionView(name: name)
        case .terminal(let id): TerminalScreen(session: model.terminal(id))
        case .repository(let repo, let section): RepositoryView(repo: repo, section: section)
        case .diff(let repo, let target): DiffView(repo: repo, target: target)
        case .directory(let path): DirectoryList(path: path)
        case .file(let path): FileEditorView(path: path)
        case .screen: ScreenContent()
        case .window(let id): ScreenContent(window: id)
        case .inbox: InboxView()
        case .apps: AppsView()
        case .processes: ProcessesView()
        case .ports: PortsView()
        case .web(let url): WebPreviewView(url: url)
        case .transfer: TransferView()
        case .shortcuts: ShortcutsView()
        }
    }
}

struct ClaudeStateDot: View {
    let state: ClaudeState

    var body: some View {
        switch state {
        case .waitingApproval: StatusDot(tone: .warning, pulsing: true).accessibilityLabel("Needs approval")
        case .working: ProgressView().controlSize(.mini).accessibilityLabel("Working")
        case .starting: StatusDot(tone: .neutral).accessibilityLabel("Starting")
        case .idle: StatusDot(tone: .success).accessibilityLabel("Ready")
        }
    }
}

// MARK: - Keyboard

extension FocusedValues {
    @Entry var openMac: AppModel?
}

/// Hardware keyboard shortcuts, in the menu that holding ⌘ shows.
struct MacCommands: Commands {
    @FocusedValue(\.openMac) private var model

    var body: some Commands {
        CommandMenu("Mac") {
            Group {
                Button("Search") { model?.showsPalette = true }.keyboardShortcut("k")
                Button("Back to Macs") {
                    Fleet.shared.openMacID = nil
                    model?.showsControls = true
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                Divider()
                Button("Terminals") { model?.showsControls = false }.keyboardShortcut("1")
                Button("Projects") { go(to: .projects) }.keyboardShortcut("2")
                Button("This Mac") { go(to: .mac) }.keyboardShortcut("3")
                Button("Screen") { show(.screen) }.keyboardShortcut("4")
                Button("Needs You") { show(.inbox) }.keyboardShortcut("5")
                Divider()
                Button("New Terminal") {
                    guard let model else { return }
                    Task { await model.newShell(cwd: model.currentProject?.path) }
                }
                .keyboardShortcut("t")
                Button("New Claude Session") {
                    guard let model, let path = model.currentProject?.path else { return }
                    Task { await model.startClaude(in: path) }
                }
                .keyboardShortcut("n")
            }
            .disabled(model == nil)
        }
    }

    private func go(to tab: MacTab) {
        model?.showsControls = true
        model?.path = []
        model?.tab = tab
    }

    private func show(_ route: Route) {
        model?.showsControls = true
        model?.path = [route]
    }
}
