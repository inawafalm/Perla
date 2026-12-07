import PerlaKit
import SwiftUI

/// A project's repository: Changes, History, Branches and Files.
struct RepositoryView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let repo: String
    @State var section: RepoSection

    var body: some View {
        RepositoryContent(repo: repo, section: section)
            .safeAreaBar(edge: .top) {
                sectionPicker
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
            .navigationTitle(URL(fileURLWithPath: repo).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
    }

    /// Four segments don't have room for the largest text sizes, so there it's a menu.
    @ViewBuilder
    private var sectionPicker: some View {
        let picker = Picker("Section", selection: $section) {
            ForEach(RepoSection.allCases) { Text($0.rawValue).tag($0) }
        }
        if dynamicTypeSize.isAccessibilitySize {
            picker
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            picker.pickerStyle(.segmented)
        }
    }
}

/// A row that opens one of a Mac's screens. In a Mac's own stack it's a plain link; Modern's stacks
/// hold their own places, so there it asks `routeLink` to push the screen.
struct RouteLink<Label: View>: View {
    @Environment(\.routeLink) private var routeLink
    let route: Route
    @ViewBuilder let label: Label

    var body: some View {
        if let routeLink {
            Button { routeLink(route) } label: {
                HStack {
                    label
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }.contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: route) { label }
        }
    }
}

extension EnvironmentValues {
    /// Set where a Mac's screens open in a stack of Modern places instead of a stack of routes.
    @Entry var routeLink: ((Route) -> Void)? = nil
}

struct RepositoryContent: View {
    let repo: String
    let section: RepoSection

    var body: some View {
        switch section {
        case .changes: ChangesView(repo: repo)
        case .history: HistoryView(repo: repo)
        case .branches: BranchesView(repo: repo)
        case .files: DirectoryList(path: repo)
        }
    }
}

// MARK: - Changes

private struct ChangesView: View {
    @Environment(AppModel.self) private var model
    let repo: String

    @State private var status: GitStatus?
    /// The Mac couldn't read it, such as a folder that isn't a Git repository.
    @State private var unreadable: String?
    @State private var message = ""
    @State private var busy: String?
    @State private var output: String?
    @State private var discardTarget: GitFileChange?
    @FocusState private var messageFocused: Bool

    private var staged: [GitFileChange] { status?.files.filter(\.hasStagedChange) ?? [] }
    private var changed: [GitFileChange] { status?.files.filter { $0.hasUnstagedChange || $0.conflicted } ?? [] }
    private var untracked: [GitFileChange] { status?.files.filter(\.isUntracked) ?? [] }

    var body: some View {
        List {
            if let status {
                BranchSection(status: status, busy: busy, pull: pull, push: push)

                if status.files.isEmpty {
                    Section {
                        ContentUnavailableView("No changes to commit", systemImage: "checkmark.circle")
                    }
                } else {
                    Section("Commit") {
                        TextField("Commit message", text: $message, axis: .vertical)
                            .lineLimit(1...4)
                            .focused($messageFocused)
                        Button(staged.isEmpty ? "Commit" : "Commit \(staged.count)") {
                            Task { await commit() }
                        }
                        .disabled(!canCommit)
                    }
                }
                fileSection("Staged", files: staged, staged: true, bulkTitle: "Unstage all") {
                    await run(.gitUnstage(repo: repo, paths: staged.map(\.path)))
                }
                fileSection("Changes", files: changed, staged: false, bulkTitle: "Stage all") {
                    await run(.gitStage(repo: repo, paths: changed.map(\.path)))
                }
                fileSection("New files", files: untracked, staged: false, bulkTitle: "Stage all") {
                    await run(.gitStage(repo: repo, paths: untracked.map(\.path)))
                }
            }
        }
        .overlay {
            if status == nil {
                if let unreadable {
                    ContentUnavailableView("No Changes to Show", systemImage: "arrow.triangle.branch", description: Text(unreadable))
                } else { ProgressView() }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await reload() }
        .task(id: model.state) { if model.state == .connected { await reload() } }
        .alert("Git", isPresented: Binding(get: { output != nil }, set: { if !$0 { output = nil } })) {
            Button("OK") {}
        } message: {
            Text(output ?? "")
        }
        .confirmationDialog("Discard changes to \(discardTarget?.path ?? "")?", isPresented: Binding(
            get: { discardTarget != nil }, set: { if !$0 { discardTarget = nil } }
        ), titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) {
                if let file = discardTarget { Task { await run(.gitDiscard(repo: repo, paths: [file.path])) } }
            }
        } message: {
            Text("This can't be undone.")
        }
    }

    private var canCommit: Bool {
        !staged.isEmpty && !message.trimmingCharacters(in: .whitespaces).isEmpty && busy == nil
    }

    @ViewBuilder
    private func fileSection(_ title: String, files: [GitFileChange], staged: Bool, bulkTitle: String,
                             bulk: @escaping () async -> Void) -> some View {
        if !files.isEmpty {
            Section {
                ForEach(files, id: \.path) { file in
                    RouteLink(route: Route.diff(repo, DiffTarget(path: file.path, staged: staged, untracked: file.isUntracked))) {
                        ChangeRow(file: file, staged: staged)
                    }
                    .swipeActions(edge: .trailing) {
                        if staged {
                            Button("Unstage", systemImage: "minus") {
                                Task { await run(.gitUnstage(repo: repo, paths: [file.path])) }
                            }
                            .tint(.gray)
                        } else {
                            Button("Stage", systemImage: "plus") {
                                Task { await run(.gitStage(repo: repo, paths: [file.path])) }
                            }
                            .tint(Theme.accent)
                        }
                    }
                    .swipeActions(edge: .leading) {
                        if !staged, !file.isUntracked {
                            Button("Discard", systemImage: "arrow.uturn.backward") { discardTarget = file }
                                .tint(Theme.danger)
                        }
                    }
                }
            } header: {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(title) · \(files.count)")
                    Spacer()
                    Button(bulkTitle) { Task { await bulk() } }
                        .disabled(busy != nil)
                }
                .textCase(nil)
            }
        }
    }

    private func pull() { Task { await run(.gitPull(repo: repo), label: "Pulling…", showOutput: true) } }
    private func push() { Task { await run(.gitPush(repo: repo), label: "Pushing…", showOutput: true) } }

    private func reload() async {
        do {
            if case .gitStatus(let s) = try await model.connection.request(.gitStatus(repo: repo)) { status = s }
            unreadable = nil
        } catch {
            // Said here, in place of the list, rather than as an alert over it.
            unreadable = status == nil ? error.localizedDescription : nil
        }
    }

    private func commit() async {
        guard await run(.gitCommit(repo: repo, message: message), label: "Committing…") else { return }
        message = ""
        messageFocused = false
    }

    @discardableResult
    private func run(_ request: Request, label: String? = nil, showOutput: Bool = false) async -> Bool {
        busy = label ?? "Working…"
        defer { busy = nil }
        let response = await model.perform(request, timeout: 180)
        if showOutput, case .text(let text)? = response { output = text.isEmpty ? "Done" : text }
        await reload()
        return response != nil
    }
}

private struct BranchSection: View {
    let status: GitStatus
    let busy: String?
    let pull: () -> Void
    let push: () -> Void

    var body: some View {
        Section {
            LabeledContent {
                // In the value, so a running command doesn't move the rows below.
                if let busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(busy)
                    }
                } else {
                    HStack(spacing: 8) {
                        if status.ahead > 0 {
                            Label("\(status.ahead)", systemImage: "arrow.up")
                                .accessibilityLabel("\(status.ahead) ahead")
                        }
                        if status.behind > 0 {
                            Label("\(status.behind)", systemImage: "arrow.down")
                                .accessibilityLabel("\(status.behind) behind")
                        }
                        if status.ahead == 0, status.behind == 0, status.upstream != nil {
                            Text("Up to date")
                        }
                    }
                }
            } label: {
                Label(status.branch, systemImage: "arrow.triangle.branch")
            }
            Button("Pull", systemImage: "arrow.down", action: pull)
                .disabled(busy != nil)
            Button(status.upstream == nil ? "Publish" : "Push", systemImage: "arrow.up", action: push)
                .disabled(busy != nil)
        } footer: {
            Text(status.upstream.map { "Tracking \($0)" } ?? "Not published yet. Push sets origin/\(status.branch).")
        }
    }
}

/// The file's git status as its letter in a circle. Amber is for conflicts only,
/// because those are the ones that need you.
private struct ChangeCode: View {
    let code: Character
    var conflicted = false

    private var symbol: String {
        if conflicted { return "exclamationmark.triangle.fill" }
        let letter = code == "?" ? "u" : code.isASCII && code.isLetter ? code.lowercased() : "m"
        return "\(letter).circle"
    }

    private var color: Color {
        if conflicted { return Theme.warning }
        switch code {
        case "A", "?": return Theme.success
        case "D": return Theme.danger
        default: return .secondary
        }
    }

    private var accessibilityText: String {
        if conflicted { return "Conflicted" }
        switch code {
        case "A": return "Added"
        case "?": return "Untracked"
        case "D": return "Deleted"
        case "R": return "Renamed"
        default: return "Modified"
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .accessibilityLabel(accessibilityText)
    }
}

private struct ChangeRow: View {
    let file: GitFileChange
    let staged: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(URL(fileURLWithPath: file.path).lastPathComponent)
                let dir = (file.path as NSString).deletingLastPathComponent
                if !dir.isEmpty {
                    Text(dir)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            ChangeCode(code: file.isUntracked ? "?" : staged ? file.index : file.worktree, conflicted: file.conflicted)
        }
    }
}

// MARK: - Diff

private struct DiffLine: Identifiable {
    enum Kind { case added, removed, hunk, meta, context }
    let id: Int
    let text: String
    let kind: Kind
    let oldNumber: Int?
    let newNumber: Int?
}

struct DiffView: View {
    @Environment(AppModel.self) private var model
    let repo: String
    let target: DiffTarget
    @State private var lines: [DiffLine]?
    @State private var viewportWidth: CGFloat = 0

    private var stats: (added: Int, removed: Int) {
        let l = lines ?? []
        return (l.filter { $0.kind == .added }.count, l.filter { $0.kind == .removed }.count)
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            if let lines {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        DiffLineRow(line: line)
                    }
                }
                .textSelection(.enabled)
                .padding(.vertical, 8)
                // Line tints reach the screen edge even when every line is short.
                .frame(minWidth: viewportWidth, alignment: .leading)
            }
        }
        .overlay { if lines == nil { ProgressView() } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        .navigationTitle(URL(fileURLWithPath: target.path).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 6) {
                    Text("+\(stats.added)").foregroundStyle(Theme.success)
                    Text("−\(stats.removed)").foregroundStyle(Theme.danger)
                }
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(stats.added) added, \(stats.removed) removed")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .task {
            let request = Request.gitDiff(repo: repo, path: target.path, staged: target.staged, untracked: target.untracked)
            guard case .text(let diff)? = await model.perform(request) else { return }
            lines = Self.parse(diff.isEmpty ? "No changes" : diff)
        }
    }

    /// Splits a unified diff into lines with old/new line numbers, dropping
    /// the file headers (diff/index/---/+++).
    private static func parse(_ diff: String) -> [DiffLine] {
        let headerPrefixes = ["diff --git", "index ", "--- ", "+++ ", "new file mode", "deleted file mode",
                              "similarity index", "rename from", "rename to", "old mode", "new mode"]
        var result: [DiffLine] = []
        var oldLine = 0, newLine = 0, inHunk = false
        var lines = diff.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        for (i, text) in lines.enumerated() {
            if text.hasPrefix("diff --git") { inHunk = false }
            if !inHunk, headerPrefixes.contains(where: text.hasPrefix) { continue }
            if text.hasPrefix("\\") { continue } // "\ No newline at end of file"
            if text.hasPrefix("@@") {
                // @@ -a,b +c,d @@ context
                let parts = text.split(separator: " ")
                if parts.count >= 3 {
                    oldLine = Int(parts[1].dropFirst().split(separator: ",").first ?? "") ?? 0
                    newLine = Int(parts[2].dropFirst().split(separator: ",").first ?? "") ?? 0
                }
                inHunk = true
                result.append(DiffLine(id: i, text: text, kind: .hunk, oldNumber: nil, newNumber: nil))
            } else if !inHunk {
                // e.g. "Binary files differ" or "No changes".
                result.append(DiffLine(id: i, text: text, kind: .meta, oldNumber: nil, newNumber: nil))
            } else if text.hasPrefix("+") {
                result.append(DiffLine(id: i, text: String(text.dropFirst()), kind: .added, oldNumber: nil, newNumber: newLine))
                newLine += 1
            } else if text.hasPrefix("-") {
                result.append(DiffLine(id: i, text: String(text.dropFirst()), kind: .removed, oldNumber: oldLine, newNumber: nil))
                oldLine += 1
            } else {
                result.append(DiffLine(id: i, text: String(text.dropFirst()), kind: .context, oldNumber: oldLine, newNumber: newLine))
                oldLine += 1
                newLine += 1
            }
        }
        return result
    }
}

private struct DiffLineRow: View {
    @ScaledMetric(relativeTo: .caption) private var numberWidth = 38.0
    @ScaledMetric(relativeTo: .caption) private var markerWidth = 20.0
    let line: DiffLine

    private var background: Color {
        switch line.kind {
        case .added: Theme.success.opacity(0.14)
        case .removed: Theme.danger.opacity(0.14)
        case .hunk: Color(.tertiarySystemFill)
        default: .clear
        }
    }

    private var marker: String {
        switch line.kind {
        case .added: "+"
        case .removed: "−"
        default: " "
        }
    }

    private var markerColor: Color {
        switch line.kind {
        case .added: Theme.success
        case .removed: Theme.danger
        default: .secondary
        }
    }

    private var accessibilityText: String {
        let number = (line.newNumber ?? line.oldNumber).map { "Line \($0), " } ?? ""
        switch line.kind {
        case .added: return "Added, \(number)\(line.text)"
        case .removed: return "Removed, \(number)\(line.text)"
        default: return number + line.text
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if line.kind == .hunk || line.kind == .meta {
                Text(line.text)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            } else {
                Group {
                    Text(line.oldNumber.map(String.init) ?? "").frame(width: numberWidth, alignment: .trailing)
                    Text(line.newNumber.map(String.init) ?? "").frame(width: numberWidth, alignment: .trailing)
                }
                .foregroundStyle(.secondary)
                Text(marker)
                    .foregroundStyle(markerColor)
                    .frame(width: markerWidth)
                Text(line.text.isEmpty ? " " : line.text)
                    .padding(.trailing, 16)
            }
        }
        .font(.system(.caption, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}

// MARK: - History

private struct HistoryView: View {
    @Environment(AppModel.self) private var model
    let repo: String
    @State private var commits: [GitCommit]?
    @State private var query = ""

    private var matching: [GitCommit] {
        guard !query.isEmpty else { return commits ?? [] }
        return (commits ?? []).filter {
            $0.subject.localizedCaseInsensitiveContains(query)
                || $0.author.localizedCaseInsensitiveContains(query)
                || $0.hash.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(matching) { commit in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(commit.subject)
                        Text("\(Text(commit.shortHash).monospaced()) · \(commit.author) · \(Text(commit.date, format: .relative(presentation: .named)))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if !commit.refs.isEmpty {
                            Text(refs(of: commit))
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .contextMenu {
                        Button("Copy hash", systemImage: "doc.on.doc") { UIPasteboard.general.string = commit.hash }
                    }
                }
            }
        }
        .overlay {
            if commits == nil {
                ProgressView()
            } else if matching.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No commits", systemImage: "clock")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .searchable(text: $query, prompt: "Search commits")
        .refreshable { await load() }
        .task { await load() }
    }

    /// One piece of text, so long branch names wrap. What HEAD points at is in the accent.
    private func refs(of commit: GitCommit) -> AttributedString {
        var result = AttributedString()
        for (index, ref) in commit.refs.components(separatedBy: ", ").prefix(3).enumerated() {
            if index > 0 { result += AttributedString(", ") }
            var name = AttributedString(ref.replacingOccurrences(of: "HEAD -> ", with: ""))
            if ref.contains("HEAD") { name.foregroundColor = Theme.accent }
            result += name
        }
        return result
    }

    private func load() async {
        if case .gitLog(let list)? = await model.perform(.gitLog(repo: repo, limit: 200)) { commits = list }
    }
}

// MARK: - Branches

private struct BranchesView: View {
    @Environment(AppModel.self) private var model
    let repo: String
    @State private var branches: [GitBranch]?
    @State private var switching: String?
    @State private var query = ""

    private var matching: [GitBranch] {
        guard !query.isEmpty else { return branches ?? [] }
        return (branches ?? []).filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            let local = matching.filter { !$0.isRemote }
            if !local.isEmpty {
                Section("Local") {
                    ForEach(local) { row($0) }
                }
            }
            let remote = matching.filter(\.isRemote)
            if !remote.isEmpty {
                Section("Remote") {
                    ForEach(remote) { row($0) }
                }
            }
        }
        .overlay {
            if branches == nil {
                ProgressView()
            } else if matching.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No branches", systemImage: "arrow.triangle.branch")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .searchable(text: $query, prompt: "Search branches")
        .refreshable { await load() }
        .task { await load() }
    }

    private func row(_ branch: GitBranch) -> some View {
        Button {
            Task { await checkout(branch) }
        } label: {
            LabeledContent {
                if switching == branch.name {
                    ProgressView()
                } else if !branch.track.isEmpty {
                    Text(branch.track)
                } else if branch.isCurrent {
                    Text("Current")
                }
            } label: {
                Label {
                    Text(branch.name).monospaced()
                } icon: {
                    Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : branch.isRemote ? "cloud" : "arrow.triangle.branch")
                        .foregroundStyle(branch.isCurrent ? Theme.accent : Color.secondary)
                }
            }
        }
        // A list of names, not of actions, so it stays in the primary color.
        .tint(.primary)
        .disabled(branch.isCurrent || switching != nil)
    }

    private func load() async {
        if case .gitBranches(let list)? = await model.perform(.gitBranches(repo: repo)) { branches = list }
    }

    private func checkout(_ branch: GitBranch) async {
        // `git switch origin/x` would detach; switching to `x` creates a tracking branch.
        let name = branch.isRemote ? String(branch.name.split(separator: "/", maxSplits: 1).last ?? "") : branch.name
        switching = branch.name
        defer { switching = nil }
        if await model.perform(.gitCheckout(repo: repo, branch: name)) != nil { await load() }
    }
}

// MARK: - Files

struct DirectoryList: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var entries: [FileEntry]?
    @State private var showHidden = false
    @State private var shared: SharedFile?
    @State private var query = ""

    private var visible: [FileEntry] {
        (entries ?? []).filter {
            (showHidden || !$0.name.hasPrefix("."))
                && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(visible) { entry in
                    RouteLink(route: entry.isDirectory ? Route.directory(entry.path) : Route.file(entry.path)) {
                        LabeledContent {
                            if !entry.isDirectory {
                                Text(entry.size.byteString)
                            }
                        } label: {
                            Label {
                                Text(entry.name)
                            } icon: {
                                Image(systemName: entry.isDirectory ? "folder.fill" : FileIcon.name(entry.name))
                                    .foregroundStyle(entry.isDirectory ? Theme.accent : Color.secondary)
                            }
                        }
                    }
                    .contextMenu {
                        if !entry.isDirectory {
                            Button("Save to iPhone…", systemImage: "square.and.arrow.down") { Task { await download(entry) } }
                        }
                    }
                }
            } header: {
                Text(path.abbreviatingHome(model.hello?.home))
                    .textCase(nil)
            }
        }
        .overlay {
            if entries == nil {
                ProgressView()
            } else if visible.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("Empty folder", systemImage: "folder")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .searchable(text: $query, prompt: "Search files")
        .navigationTitle(URL(fileURLWithPath: path).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(showHidden ? "Hide hidden" : "Show hidden",
                       systemImage: showHidden ? "eye.slash" : "eye") { showHidden.toggle() }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $shared) { ShareSheet(items: [$0.url]) }
    }

    private func load() async {
        if case .files(let list)? = await model.perform(.fileList(path: path)) { entries = list }
    }

    /// Copies a Mac file here, then offers Save to Files, AirDrop, Photos…
    private func download(_ entry: FileEntry) async {
        guard case .fileData(let name, let data)? = await model.perform(.fileDownload(path: entry.path), timeout: 120) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            shared = SharedFile(url: url)
        } catch {
            model.show(error)
        }
    }
}

enum FileIcon {
    static func name(_ file: String) -> String {
        switch URL(fileURLWithPath: file).pathExtension.lowercased() {
        case "swift", "js", "ts", "tsx", "jsx", "py", "rs", "go", "c", "h", "m", "kt", "java", "rb", "sh", "zig":
            "chevron.left.forwardslash.chevron.right"
        case "md", "txt", "rtf": "doc.text"
        case "json", "yml", "yaml", "toml", "plist", "xml": "curlybraces"
        case "png", "jpg", "jpeg", "gif", "heic", "svg", "webp": "photo"
        case "lock": "lock"
        default: "doc"
        }
    }
}

struct FileEditorView: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var content: FileContent?
    @State private var text = ""
    @State private var saved = ""
    @State private var isSaving = false

    private var isEditable: Bool { content.map { !$0.isBinary && !$0.truncated } ?? false }
    private var isDirty: Bool { text != saved }

    var body: some View {
        Group {
            if let content {
                if content.isBinary {
                    ContentUnavailableView("Binary file", systemImage: "doc.questionmark",
                                           description: Text("This file can't be shown as text."))
                } else {
                    TextEditor(text: $text)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .disabled(!isEditable)
                        .safeAreaBar(edge: .bottom) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(lineSummary(of: content))
                                Spacer()
                                if isDirty { Text("Edited") }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                            .padding(.vertical, 6)
                        }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(URL(fileURLWithPath: path).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(!isDirty || !isEditable || isSaving)
            }
        }
        .task {
            guard content == nil, case .file(let file)? = await model.perform(.fileRead(path: path)) else { return }
            content = file
            text = file.text
            saved = file.text
        }
    }

    private func lineSummary(of content: FileContent) -> String {
        let lines = "\(text.split(separator: "\n", omittingEmptySubsequences: false).count) lines"
        return content.truncated ? lines + " · read-only, over 2 MB" : lines
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let snapshot = text
        if await model.perform(.fileWrite(path: path, content: snapshot)) != nil { saved = snapshot }
    }
}
