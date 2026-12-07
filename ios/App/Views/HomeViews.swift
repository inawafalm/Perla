import PerlaKit
import SwiftUI

// MARK: - Rows

/// A row's icon and title, with an optional second line.
struct RowLabel: View {
    let title: String
    var subtitle: String?
    let systemImage: String

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
        }
    }
}

/// A Claude session: its project, where that is, and what it's doing.
private struct ClaudeSessionLabel: View {
    let session: ClaudeSession
    let pending: Int
    let home: String?

    private var stateText: String {
        switch session.state {
        case .waitingApproval: pending > 1 ? "\(pending) approvals" : "Needs approval"
        case .working: "Working"
        case .starting: "Starting"
        case .idle: "Ready"
        }
    }

    var body: some View {
        LabeledContent {
            Text(stateText)
                .foregroundStyle(session.state == .waitingApproval ? Theme.warning : Color.secondary)
        } label: {
            RowLabel(title: URL(fileURLWithPath: session.project).lastPathComponent,
                     subtitle: session.project.abbreviatingHome(home),
                     systemImage: "sparkles")
                .foregroundStyle(.primary)
        }
    }
}

/// A terminal: its title and folder.
private struct TerminalLabel: View {
    let info: TerminalInfo
    let home: String?

    var body: some View {
        RowLabel(title: info.title, subtitle: info.cwd.abbreviatingHome(home), systemImage: info.kind.systemImage)
            .foregroundStyle(.primary)
    }
}

private extension TerminalKind {
    var systemImage: String {
        switch self {
        case .shell: "terminal"
        case .herdr: "square.split.2x2"
        case .claude: "sparkles"
        }
    }
}

// MARK: - Home

/// New group (optionally moving a project into it), or renaming one.
private enum GroupEditor: Identifiable {
    case new(project: String?)
    case rename(UUID)
    var id: String {
        switch self {
        case .new(let project): "new-\(project ?? "")"
        case .rename(let id): "rename-\(id)"
        }
    }
}

/// What's running on this Mac, and its projects.
struct ProjectsHome: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false
    @State private var editor: GroupEditor?
    @State private var editorName = ""

    var body: some View {
        List {
            if !model.approvals.isEmpty {
                Section("Needs you") { AllApprovalsList() }
            }

            RunningSection()

            ProjectsSection(startEditing: startEditing)
        }
        .refreshable { await model.refreshAll() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Search", systemImage: "magnifyingglass") { model.showsPalette = true }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("New Group", systemImage: "folder.badge.plus") { startEditing(.new(project: nil)) }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Settings", systemImage: "gearshape") { showSettings = true }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .alert(editorTitle, isPresented: Binding(get: { editor != nil }, set: { if !$0 { editor = nil } })) {
            TextField("Production, Development…", text: $editorName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { saveEditor() }
        }
    }

    private var editorTitle: String {
        if case .rename = editor { return "Rename Group" }
        return "New Group"
    }

    private func startEditing(_ next: GroupEditor) {
        if case .rename(let id) = next {
            editorName = model.projectGroups.first { $0.id == id }?.name ?? ""
        } else {
            editorName = ""
        }
        editor = next
    }

    private func saveEditor() {
        switch editor {
        case .new(let project):
            if let id = model.addGroup(named: editorName), let project { model.move(project: project, to: id) }
        case .rename(let id):
            model.renameGroup(id, to: editorName)
        case nil:
            break
        }
        editor = nil
    }
}

/// Claude sessions and terminals running on the selected Mac.
private struct RunningSection: View {
    @Environment(AppModel.self) private var model

    private var shells: [TerminalInfo] {
        model.terminals.filter { if case .claude = $0.kind { false } else { true } }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    var body: some View {
        if !model.claudeSessions.isEmpty || !shells.isEmpty {
            Section("Running") {
                ForEach(model.claudeSessions) { session in
                    Button {
                        model.openClaude(session.name)
                    } label: {
                        LabeledContent {
                            ClaudeStateDot(state: session.state)
                        } label: {
                            RowLabel(title: URL(fileURLWithPath: session.project).lastPathComponent,
                                     systemImage: "sparkles")
                                .foregroundStyle(.primary)
                        }
                    }
                }
                ForEach(shells.prefix(8)) { info in
                    Button {
                        model.showTerminal(info.id)
                    } label: {
                        RowLabel(title: info.title, systemImage: info.kind.systemImage)
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
    }
}

/// The selected Mac's projects, in your groups, then the rest.
private struct ProjectsSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("otherProjectsCollapsed") private var otherCollapsed = false
    let startEditing: (GroupEditor) -> Void

    private var ungrouped: [Project] {
        let grouped = Set(model.projectGroups.flatMap(\.projects))
        return model.projects.filter { !grouped.contains($0.path) }
    }

    var body: some View {
        if model.projects.isEmpty {
            Section {
                LabeledContent("Scanning your Mac…") { ProgressView() }
            }
        }
        ForEach(model.projectGroups) { group in
            let projects = group.projects.compactMap { path in model.projects.first { $0.path == path } }
            Section {
                DisclosureGroup(isExpanded: Binding(
                    get: { !group.isCollapsed },
                    set: { if $0 == group.isCollapsed { model.toggleGroup(group.id) } }
                )) {
                    if projects.isEmpty {
                        Text("Empty. Long-press a project and choose Move to Group.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    rows(projects)
                } label: {
                    LabeledContent(group.name) { Text("\(projects.count)") }
                        .contextMenu {
                            renameButton(group)
                            deleteButton(group)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            deleteButton(group)
                            renameButton(group)
                        }
                }
            }
        }
        if !ungrouped.isEmpty {
            Section {
                DisclosureGroup(isExpanded: Binding(get: { !otherCollapsed }, set: { otherCollapsed = !$0 })) {
                    rows(Array(ungrouped.prefix(120)))
                } label: {
                    LabeledContent(model.projectGroups.isEmpty ? "All projects" : "Other projects") {
                        Text("\(ungrouped.count)")
                    }
                }
            }
        }
    }

    private func rows(_ projects: [Project]) -> some View {
        ForEach(projects) { project in
            ProjectRow(project: project) { startEditing(.new(project: project.path)) }
        }
    }

    private func renameButton(_ group: ProjectGroup) -> some View {
        Button("Rename", systemImage: "pencil") { startEditing(.rename(group.id)) }
    }

    private func deleteButton(_ group: ProjectGroup) -> some View {
        Button("Delete Group", systemImage: "trash", role: .destructive) { model.deleteGroup(group.id) }
    }
}

private struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    let project: Project
    /// "New Group…" from the row's menu.
    var onNewGroup: () -> Void = {}

    private var claude: ClaudeSession? { model.claudeSessions.first { $0.project == project.path } }
    private var terminalCount: Int {
        model.terminals.filter { info in
            if case .claude = info.kind { return false }
            return info.cwd == project.path || info.cwd.hasPrefix(project.path + "/")
        }.count
    }

    var body: some View {
        NavigationLink(value: Route.project(project.path)) {
            LabeledContent {
                HStack {
                    if let claude {
                        Image(systemName: "sparkles")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                        ClaudeStateDot(state: claude.state)
                    }
                    if terminalCount > 0 {
                        Label("\(terminalCount)", systemImage: "terminal")
                    }
                    if let date = project.lastModified {
                        Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    }
                }
                .font(.caption)
                .fixedSize()
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(project.name)
                        Text(project.path.abbreviatingHome(model.hello?.home))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let branch = project.branch {
                            Label(branch, systemImage: "arrow.triangle.branch")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "folder")
                        .foregroundStyle(.tint)
                }
            }
        }
        .contextMenu {
            let current = model.group(of: project.path)
            Menu("Move to Group", systemImage: "folder") {
                ForEach(model.projectGroups) { group in
                    Button {
                        model.move(project: project.path, to: group.id)
                    } label: {
                        if group.id == current?.id { Label(group.name, systemImage: "checkmark") } else { Text(group.name) }
                    }
                }
                Divider()
                Button("New Group…", systemImage: "folder.badge.plus", action: onNewGroup)
            }
            if current != nil {
                Button("Remove from \(current?.name ?? "Group")", systemImage: "folder.badge.minus") {
                    model.move(project: project.path, to: nil)
                }
            }
        }
    }
}

// MARK: - Mac

/// One Mac: live stats first, then the main actions, then everything else.
struct MacDashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false

    var body: some View {
        List {
            MacStatusSection()

            MacMetricsSection()

            MacActionsSection()

            Section("Sound and power") { SoundPowerCard() }

            OpenWindowsSection()

            MacToolsSection()

            if !model.claudeSessions.isEmpty {
                MacClaudeSection()
            }

            MacTerminalsSection()
        }
        .refreshable { await model.refreshAll() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Mac Settings", systemImage: "slider.horizontal.3") { showSettings = true }
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                MacSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } }
                    }
            }
        }
        .task {
            await model.refreshTerminals()
            while !Task.isCancelled {
                await model.refreshStatus()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

/// Whether this Mac is reachable, and what it's running. The title above already names it.
private struct MacStatusSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            LabeledContent("Connection") {
                HStack {
                    StatusDot(tone: model.connectionTone, pulsing: model.state == .connecting)
                    Text(model.connectionText)
                }
            }
            if let ip = model.status?.tailscaleIP {
                LabeledContent("Tailscale", value: ip)
            }
            if let status = model.status {
                LabeledContent("System", value: status.osVersion.replacingOccurrences(of: "Version ", with: "macOS "))
                LabeledContent("Uptime", value: status.uptime.durationString)
            }
        }
    }
}

private struct MacActionsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Actions") {
            NavigationLink(value: Route.screen) {
                RowLabel(title: "Screen", subtitle: "See and control", systemImage: "display")
            }
            Button {
                Task { await model.newShell(cwd: nil) }
            } label: {
                RowLabel(title: "Terminal", subtitle: "New shell", systemImage: "terminal")
            }
            KeepAwakeRow()
            Button {
                Task { await model.macAction(.sleepDisplay) }
            } label: {
                RowLabel(title: "Sleep display", subtitle: "Screen off", systemImage: "moon")
            }
        }
    }
}

struct KeepAwakeRow: View {
    @Environment(AppModel.self) private var model
    /// Holds the switch where you put it until the Mac answers.
    @State private var pending: Bool?

    var body: some View {
        Toggle(isOn: Binding(
            get: { pending ?? (model.status?.keepAwake == true) },
            set: { isOn in
                pending = isOn
                Task {
                    await model.macAction(isOn ? .keepAwakeOn : .keepAwakeOff)
                    pending = nil
                }
            }
        )) {
            RowLabel(title: "Keep awake", subtitle: "Stop the Mac from sleeping", systemImage: "cup.and.saucer")
        }
    }
}

private struct MacToolsSection: View {
    var body: some View {
        Section("Tools") {
            row(.apps, "Apps", "Open, switch, quit", "square.grid.3x3")
            row(.processes, "Processes", "What's using the CPU", "cpu")
            row(.ports, "Dev Servers", "Preview on this phone", "globe")
            row(.transfer, "Clipboard & Files", "Send and receive", "arrow.up.arrow.down.square")
            row(.shortcuts, "Shortcuts", "Run Mac shortcuts", "square.2.layers.3d")
        }
    }

    private func row(_ route: Route, _ title: String, _ subtitle: String, _ icon: String) -> some View {
        NavigationLink(value: route) {
            RowLabel(title: title, subtitle: subtitle, systemImage: icon)
        }
    }
}

private struct MacClaudeSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Claude") {
            ForEach(model.claudeSessions) { session in
                Button {
                    model.openClaude(session.name)
                } label: {
                    ClaudeSessionLabel(session: session,
                                       pending: model.approvals.filter { $0.session == session.name }.count,
                                       home: model.hello?.home)
                }
                .contextMenu { endButton(session) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { endButton(session) }
            }
        }
    }

    private func endButton(_ session: ClaudeSession) -> some View {
        Button("End Session", systemImage: "stop.fill", role: .destructive) {
            Task { await model.killTerminal(session.name) }
        }
    }
}

private struct MacTerminalsSection: View {
    @Environment(AppModel.self) private var model

    private var shells: [TerminalInfo] {
        model.terminals.filter { if case .claude = $0.kind { false } else { true } }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    var body: some View {
        Section("Terminals") {
            if shells.isEmpty && model.herdrSessions.isEmpty {
                ContentUnavailableView("No Terminals Open", systemImage: "terminal",
                                       description: Text("They keep running on the Mac when you leave."))
            }
            ForEach(shells) { info in
                Button {
                    model.showTerminal(info.id)
                } label: {
                    LabeledContent {
                        Text(info.lastActivity, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    } label: {
                        TerminalLabel(info: info, home: model.hello?.home)
                    }
                }
                .contextMenu { closeButton(info) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { closeButton(info) }
            }
            let unopened = model.herdrSessions.filter { session in
                !shells.contains { $0.kind == .herdr(session: session.name) }
            }
            ForEach(unopened) { session in
                Button {
                    Task { await model.openHerdr(session.name) }
                } label: {
                    LabeledContent {
                        Text(session.running ? "Running" : "Stopped")
                            .foregroundStyle(session.running ? Theme.success : Color.secondary)
                    } label: {
                        RowLabel(title: "herdr: \(session.name)", systemImage: "square.split.2x2")
                            .foregroundStyle(.primary)
                    }
                }
            }
            Button("New Terminal", systemImage: "plus") { Task { await model.newShell(cwd: nil) } }
        }
    }

    private func closeButton(_ info: TerminalInfo) -> some View {
        Button("Close", systemImage: "xmark", role: .destructive) {
            Task { await model.killTerminal(info.id) }
        }
    }
}

private struct MetricRow: View {
    let title: String
    let value: String
    let detail: String
    let fraction: Double
    /// Pass one for a meter where high isn't bad, such as a battery. Otherwise it warns when nearly full.
    var tint: Color?

    var body: some View {
        VStack {
            LabeledContent {
                Text(value).monospacedDigit()
            } label: {
                Text(title)
                Text(detail)
            }
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(tint ?? (fraction > 0.9 ? Theme.warning : nil))
        }
        .accessibilityElement(children: .combine)
    }
}

extension MacStatus {
    /// Real CPU use when the agent reports it, else load average per core.
    var cpuFraction: Double { cpuUsage ?? min((load.first ?? 0) / Double(max(cpuCount, 1)), 1) }
    var memoryFraction: Double { Double(memoryUsed) / Double(max(memoryTotal, 1)) }
}

/// Windows open on the Mac. Tap one to stream just that window, fitted to the phone.
/// This is a `Section`, so it belongs directly inside a `List`.
struct OpenWindowsSection: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        Section("Open windows") {
            if let error {
                ContentUnavailableView("Can't Load Windows", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if model.windows.isEmpty {
                if loaded {
                    ContentUnavailableView("No Windows Open", systemImage: "macwindow",
                                           description: Text("No windows open on the Mac's screen."))
                } else {
                    LabeledContent("Looking for windows…") { ProgressView() }
                }
            } else {
                ForEach(model.windows) { window in
                    NavigationLink(value: Route.window(window.id)) {
                        WindowRow(window: window, icon: window.bundleID.flatMap { model.windowIcons[$0] })
                    }
                }
            }
            // On this row because it's always here. Rows come and go, and each would load again.
            Button("Refresh Windows", systemImage: "arrow.clockwise") { Task { await load() } }
                .task { await load() }
        }
    }

    private func load() async {
        do {
            try await model.refreshWindows()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

private struct WindowRow: View {
    let window: MacWindow
    let icon: Data?
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var previewHeight: CGFloat = 44

    var body: some View {
        LabeledContent {
            if let data = window.thumbnail, let preview = UIImage(data: data) {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .frame(height: previewHeight)
                    .accessibilityHidden(true)
            }
        } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(window.app)
                    if let title = window.title {
                        Text(title)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                if let icon, let image = UIImage(data: icon) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconSize, height: iconSize)
                } else {
                    Image(systemName: "macwindow")
                        .foregroundStyle(.tint)
                }
            }
        }
    }
}

// MARK: - Project

/// One project: start Claude or a terminal in it, see what's running, review changes.
struct ProjectView: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var git: GitStatus?

    private var project: Project {
        model.projects.first { $0.path == path }
            ?? Project(path: path, name: URL(fileURLWithPath: path).lastPathComponent, branch: nil, lastModified: nil)
    }

    private var sessions: [ClaudeSession] { model.claudeSessions.filter { $0.project == path } }
    private var shells: [TerminalInfo] {
        model.terminals.filter { info in
            if case .claude = info.kind { return false }
            return info.cwd == path || info.cwd.hasPrefix(path + "/")
        }
    }

    var body: some View {
        List {
            Section {
                if let branch = git?.branch ?? project.branch {
                    LabeledContent("Branch", value: branch)
                }
                LabeledContent("Location", value: path.abbreviatingHome(model.hello?.home))
            }

            Section {
                Button("New Claude session", systemImage: "sparkles") {
                    Task { await model.startClaude(in: path) }
                }
                Button("New terminal here", systemImage: "terminal") {
                    Task { await model.newShell(cwd: path) }
                }
            }

            if !sessions.isEmpty || !shells.isEmpty {
                Section("Running here") {
                    ForEach(sessions) { session in
                        Button {
                            model.openClaude(session.name)
                        } label: {
                            ClaudeSessionLabel(session: session,
                                               pending: model.approvals.filter { $0.session == session.name }.count,
                                               home: model.hello?.home)
                        }
                    }
                    ForEach(shells) { info in
                        Button {
                            model.showTerminal(info.id)
                        } label: {
                            TerminalLabel(info: info, home: model.hello?.home)
                        }
                    }
                }
            }

            Section("Repository") {
                repoRow(.changes, systemImage: "plusminus", detail: changesText)
                repoRow(.files, systemImage: "folder", detail: "Browse and edit")
                repoRow(.history, systemImage: "clock.arrow.circlepath", detail: nil)
                repoRow(.branches, systemImage: "arrow.triangle.branch", detail: aheadBehindText)
            }

            ProjectCommandsSection(path: path)
        }
        .refreshable { await load() }
        .navigationTitle(project.name)
        .task { await load() }
    }

    private var changesText: String {
        guard let git else { return "Uncommitted work" }
        return git.files.isEmpty ? "Clean" : "\(git.files.count) changed"
    }

    private var aheadBehindText: String? {
        guard let git, git.ahead + git.behind > 0 else { return nil }
        return [git.ahead > 0 ? "↑\(git.ahead)" : nil, git.behind > 0 ? "↓\(git.behind)" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    private func repoRow(_ section: RepoSection, systemImage: String, detail: String?) -> some View {
        NavigationLink(value: Route.repository(path, section)) {
            LabeledContent {
                if let detail { Text(detail) }
            } label: {
                Label(section.rawValue, systemImage: systemImage)
            }
        }
    }

    private func load() async {
        model.currentProjectPath = path
        if case .gitStatus(let status)? = await model.quietly(.gitStatus(repo: path)) { git = status }
    }
}
