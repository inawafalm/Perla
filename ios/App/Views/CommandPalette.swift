import PerlaKit
import SwiftUI

/// Everything waiting on you, across all Claude sessions.
struct InboxView: View {
    @Environment(Fleet.self) private var fleet

    var body: some View {
        List {
            AllApprovalsList()
        }
        .overlay {
            if fleet.allApprovals.isEmpty {
                ContentUnavailableView("All clear", systemImage: "checkmark.circle",
                                       description: Text("When Claude asks for permission, it shows up here."))
            }
        }
        .navigationTitle("Needs You")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// ⌘K: jump to any section, session, terminal or project, or run an action.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool

    private struct Command: Identifiable {
        let id: String
        let group: String
        let title: String
        var subtitle: String?
        let systemImage: String
        let run: () -> Void
    }

    private var commands: [Command] {
        var list: [Command] = []
        let project = model.currentProject
        if let project {
            list.append(Command(id: "new-claude", group: "Actions", title: "New Claude Session",
                                subtitle: project.name, systemImage: "sparkles") {
                Task { await model.startClaude(in: project.path) }
            })
            list.append(Command(id: "changes", group: "Actions", title: "Review Changes",
                                subtitle: project.name, systemImage: "plusminus") {
                model.showChanges(in: project.path)
            })
        }
        list.append(Command(id: "new-shell", group: "Actions", title: "New Terminal",
                            subtitle: project?.name ?? "Home folder", systemImage: "terminal") {
            Task { await model.newShell(cwd: project?.path) }
        })
        let places: [(String, String, [Route])] = [
            ("Needs You", "tray.full", [.inbox]),
            (model.displayName, "desktopcomputer", [.mac]),
            ("Screen", "display", [.mac, .screen]),
        ]
        for (title, icon, path) in places {
            list.append(Command(id: "go-\(title)", group: "Go to", title: title, systemImage: icon) {
                model.showsControls = true
                model.path = path
            })
        }
        list.append(Command(id: "go-macs", group: "Go to", title: "Macs", systemImage: "desktopcomputer") {
            fleet.openMacID = nil
        })
        list.append(Command(id: "go-terminals", group: "Go to", title: "Terminals", systemImage: "terminal") {
            model.showsControls = false
        })
        list.append(Command(id: "go-projects", group: "Go to", title: "Projects", systemImage: "folder") {
            model.showsControls = true
            model.tab = .projects
        })
        for session in model.claudeSessions {
            list.append(Command(id: "claude-\(session.name)", group: "Claude sessions",
                                title: URL(fileURLWithPath: session.project).lastPathComponent,
                                subtitle: session.project.abbreviatingHome(model.hello?.home),
                                systemImage: "sparkles") { model.openClaude(session.name) })
        }
        for info in model.terminals {
            if case .claude = info.kind { continue }
            list.append(Command(id: "term-\(info.id)", group: "Terminals", title: info.title,
                                subtitle: info.cwd.abbreviatingHome(model.hello?.home),
                                systemImage: "terminal") { model.showTerminal(info.id) })
        }
        for herdr in model.herdrSessions {
            list.append(Command(id: "herdr-\(herdr.name)", group: "Terminals", title: "herdr: \(herdr.name)",
                                systemImage: "square.split.2x2") { Task { await model.openHerdr(herdr.name) } })
        }
        for mac in fleet.macs where mac !== model {
            list.append(Command(id: "mac-\(mac.macID)", group: "Macs", title: "Switch to \(mac.displayName)",
                                subtitle: mac.connectionText, systemImage: "desktopcomputer") { fleet.select(mac) })
            for session in mac.claudeSessions {
                list.append(Command(id: "claude-\(mac.macID)-\(session.name)", group: "Claude sessions",
                                    title: URL(fileURLWithPath: session.project).lastPathComponent,
                                    subtitle: "on \(mac.displayName)", systemImage: "sparkles") {
                    fleet.select(mac)
                    mac.openClaude(session.name)
                })
            }
        }
        for project in model.projects.prefix(200) {
            list.append(Command(id: "project-\(project.path)", group: "Projects", title: project.name,
                                subtitle: project.path.abbreviatingHome(model.hello?.home),
                                systemImage: "folder") { model.path = [.project(project.path)] })
        }
        return list
    }

    private var results: [Command] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return commands.filter { $0.group != "Projects" } }
        return commands.filter {
            $0.title.localizedCaseInsensitiveContains(q) || ($0.subtitle?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            let results = results
            let groups = results.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
            List {
                ForEach(groups, id: \.self) { group in
                    Section(group) {
                        ForEach(results.filter { $0.group == group }) { command in
                            Button {
                                run(command)
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(command.title)
                                            .foregroundStyle(.primary)
                                        if let subtitle = command.subtitle {
                                            Text(subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                } icon: {
                                    Image(systemName: command.systemImage)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if results.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search sessions, terminals, projects…")
            .searchFocused($focused)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit(of: .search) { if let first = results.first { run(first) } }
            .navigationTitle("Go to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .onAppear { focused = true }
    }

    private func run(_ command: Command) {
        dismiss()
        command.run()
    }
}
