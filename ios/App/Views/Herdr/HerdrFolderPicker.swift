import PerlaKit
import SwiftUI

/// Where a new space starts: folders already open, projects, or any folder on the Mac.
/// And what it starts with: a terminal, or an agent the Mac has installed.
struct HerdrFolderPicker: View {
    @AppStorage("perla.modernSessions") private var modern = true
    @Environment(\.systemColorScheme) private var systemScheme
    @Environment(\.dismiss) private var dismiss
    let mac: AppModel
    let onPick: (String, AgentProgram?) -> Void
    @State private var search = ""
    /// The agent picked last time, by its key. Empty for a terminal.
    @AppStorage("newSpaceProgram") private var programKey = ""

    private var installed: [AgentProgram] { mac.agentPrograms.filter(\.installed) }

    /// The agent the space starts with. None when the one picked last isn't on this Mac.
    private var program: AgentProgram? { installed.first { $0.key == programKey } }

    private var home: String { mac.herdr.store?.home ?? mac.hello?.home ?? "" }

    /// Folders terminals are in now, the busiest first.
    private var inUse: [String] {
        let folders = (mac.herdr.store?.terminals.values.filter(\.isLive).map(\.folder) ?? [])
            .filter { !$0.isEmpty && $0 != "/" }
        let counts = Dictionary(folders.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.keys.sorted { counts[$0]! != counts[$1]! ? counts[$0]! > counts[$1]! : $0 < $1 }
    }

    private var projects: [String] {
        let open = Set(inUse)
        return mac.projects.map(\.path).filter { !open.contains($0) }
    }

    private var places: [String] {
        guard !home.isEmpty else { return [] }
        return [home, home + "/Desktop", home + "/Documents", home + "/Downloads"]
    }

    private func matches(_ path: String) -> Bool {
        search.isEmpty || path.localizedCaseInsensitiveContains(search)
    }

    /// A typed path, such as `~/Desktop/app`.
    private var typedPath: String? {
        let text = search.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("/") { return text }
        if text == "~" { return home }
        if text.hasPrefix("~/"), !home.isEmpty { return home + text.dropFirst() }
        return nil
    }

    var body: some View {
        NavigationStack {
            List {
                if !installed.isEmpty {
                    Section {
                        Picker("Start With", selection: Binding { program?.key ?? "" } set: { programKey = $0 }) {
                            Label("Terminal", systemImage: "apple.terminal").tag("")
                            ForEach(installed) { Label($0.name, systemImage: "sparkles").tag($0.key) }
                        }
                        .listRowBackground(modern ? Color(.secondarySystemGroupedBackground) : HerdrCard.fill)
                        .accessibilityIdentifier("start-with")
                    }
                }
                if let typedPath {
                    Section { row(typedPath, systemImage: "arrow.right.circle") }
                }
                section("Open Now", inUse.filter(matches), systemImage: "terminal")
                section("Projects", projects.filter(matches), systemImage: "folder.badge.gearshape")
                if search.isEmpty, !places.isEmpty {
                    Section("Browse") {
                        ForEach(places, id: \.self) { path in
                            NavigationLink(value: path) {
                                Label(HerdrFolderName.short(path, home: home), systemImage: path == home ? "house" : "folder")
                            }
                            .listRowBackground(modern ? Color(.secondarySystemGroupedBackground) : HerdrCard.fill)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background((modern ? Color(.systemGroupedBackground) : HerdrColor.canvas).ignoresSafeArea())
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or type a path")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(modern ? "New workspace" : "New Space")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { path in
                HerdrFolderBrowser(mac: mac, path: path, home: home, onPick: pick)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
            .task { if mac.projects.isEmpty { await mac.refreshProjects() } }
            .task { await mac.refreshAgentPrograms() }
        }
        .preferredColorScheme(modern ? systemScheme : .dark)
        .tint(modern ? Color.primary : HerdrColor.accent)
    }

    @ViewBuilder
    private func section(_ title: String, _ paths: [String], systemImage: String) -> some View {
        if !paths.isEmpty {
            Section(title) {
                ForEach(paths, id: \.self) { row($0, systemImage: systemImage) }
            }
        }
    }

    private func row(_ path: String, systemImage: String) -> some View {
        Button { pick(path) } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text((path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent)
                        .foregroundStyle(modern ? Color.primary : HerdrColor.foreground)
                    Text(HerdrFolderName.short(path, home: home))
                        .font(.caption)
                        .foregroundStyle(modern ? Color.secondary : HerdrColor.muted)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            } icon: {
                Image(systemName: systemImage).foregroundStyle(modern ? Color.primary : HerdrColor.accent)
            }
        }
        .listRowBackground(modern ? Color(.secondarySystemGroupedBackground) : HerdrCard.fill)
        .accessibilityIdentifier("folder-choice")
    }

    private func pick(_ path: String) {
        dismiss()
        onPick(path, program)
    }
}

/// One folder on the Mac: its folders to go into, and a button to start the space here.
private struct HerdrFolderBrowser: View {
    @AppStorage("perla.modernSessions") private var modern = true
    let mac: AppModel
    let path: String
    let home: String
    let onPick: (String) -> Void
    @State private var folders: [FileEntry]?
    @State private var problem: String?

    var body: some View {
        List {
            if let folders {
                if folders.isEmpty {
                    Text("No folders inside").foregroundStyle(modern ? Color.secondary : HerdrColor.muted).listRowBackground(modern ? Color(.secondarySystemGroupedBackground) : HerdrCard.fill)
                }
                ForEach(folders) { folder in
                    NavigationLink(value: folder.path) {
                        Label(folder.name, systemImage: "folder")
                    }
                    .listRowBackground(modern ? Color(.secondarySystemGroupedBackground) : HerdrCard.fill)
                }
            } else if let problem {
                Text(problem).foregroundStyle(modern ? Color.secondary : HerdrColor.muted).listRowBackground(modern ? Color(.secondarySystemGroupedBackground) : HerdrCard.fill)
            } else {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(SwiftUI.Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background((modern ? Color(.systemGroupedBackground) : HerdrColor.canvas).ignoresSafeArea())
        .navigationTitle(path == home ? "Home" : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button { onPick(path) } label: {
                Text("New Space in \(path == home ? "Home" : (path as NSString).lastPathComponent)")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .padding()
            .accessibilityIdentifier("start-here")
        }
        .task {
            do {
                let response = try await mac.connection.request(.fileList(path: path))
                guard case .files(let entries) = response else { return problem = "This folder can't be read." }
                folders = entries.filter { $0.isDirectory && !$0.name.hasPrefix(".") }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

enum HerdrFolderName {
    /// `~/Desktop/app` for a folder under home, else the full path.
    static func short(_ path: String, home: String) -> String {
        guard !home.isEmpty else { return path }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
