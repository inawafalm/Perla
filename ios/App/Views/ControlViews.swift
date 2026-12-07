import Charts
import PerlaKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Control of the Mac itself: apps, processes, dev servers, clipboard and
// files, Shortcuts, sound and power.
//
// The Mac page pieces (SoundPowerCard, MacMetricsSection) are bare List rows,
// so they work inside a Section or directly in a List. ProjectCommandsSection makes its own
// Sections. List rows load lazily and a modifier on a group of rows applies to every row, so
// sheets, dialogs and tasks here sit on the single row they belong to.

// MARK: - Mac page pieces

/// A row's title with a line of explanation under it.
private struct RowTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading) {
            Text(title)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Volume, media keys, lock and power, right on the Mac page.
struct SoundPowerCard: View {
    @Environment(AppModel.self) private var model
    @State private var volume: Double = 50
    @State private var editingVolume = false
    @State private var confirm: MacAction?
    @ScaledMetric(relativeTo: .body) private var levelWidth: CGFloat = 28

    var body: some View {
        HStack {
            Button {
                Task { await model.macAction(model.status?.muted == true ? .unmute : .mute) }
            } label: {
                Image(systemName: model.status?.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(model.status?.muted == true ? "Unmute" : "Mute")
            Slider(value: $volume, in: 0...100) { editing in
                editingVolume = editing
                if !editing { Task { await model.setVolume(Int(volume)) } }
            }
            .accessibilityLabel("Volume")
            // A steady width, so the slider doesn't move as the number changes.
            Text("\(Int(volume))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: levelWidth, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .onAppear { syncVolume() }
        .onChange(of: model.status?.volume) { syncVolume() }
        // Three controls sharing one row, so each needs its own tap area.
        HStack {
            mediaButton("backward.fill", "Previous", .previousTrack)
            mediaButton("playpause.fill", "Play or pause", .playPause)
            mediaButton("forward.fill", "Next", .nextTrack)
        }
        powerButton("lock.fill", "Lock", .lock)
        powerButton("moon.zzz.fill", "Sleep", .sleep)
        powerButton("arrow.clockwise", "Restart", .restart)
        powerButton("power", "Shut Down", .shutDown)
    }

    private func syncVolume() {
        if !editingVolume, let level = model.status?.volume { volume = Double(level) }
    }

    private func mediaButton(_ icon: String, _ label: String, _ action: MacAction) -> some View {
        Button {
            Task { await model.macAction(action) }
        } label: {
            Image(systemName: icon)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func powerButton(_ icon: String, _ label: String, _ action: MacAction) -> some View {
        if action == .restart || action == .shutDown {
            Button(label, systemImage: icon, role: .destructive) { confirm = action }
                .confirmationDialog(action == .restart ? "Restart \(model.displayName)?" : "Shut down \(model.displayName)?",
                                    isPresented: Binding(get: { confirm == action }, set: { if !$0 { confirm = nil } }),
                                    titleVisibility: .visible) {
                    Button(label, role: .destructive) { Task { await model.macAction(action) } }
                } message: {
                    Text("Unsaved work in open apps may be lost, and the agent goes offline until you log back in.")
                }
        } else {
            Button(label, systemImage: icon) { Task { await model.macAction(action) } }
        }
    }
}

// MARK: - Apps

struct AppsView: View {
    @Environment(AppModel.self) private var model
    @State private var running: [RunningApp] = []
    @State private var installed: [InstalledApp] = []
    @State private var search = ""

    private var matches: [InstalledApp] {
        search.isEmpty ? [] : installed.filter { $0.name.localizedCaseInsensitiveContains(search) }.prefix(30).map { $0 }
    }

    var body: some View {
        List {
            if !matches.isEmpty {
                Section("Open on the Mac") {
                    ForEach(matches) { app in
                        Button {
                            Task {
                                await model.perform(.appLaunch(path: app.path))
                                await load()
                            }
                        } label: {
                            Label(app.name, systemImage: "arrow.up.forward.app")
                        }
                    }
                }
            }
            Section {
                ForEach(running) { app in
                    Button {
                        act(.activate, app)
                    } label: {
                        LabeledContent {
                            if app.isActive {
                                Text("In front")
                            } else if app.isHidden {
                                Text("Hidden")
                            }
                        } label: {
                            Label {
                                Text(app.name)
                            } icon: {
                                AppIcon(data: app.icon)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button("Quit", systemImage: "xmark") { act(.quit, app) }.tint(Theme.danger)
                    }
                    .contextMenu {
                        Button("Bring to Front", systemImage: "macwindow") { act(.activate, app) }
                        Button("Hide", systemImage: "eye.slash") { act(.hide, app) }
                        Divider()
                        Button("Quit", systemImage: "xmark.circle") { act(.quit, app) }
                        Button("Force Quit", systemImage: "exclamationmark.octagon", role: .destructive) {
                            act(.forceQuit, app)
                        }
                    }
                }
            } header: {
                Text("Running")
            } footer: {
                Text("Tap an app to bring it to the front. Touch and hold for Hide, Quit and Force Quit.")
            }
        }
        .searchable(text: $search, prompt: "Open an app on the Mac")
        .refreshable { await load() }
        .navigationTitle("Apps")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
            if case .installedApps(let list)? = await model.quietly(.installedApps) { installed = list }
        }
    }

    private func act(_ action: AppAction, _ app: RunningApp) {
        Task {
            await model.perform(.appAction(pid: app.pid, action: action))
            try? await Task.sleep(for: .milliseconds(400))
            await load()
        }
    }

    private func load() async {
        if case .apps(let list)? = await model.quietly(.apps) { running = list }
    }
}

struct AppIcon: View {
    let data: Data?
    var size: CGFloat = 32

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable()
            } else {
                Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Processes

struct ProcessesView: View {
    @Environment(AppModel.self) private var model
    @State private var processes: [ProcessItem] = []
    @State private var sortByMemory = false

    private var sorted: [ProcessItem] {
        sortByMemory ? processes.sorted { $0.memory > $1.memory } : processes
    }

    var body: some View {
        List {
            if let status = model.status {
                Section {
                    status.cpuMetric
                    status.memoryMetric
                    status.diskMetric
                    if let battery = status.batteryMetric { battery }
                }
            }
            Section {
                Picker("Sort by", selection: $sortByMemory) {
                    Text("CPU").tag(false)
                    Text("Memory").tag(true)
                }
                ForEach(sorted) { process in
                    LabeledContent {
                        VStack(alignment: .trailing) {
                            Text(String(format: "%.1f%%", process.cpu))
                                .monospacedDigit()
                                .foregroundStyle(process.cpu > 80 ? Theme.warning : Color.primary)
                            Text(Int64(process.memory).byteString)
                                .font(.footnote)
                        }
                    } label: {
                        Text(process.name)
                        Text("PID \(process.pid)")
                    }
                    .swipeActions {
                        Button("Force", systemImage: "bolt.fill") { kill(process, force: true) }.tint(Theme.danger)
                        Button("End", systemImage: "xmark") { kill(process, force: false) }.tint(.gray)
                    }
                    .contextMenu {
                        Button("End Process", systemImage: "xmark") { kill(process, force: false) }
                        Button("Force End", systemImage: "bolt.fill", role: .destructive) { kill(process, force: true) }
                    }
                }
            } footer: {
                Text("Swipe a process to end it. Only your own processes are listed.")
            }
        }
        .navigationTitle("Processes")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func kill(_ process: ProcessItem, force: Bool) {
        Task {
            await model.perform(.processKill(pid: process.pid, force: force))
            processes.removeAll { $0.pid == process.pid }
        }
    }

    private func load() async {
        async let status: Void = model.refreshStatus()
        if case .processes(let list)? = await model.quietly(.processes) { processes = list }
        await status
    }
}

// MARK: - Dev servers

struct PortsView: View {
    @Environment(AppModel.self) private var model
    @State private var servers: [DevServer]?
    /// The server you asked to stop, while the app checks you meant it.
    @State private var stopping: DevServer?
    @State private var custom = ""
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                if let servers, servers.isEmpty {
                    ContentUnavailableView("Nothing Is Listening", systemImage: "globe",
                                           description: Text("Start a dev server (npm run dev, rails s…) and pull to refresh."))
                }
                ForEach(servers ?? []) { server in
                    HStack {
                        Button {
                            open(server.port, localOnly: server.listener.localOnly)
                        } label: {
                            Label {
                                RowTitle(title: server.process, subtitle: subtitle(for: server))
                            } icon: {
                                Image(systemName: "safari").foregroundStyle(.tint)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .accessibilityHint("Opens in your browser")
                        Text(verbatim: ":\(server.port)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Stop \(server.process) on port \(server.port)", systemImage: "stop.circle.fill") { stopping = server }
                            .labelStyle(.iconOnly)
                            .font(.title3)
                            .tint(Theme.danger)
                    }
                    // Two buttons in one row: each takes its own taps.
                    .buttonStyle(.borderless)
                    .swipeActions {
                        Button("Stop", systemImage: "stop.fill") { stop(server, force: false) }.tint(Theme.danger)
                    }
                    .contextMenu {
                        Button("Open in Browser", systemImage: "safari") { open(server.port, localOnly: server.listener.localOnly) }
                        Button("Preview in Perla", systemImage: "rectangle.portrait.on.rectangle.portrait") {
                            open(server.port, localOnly: server.listener.localOnly, here: true)
                        }
                        Button("Stop \(server.process)", systemImage: "stop.fill") { stop(server, force: false) }
                        Button("Force Stop", systemImage: "bolt.fill", role: .destructive) { stop(server, force: true) }
                    }
                }
            } header: {
                Text("Listening on \(model.displayName)")
            } footer: {
                Text("Tap one to open it in your browser, at your Mac's address. The red button stops it.")
            }
            Section("Other port") {
                HStack {
                    TextField("5173", text: $custom).keyboardType(.numberPad)
                    Button("Open") { if let port = Int(custom) { open(port) } }
                        .buttonStyle(.borderless)
                        .disabled(Int(custom) == nil)
                }
            }
        }
        .navigationTitle("Dev Servers")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog("Stop this server?", item: $stopping, titleVisibility: .visible) { server in
            Button("Stop \(server.process)", role: .destructive) { stop(server, force: false) }
            Button("Force Stop", role: .destructive) { stop(server, force: true) }
        } message: { server in
            Text("\(server.spoken) on \(model.displayName). Force Stop is for one that won't stop when asked.")
        }
    }

    /// "perla-web · localhost only": the folder says which project a `node` is.
    private func subtitle(for server: DevServer) -> String {
        let reach = server.listener.localOnly ? "Localhost only, forwarded for you" : "Reachable over Tailscale"
        return server.place.map { "\($0) · \(reach)" } ?? reach
    }

    private func load() async {
        do {
            servers = try await model.devServers()
        } catch {
            model.show(error)
        }
    }

    /// Ends the server's process on the Mac (e.g. a stuck `npm run dev`).
    private func stop(_ server: DevServer, force: Bool) {
        Task {
            guard await model.perform(.processKill(pid: server.listener.pid, force: force)) != nil else { return }
            servers?.removeAll { $0.listener.pid == server.listener.pid }
            model.show("Stopped \(server.process) on :\(server.port).")
            try? await Task.sleep(for: .seconds(1))
            await load()
        }
    }

    /// In the browser, or with `here` in Perla's own.
    private func open(_ port: Int, localOnly: Bool = false, here: Bool = false) {
        Task {
            do {
                let address = try await model.address(ofPort: port, localOnly: localOnly)
                if here { model.path.append(.web(address.absoluteString)) } else { openURL(address) }
            } catch {
                model.show(error)
            }
        }
    }
}

struct WebPreviewView: View {
    let url: String
    @State private var page = WebPage()

    var body: some View {
        WebView(page)
            .webViewBackForwardNavigationGestures(.enabled)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(page.title.isEmpty ? "Preview" : page.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Back", systemImage: "chevron.left") {
                        if let item = page.backForwardList.backList.last { page.load(item) }
                    }
                    .disabled(page.backForwardList.backList.isEmpty)
                    Button("Forward", systemImage: "chevron.right") {
                        if let item = page.backForwardList.forwardList.first { page.load(item) }
                    }
                    .disabled(page.backForwardList.forwardList.isEmpty)
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItemGroup(placement: .bottomBar) {
                    if page.isLoading { ProgressView().accessibilityLabel("Loading") }
                    Button("Reload", systemImage: "arrow.clockwise") { page.reload() }
                }
            }
            .onAppear {
                page.isInspectable = true
                if page.url == nil, let target = URL(string: url) {
                    page.load(URLRequest(url: target))
                }
            }
    }
}

// MARK: - Clipboard & files

struct TransferView: View {
    @Environment(AppModel.self) private var model
    @State private var macClipboard: Clipboard?
    @State private var photos: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var sent: [String] = []
    @State private var busy = false

    var body: some View {
        List {
            Section {
                Button("Get Mac Clipboard", systemImage: "arrow.down.doc") { Task { await getClipboard() } }
                if let clip = macClipboard {
                    if let data = clip.image, let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 200)
                    }
                    if let text = clip.text {
                        Text(text)
                            .font(.callout.monospaced())
                            .lineLimit(8)
                            .textSelection(.enabled)
                    }
                    if clip.text == nil && clip.image == nil {
                        Text("The Mac clipboard is empty.")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Copy to iPhone", systemImage: "doc.on.doc") {
                            if let data = clip.image, let image = UIImage(data: data) {
                                UIPasteboard.general.image = image
                            } else {
                                UIPasteboard.general.string = clip.text
                            }
                            model.show("Copied to your iPhone.")
                        }
                    }
                }
                Button("Send iPhone Clipboard to Mac", systemImage: "arrow.up.doc") { Task { await sendClipboard() } }
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Copy on one, paste on the other. Text and images.")
            }

            Section {
                PhotosPicker(selection: $photos, maxSelectionCount: 20, matching: .any(of: [.images, .videos, .screenshots])) {
                    Label("Send Photos to Mac", systemImage: "photo.on.rectangle")
                }
                Button("Send Files to Mac", systemImage: "folder") { importing = true }
                if busy {
                    LabeledContent("Sending") { ProgressView() }
                }
                ForEach(sent, id: \.self) { path in
                    Label {
                        Text(path.abbreviatingHome(model.hello?.home))
                            .font(.footnote)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    }
                }
            } header: {
                Text("To the Mac")
            } footer: {
                Text("Saved to the Mac's Desktop. To get a file from the Mac, long-press it in a project's Files.")
            }
        }
        .navigationTitle("Clipboard & Files")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            Task {
                busy = true
                defer { busy = false; photos = [] }
                for (index, item) in items.enumerated() {
                    guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    await upload(name: "iPhone \(Date.now.formatted(.iso8601.year().month().day()))-\(index + 1).\(ext)", data: data)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task {
                busy = true
                defer { busy = false }
                for url in urls {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard let data = try? Data(contentsOf: url) else { continue }
                    await upload(name: url.lastPathComponent, data: data)
                }
            }
        }
    }

    private func upload(name: String, data: Data) async {
        guard data.count < 25_000_000 else { return model.show("\(name) is over 25 MB.") }
        if case .text(let path)? = await model.perform(.fileUpload(name: name, data: data, folder: nil), timeout: 120) {
            sent.insert(path, at: 0)
        }
    }

    private func getClipboard() async {
        if case .clipboard(let clip)? = await model.perform(.clipboardGet) { macClipboard = clip }
    }

    private func sendClipboard() async {
        let board = UIPasteboard.general
        let clip = Clipboard(text: board.hasStrings ? board.string : nil,
                             image: board.hasImages ? board.image?.pngData() : nil)
        guard clip.text != nil || clip.image != nil else { return model.show("Your iPhone clipboard is empty.") }
        if await model.perform(.clipboardSet(clip)) != nil { model.show("Sent. Paste on the Mac with ⌘V.") }
    }
}

// MARK: - Shortcuts

struct ShortcutsView: View {
    @Environment(AppModel.self) private var model
    @State private var shortcuts: [String]?
    @State private var running: String?
    @State private var search = ""

    private var filtered: [String] {
        let all = shortcuts ?? []
        return search.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            ForEach(filtered, id: \.self) { name in
                Button {
                    Task {
                        running = name
                        if case .text(let output)? = await model.perform(.shortcutRun(name: name), timeout: 300) {
                            model.show(output.count > 140 ? String(output.prefix(140)) + "…" : output)
                        }
                        running = nil
                    }
                } label: {
                    LabeledContent {
                        if running == name {
                            ProgressView()
                        } else {
                            Image(systemName: "play.fill").foregroundStyle(.tint)
                        }
                    } label: {
                        Label(name, systemImage: "square.2.layers.3d")
                    }
                }
                .foregroundStyle(.primary)
                .disabled(running != nil)
            }
        }
        .overlay {
            if let shortcuts, shortcuts.isEmpty {
                ContentUnavailableView("No Shortcuts", systemImage: "square.2.layers.3d",
                                       description: Text("No shortcuts on this Mac yet. Make some in the Shortcuts app."))
            } else if !search.isEmpty, filtered.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search)
        .navigationTitle("Shortcuts")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        if case .shortcuts(let list)? = await model.perform(.shortcuts) { shortcuts = list }
    }
}

// MARK: - Project commands and Xcode

/// Your saved commands for a project, plus Xcode build and test when it has a project.
struct ProjectCommandsSection: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var xcode: XcodeInfo?
    @State private var scheme = ""
    @State private var editing: ProjectCommand?
    @State private var isNew = false

    private var commands: [ProjectCommand] { model.projectCommands[path] ?? [] }

    var body: some View {
        if let xcode, !xcode.schemes.isEmpty {
            Section("Xcode") {
                Picker(selection: $scheme) {
                    ForEach(xcode.schemes, id: \.self) { Text($0).tag($0) }
                } label: {
                    Label(URL(fileURLWithPath: xcode.container).lastPathComponent, systemImage: "hammer")
                }
                xcodeButton("Build", "hammer", action: "build")
                xcodeButton("Test", "checkmark.diamond", action: "test")
                xcodeButton("Clean", "trash", action: "clean")
            }
        }
        Section {
            ForEach(commands) { command in
                Button {
                    Task { await model.run(command.command, in: path, title: command.name, notify: command.notify) }
                } label: {
                    LabeledContent {
                        Image(systemName: "play.fill")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    } label: {
                        Text(command.name)
                        Text(command.command).monospaced()
                    }
                    .contentShape(.rect)
                }
                .foregroundStyle(.primary)
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) { delete(command) }
                    Button("Edit", systemImage: "pencil") { edit(command) }
                }
                .contextMenu {
                    Button("Edit", systemImage: "pencil") { edit(command) }
                    Button("Delete", systemImage: "trash", role: .destructive) { delete(command) }
                }
                .sheet(item: editorBinding { $0.id == command.id }) { editor($0) }
            }
            // The one row that's always here, so it's what loads the Xcode details.
            Button("Add Command", systemImage: "plus") {
                isNew = true
                editing = ProjectCommand(name: "", command: "")
            }
            .sheet(item: editorBinding { _ in isNew }) { editor($0) }
            .task(id: path) {
                if case .xcodeInfo(let info)? = await model.quietly(.xcodeInfo(project: path)) {
                    xcode = info
                    // This runs again when the row scrolls back, so keep the chosen scheme.
                    if info?.schemes.contains(scheme) != true { scheme = info?.schemes.first ?? "" }
                }
            }
        } header: {
            Text("Commands")
        } footer: {
            if commands.isEmpty && (xcode?.schemes.isEmpty ?? true) {
                Text("Save commands you run often (npm test, make deploy…) and run them with one tap. You'll get a notification when they finish.")
            }
        }
    }

    private func edit(_ command: ProjectCommand) {
        isNew = false
        editing = command
    }

    private func delete(_ command: ProjectCommand) {
        model.projectCommands[path]?.removeAll { $0.id == command.id }
    }

    /// `editing`, but only for the row whose sheet it is.
    private func editorBinding(where matches: @escaping (ProjectCommand) -> Bool) -> Binding<ProjectCommand?> {
        Binding(get: { editing.flatMap { matches($0) ? $0 : nil } }, set: { editing = $0 })
    }

    private func editor(_ command: ProjectCommand) -> some View {
        CommandEditor(command: command, isNew: isNew) { saved in
            var list = commands
            if let i = list.firstIndex(where: { $0.id == saved.id }) { list[i] = saved } else { list.append(saved) }
            model.projectCommands[path] = list
        }
    }

    private func xcodeButton(_ title: String, _ icon: String, action: String) -> some View {
        Button(title, systemImage: icon) {
            guard let xcode else { return }
            let flag = xcode.isWorkspace ? "-workspace" : "-project"
            let destination = action == "test" ? "-destination 'platform=iOS Simulator,name=iPhone 17 Pro'"
                : "-destination 'generic/platform=iOS Simulator'"
            let command = "xcodebuild \(flag) '\(xcode.container)' -scheme '\(scheme)' \(destination) \(action) 2>&1 | tail -n 40"
            Task { await model.run(command, in: path, title: "\(title) \(scheme)", notify: true) }
        }
        .disabled(scheme.isEmpty)
    }
}

private struct CommandEditor: View {
    @State var command: ProjectCommand
    let isNew: Bool
    let onSave: (ProjectCommand) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (Run tests)", text: $command.name)
                TextField("Command (npm test)", text: $command.command, axis: .vertical)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Notify when it finishes", isOn: $command.notify)
            }
            .navigationTitle(isNew ? "New Command" : "Edit Command")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if command.name.trimmingCharacters(in: .whitespaces).isEmpty { command.name = command.command }
                        onSave(command)
                        dismiss()
                    }
                    .disabled(command.command.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A downloaded file waiting to be shared.
struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet (Save to Files, AirDrop, Photos…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}


// MARK: - Metrics with detail

/// One metric as a list row: its value, and a meter when it has one.
private struct MetricRow: View {
    let title: String
    let value: String
    var detail: String?
    /// nil hides the meter (e.g. network speed).
    var fraction: Double?
    /// When the meter should warn. By default, when it's nearly full.
    var warns: Bool?

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent {
                Text(value).monospacedDigit()
            } label: {
                Text(title)
                if let detail { Text(detail) }
            }
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .tint(warns ?? (fraction > 0.9) ? Theme.warning : Theme.accent)
            }
        }
    }
}

private extension MacStatus {
    var cpuMetric: MetricRow {
        MetricRow(title: "CPU", value: "\(Int((cpuFraction * 100).rounded()))%",
                  detail: "\(cpuCount) cores · load \(String(format: "%.2f", load.first ?? 0))",
                  fraction: cpuFraction)
    }

    var memoryMetric: MetricRow {
        MetricRow(title: "Memory", value: "\(Int((memoryFraction * 100).rounded()))%",
                  detail: "\(Int64(memoryUsed).byteString) of \(Int64(memoryTotal).byteString)",
                  fraction: memoryFraction)
    }

    var diskMetric: MetricRow {
        MetricRow(title: "Disk", value: diskFree.byteString, detail: "free of \(diskTotal.byteString)",
                  fraction: 1 - Double(diskFree) / Double(max(diskTotal, 1)))
    }

    var batteryMetric: MetricRow? {
        battery.map {
            MetricRow(title: "Battery", value: "\($0)%", detail: charging == true ? "Charging" : "On battery",
                      fraction: Double($0) / 100, warns: $0 < 20)
        }
    }
}

private func rateText(_ bytesPerSecond: Double?) -> String {
    guard let bytesPerSecond else { return "—" }
    return "\(Int64(bytesPerSecond).byteString)/s"
}

/// The Mac page's metrics. Tap one for the detail behind it.
struct MacMetricsSection: View {
    @Environment(AppModel.self) private var model
    @State private var selected: Metric?
    @State private var details: MacDetails?

    enum Metric: String { case cpu, memory, disk, battery, network }

    var body: some View {
        if let status = model.status {
            button(.cpu, status.cpuMetric)
            button(.memory, status.memoryMetric)
            button(.disk, status.diskMetric)
            if let battery = status.batteryMetric {
                button(.battery, battery)
            }
            button(.network, MetricRow(title: "Network",
                                       value: "↓ \(rateText(details?.downloadRate))  ↑ \(rateText(details?.uploadRate))"))
                // The only row showing live details. An open detail sheet does this itself.
                .task(id: selected == nil) {
                    guard selected == nil else { return }
                    while !Task.isCancelled {
                        if case .macDetails(let next)? = await model.quietly(.macDetails) { details = next }
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
        }
    }

    private func button(_ metric: Metric, _ row: MetricRow) -> some View {
        Button {
            selected = metric
        } label: {
            row.contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .accessibilityHint("Shows more detail")
        .sheet(isPresented: Binding(get: { selected == metric }, set: { if !$0 { selected = nil } })) {
            MetricDetailView(metric: metric, details: $details)
        }
    }
}

/// The detail behind one metric. It keeps itself live while it's open.
private struct MetricDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let metric: MacMetricsSection.Metric
    @Binding var details: MacDetails?
    @State private var processes: [ProcessItem] = []

    private var title: String {
        switch metric {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .disk: "Disk"
        case .battery: "Battery"
        case .network: "Network"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let status = model.status { detail(status) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark", role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            while !Task.isCancelled {
                if case .macDetails(let next)? = await model.quietly(.macDetails) { details = next }
                if metric == .cpu || metric == .memory,
                   case .processes(let list)? = await model.quietly(.processes) { processes = list }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    @ViewBuilder
    private func detail(_ status: MacStatus) -> some View {
        switch metric {
        case .cpu:
            Section {
                row("Load (1, 5, 15 min)", status.load.map { String(format: "%.2f", $0) }.joined(separator: "  "))
                row("Cores", "\(status.cpuCount)")
                if let thermal = details?.thermal { row("Temperature", thermal == "nominal" ? "Normal" : thermal.capitalized) }
            }
            topProcesses(processes.prefix(5)) { String(format: "%.1f%%", $0.cpu) }
        case .memory:
            if let memory = details?.memory {
                Section {
                    MemoryBar(memory: memory)
                    row("Swap used", Int64(memory.swapUsed).byteString)
                }
            }
            topProcesses(processes.sorted { $0.memory > $1.memory }.prefix(5)) { Int64($0.memory).byteString }
        case .disk:
            Section {
                ForEach(details?.volumes ?? []) { volume in
                    VStack(alignment: .leading) {
                        LabeledContent {
                            Text("\(volume.free.byteString) free of \(volume.total.byteString)")
                        } label: {
                            Label(volume.name, systemImage: volume.path == "/" ? "internaldrive" : "externaldrive")
                        }
                        ProgressView(value: 1 - Double(volume.free) / Double(max(volume.total, 1)))
                    }
                }
            }
        case .battery:
            Section {
                if let battery = details?.battery {
                    if let health = battery.health { row("Health", "\(health)% of original capacity") }
                    if let cycles = battery.cycleCount { row("Charge cycles", "\(cycles)") }
                    if let minutes = battery.minutesRemaining {
                        row(status.charging == true ? "Until full" : "Time left", "\(minutes / 60)h \(minutes % 60)m")
                    }
                    if let watts = battery.adapterWatts { row("Charger", "\(watts) W") }
                } else {
                    Text("No battery details from this Mac.").foregroundStyle(.secondary)
                }
            }
        case .network:
            Section {
                row("Download", rateText(details?.downloadRate))
                row("Upload", rateText(details?.uploadRate))
                if let ip = status.tailscaleIP { row("Tailscale", ip) }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).monospacedDigit() }
    }

    @ViewBuilder
    private func topProcesses(_ list: ArraySlice<ProcessItem>, value: @escaping (ProcessItem) -> String) -> some View {
        if !list.isEmpty {
            Section("Top processes") {
                ForEach(Array(list)) { process in
                    row(process.name, value(process))
                }
                // This sheet has its own stack, so close it and go there on the Mac's.
                Button("All Processes") {
                    dismiss()
                    model.path.append(.processes)
                }
            }
        }
    }
}

/// Activity Monitor style breakdown: app, wired, compressed, cached, free.
private struct MemoryBar: View {
    let memory: MacDetails.Memory
    @ScaledMetric(relativeTo: .caption) private var chartHeight: CGFloat = 64

    /// Amber and red are kept for "needs you" and "failed", so none of these use them.
    private var parts: [(String, UInt64, Color)] {
        [("App", memory.app, Theme.accent), ("Wired", memory.wired, Theme.info),
         ("Compressed", memory.compressed, Color.secondary), ("Cached", memory.cached, Theme.info.opacity(0.45)),
         ("Free", memory.free, Color(.tertiarySystemFill))]
    }

    var body: some View {
        Chart(parts, id: \.0) { part in
            BarMark(x: .value("Size", Double(part.1)))
                .foregroundStyle(by: .value("Kind", part.0))
        }
        .chartForegroundStyleScale(domain: parts.map(\.0), range: parts.map(\.2))
        .chartXAxis(.hidden)
        .frame(height: chartHeight)
        ForEach(parts, id: \.0) { part in
            LabeledContent(part.0) { Text(Int64(part.1).byteString).monospacedDigit() }
        }
    }
}
