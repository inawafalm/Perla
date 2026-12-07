import PerlaKit
import SwiftUI

// Making a bot, and a bot's own page: what you call it, what it's for, which agent thinks for it,
// and the files that make it who it is. Those files are plain text on the Mac (SOUL.md, MEMORY.md,
// journal/), so they're read and written as files.

struct BotEditor: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @Environment(AppModel.self) private var chatMac: AppModel?
    @Environment(\.dismiss) private var dismiss
    /// Nil makes a new one.
    let bot: Bot?
    @AppStorage("perla.modernSessions") private var modern = true

    @State private var macID: String?
    @State private var name = ""
    @State private var about = ""
    @State private var soul = ""
    @State private var brain = "claude"
    /// The model its brain is told to use; empty is the program's own choice.
    @State private var model = ""
    @State private var watches = false
    /// How it answers in its chat.
    @State private var answers = BotAnswers.natural
    /// What it may do on the Mac.
    @State private var access = BotAccess.full
    /// Whether it manages its projects or only helps with them.
    @State private var kind = BotKind.normal
    /// An operator's commands, a line each: the ones it runs on its own, and the ones that wait for your yes.
    @State private var runs = ""
    @State private var asks = ""
    /// What it told itself to come back to.
    @State private var wakes: [BotWake] = []
    /// The folders of the projects it's hired for.
    @State private var projects: [String] = []
    /// Each project's status command, by the project's folder.
    @State private var status: [String: String] = [:]
    @State private var isBusy = false
    @State private var problem: String?
    @State private var confirmsDelete = false

    /// What the choice of how it answers means.
    private var answersNote: String {
        switch answers {
        case .natural: "It decides: a voice message when you sent one or it's something to hear, writing when there's something to read. When it calls and you don't pick up, it leaves a voice message."
        case .voice: "Everything it says in the chat is a voice message, with its words under it. This asks your voice provider each time."
        case .text: "It writes, and sends a voice message only when you ask for one. When it calls and you don't pick up, it writes what it wanted to say."
        }
    }

    /// Claude Code's models by the short names it takes, and whatever this bot already has.
    private static func claudeModels(including current: String) -> [(id: String, name: String)] {
        var models = [("", "Claude Code's Usual"), ("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]
        if !models.contains(where: { $0.0 == current }) { models.append((current, current)) }
        return models.map { (id: $0.0, name: $0.1) }
    }

    /// Macs whose Perla knows bots.
    private var macs: [AppModel] { fleet.macs.filter(\.bots.isSupported) }
    /// The bot's Mac, or the one a new bot will live on.
    private var mac: AppModel? { bot == nil ? macs.first { $0.macID == macID } ?? macs.first : chatMac }

    private var brains: [AgentProgram] {
        let installed = (mac?.agentPrograms ?? []).filter(\.installed)
        // Until the Mac has answered, the one every bot starts with.
        return installed.isEmpty ? [AgentProgram(key: "claude", name: "Claude Code", launch: [], installed: true)] : installed
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("bot-name")
                    TextField("What It's For", text: $about, axis: .vertical)
                } footer: {
                    if bot == nil { Text("Such as “Keeps an eye on my projects and tells me what matters.”") }
                }
                if bot == nil {
                    Section {
                        TextField("Warm and direct. Short sentences. Tells me when I'm wrong.", text: $soul, axis: .vertical)
                            .lineLimit(4...10)
                    } header: {
                        Text("Personality")
                    } footer: {
                        Text("Who it is, in your words. This becomes its SOUL.md, which you can change later.")
                    }
                }
                Section {
                    if bot == nil, macs.count > 1 {
                        Picker("Lives On", selection: $macID) {
                            ForEach(macs, id: \.macID) { Text($0.displayName).tag(String?.some($0.macID)) }
                        }
                    }
                    Picker("Thinks With", selection: Binding(get: { brain }, set: { selected in
                        guard selected != brain else { return }
                        brain = selected
                        model = ""
                        if selected != "claude" { access = .full }
                    })) {
                        ForEach(brains) { Text($0.name).tag($0.key) }
                    }
                    if mac?.bots.hasModels != true {
                        // A Mac whose Perla is older takes no model.
                    } else if brain == "claude" {
                        Picker("Model", selection: $model) {
                            ForEach(Self.claudeModels(including: model), id: \.id) { Text($0.name).tag($0.id) }
                        }
                        .accessibilityIdentifier("bot-model")
                    } else {
                        LabeledContent("Model") {
                            TextField("Its Usual", text: $model)
                                .multilineTextAlignment(.trailing)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                    }
                } footer: {
                    Text("It thinks with an agent on the Mac, in its own folder, and starts other agents to do work. A bigger model thinks better and costs more of your plan; a smaller one answers faster.")
                }
                // Read only is something the Mac can hold a bot to with Claude Code as its brain.
                if mac?.bots.hasAccess == true, brain == "claude" {
                    Section {
                        Picker("Access", selection: $access) {
                            Text("Can Change Things").tag(BotAccess.full)
                            if mac?.bots.hasOperators == true || access == .operator { Text("Operator").tag(BotAccess.operator) }
                            Text("Read Only").tag(BotAccess.readOnly)
                        }
                        .accessibilityIdentifier("bot-access")
                    } footer: {
                        Text(access == .readOnly
                             ? "It reads its projects and tells you about them, and writes only its own memory. Changing files, building, committing and starting agents are refused on the Mac by Claude Code's rules and the system's sandbox, whatever it's asked. To check, ask it to create a file in a project."
                             : access == .operator
                             ? "It reads its projects and acts only through the commands you list below. Everything else is refused on the Mac, as for Read Only. The Mac runs each command itself, word for word, so a list is all it can reach."
                             : "It reads, changes and runs things in its projects, and starts agents to do work.")
                    }
                    if access == .operator {
                        Section {
                            TextField("~/game/admin.sh status", text: $runs, axis: .vertical)
                                .font(.system(.footnote, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .lineLimit(3...12)
                                .accessibilityIdentifier("bot-runs")
                        } header: {
                            Text("Runs on Its Own")
                        } footer: {
                            Text("A command a line, starting with a program's whole path or its bare name. It may add words after what you write: “admin.sh cpu” lets it run “admin.sh cpu 6”. Put here what only looks.")
                        }
                        Section {
                            TextField("~/game/admin.sh flyer save", text: $asks, axis: .vertical)
                                .font(.system(.footnote, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .lineLimit(3...12)
                                .accessibilityIdentifier("bot-asks")
                        } header: {
                            Text("Asks You First")
                        } footer: {
                            Text("It shows you the exact command in its chat, with Approve and No. Nothing runs until you tap Approve. Put here what changes things.")
                        }
                    }
                }
                if !wakes.isEmpty, let bot, let mac {
                    Section {
                        ForEach(wakes) { wake in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(wake.note.isEmpty ? (wake.check ?? "Wake-up") : wake.note)
                                Text("\(wake.time.words.prefix(1).uppercased() + wake.time.words.dropFirst()) · next \(wake.next.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                if let check = wake.check, !wake.note.isEmpty {
                                    Text(check)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    Task { if let left = try? await mac.bots.removeWake(bot.id, wake.id) { wakes = left } }
                                }
                            }
                        }
                    } header: {
                        Text("Wake-Ups")
                    } footer: {
                        Text("What it told itself to come back to. One with a command runs it on the Mac and wakes the bot only when the command has something to say.")
                    }
                }
                if mac?.bots.hasAnswers == true {
                    Section {
                        Picker("Answers With", selection: $answers) {
                            Text("Whatever Fits").tag(BotAnswers.natural)
                            Text("Voice Messages").tag(BotAnswers.voice)
                            Text("Writing").tag(BotAnswers.text)
                        }
                        .accessibilityIdentifier("bot-answers")
                    } footer: {
                        Text(answersNote)
                    }
                }
                // A Mac whose Perla is older has one kind of bot.
                if mac?.bots.hasKnowledge == true {
                    Section {
                        Picker("Kind", selection: $kind) {
                            Text("Normal").tag(BotKind.normal)
                            Text("Super").tag(BotKind.superBot)
                        }
                        .accessibilityIdentifier("bot-kind")
                    } footer: {
                        Text(kind == .superBot
                             ? "It manages its projects. It studies each one and writes what it knows, starts every wake-up from how things stand, looks ahead each week, and Perla keeps what you decided. This uses more of your plan."
                             : "It talks with you and helps when you ask. With projects, it works in them when you ask, without studying them first.")
                    }
                }
                Section {
                    if let mac {
                        NavigationLink {
                            BotProjectPicker(mac: mac, chosen: Binding(get: { projects }, set: { selected in
                                    if projects.isEmpty, !selected.isEmpty { watches = true }
                                    projects = selected
                                }))
                        } label: {
                            LabeledContent("Projects", value: projects.isEmpty ? "None" : projects.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                        }
                        .accessibilityIdentifier("bot-projects")
                    }
                    Toggle(projects.isEmpty ? "Hears About Your Agents" : "Hears About Their Agents", isOn: $watches)
                } footer: {
                    Text(projects.isEmpty
                         ? "Hire it for projects and it knows them and can work in their folders. When it hears about your agents, it's told each time one needs someone or finishes, and decides whether to tell you."
                         : access == .readOnly ? "It knows these projects and can read them, and nothing more. It's told each time an agent in one of them needs someone or finishes."
                         : access == .operator ? "It knows these projects, reads them, and acts on them through its commands. It's told each time an agent in one of them needs someone or finishes."
                         : "It knows these projects and can read, change and run things in their folders. It's told each time an agent in one of them needs someone or finishes, and decides whether to tell you.")
                }
                // What it wrote about each project it has, and the command that shows how the project stands.
                if let bot, let mac, mac.bots.hasKnowledge, kind == .superBot, bot.kind == .superBot, projects.contains(where: bot.projects.contains) {
                    Section {
                        ForEach(projects.filter(bot.projects.contains), id: \.self) { project in
                            NavigationLink {
                                BotProjectPage(mac: mac, botID: bot.id, project: project,
                                               command: Binding(get: { status[project] ?? "" }, set: { status[project] = $0 }))
                            } label: {
                                LabeledContent((project as NSString).lastPathComponent,
                                               value: (mac.bots.bot(bot.id) ?? bot).learned[project].map { "Learned \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Not Learned Yet")
                            }
                            .accessibilityIdentifier("bot-project")
                        }
                    } header: {
                        Text("What It Knows")
                    } footer: {
                        Text("It studies each project and writes what it knows in files of its own, so it works from what's written and not from what it remembers. A project you add is learned when you tap Done.")
                    }
                }
                if let bot, let mac {
                    Section {
                        if mac.bots.hasVoices {
                            NavigationLink {
                                BotVoicePicker(mac: mac, botID: bot.id)
                            } label: {
                                LabeledContent("Voice", value: mac.bots.bot(bot.id)?.voice?.name ?? "This iPhone's")
                            }
                            .accessibilityIdentifier("bot-voice")
                        }
                        NavigationLink("Personality") { BotFileEditor(mac: mac, title: "Personality", path: bot.folder + "/SOUL.md") }
                        NavigationLink("Memory") { BotFileEditor(mac: mac, title: "Memory", path: bot.folder + "/MEMORY.md") }
                        NavigationLink("Journal") { BotFolderList(mac: mac, title: "Journal", path: bot.folder + "/journal") }
                        if mac.bots.hasKnowledge, bot.kind == .superBot {
                            NavigationLink("Decisions") { BotFileEditor(mac: mac, title: "Decisions", path: bot.folder + "/" + BotProject.decisions) }
                        }
                    } header: {
                        Text("Who It Is")
                    } footer: {
                        Text("Kept on \(mac.displayName) in \(bot.folder.replacingOccurrences(of: mac.hello?.home ?? "\u{0}", with: "~")).")
                    }
                    Section {
                        Button("Put to Sleep", systemImage: "moon") { act(.sleep) }
                            .disabled(bot.state == .asleep)
                        Button("Start a New Conversation", systemImage: "arrow.counterclockwise") { act(.fresh) }
                    } footer: {
                        Text("Asleep, its brain stops until your next message, and it picks up where it left off. A new conversation starts it with only its files: its personality, memory and journal.")
                    }
                    Section {
                        Button(modern ? "Delete agent" : "Delete Bot", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                    }
                }
            }
            .navigationTitle(modern ? (bot == nil ? "New agent" : "Agent details") : (bot == nil ? "New Bot" : "Bot"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(bot == nil ? "Create" : "Done") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isBusy || mac == nil)
                        .accessibilityIdentifier("bot-save")
                }
            }
            .confirmationDialog("Delete \(bot?.name ?? "this bot")?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button(modern ? "Delete agent" : "Delete Bot", role: .destructive) { delete() }
            } message: {
                Text("Its folder, with its memory and your chat, moves to the Trash on the Mac.")
            }
            .alert("Couldn't Do That", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
        .task {
            if let bot {
                (name, about, brain, watches, projects) = (bot.name, bot.about, bot.brain, bot.watches, bot.projects)
                model = bot.model ?? ""
                answers = bot.answers
                access = bot.access
                kind = bot.kind
                runs = bot.runs.joined(separator: "\n")
                asks = bot.asks.joined(separator: "\n")
                status = bot.status
                wakes = await mac?.bots.wakes(bot.id) ?? []
            } else {
                macID = macs.first?.macID
                // One bot hearing about your agents is enough, so only the first does unless you say so.
                watches = !(mac?.bots.list.contains(where: \.watches) ?? false)
            }
            await mac?.refreshAgentPrograms()
        }
    }

    private func save() {
        guard let mac else { return }
        // A list is a command a line; the Mac says which line it can't hold a bot to.
        let lines: (String) -> [String] = { $0.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        let (runs, asks) = (lines(runs), lines(asks))
        // An emptied status command is one taken away.
        let status = status.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty && projects.contains($0.key) }
        let draft = BotDraft(name: name, about: about, soul: bot == nil && !soul.isEmpty ? soul : nil, brain: brain,
                             watches: watches, projects: projects, model: model, answers: answers, access: access,
                             runs: access == .operator ? runs : nil, asks: access == .operator ? asks : nil,
                             status: mac.bots.hasKnowledge && bot != nil ? status : nil,
                             kind: mac.bots.hasKnowledge ? kind : nil)
        run {
            if let bot {
                if (draft.name, draft.about, draft.brain, draft.watches) != (bot.name, bot.about, bot.brain, bot.watches)
                    || projects != bot.projects || model != (bot.model ?? "") || answers != bot.answers || access != bot.access
                    || (access == .operator && (runs != bot.runs || asks != bot.asks))
                    || (draft.status != nil && status != bot.status) || (draft.kind != nil && kind != bot.kind) {
                    try await mac.bots.update(bot.id, draft)
                }
            } else {
                let made = try await mac.bots.create(draft)
                nav.push(.bot(macID: mac.macID, id: made.id))
            }
        }
    }

    private func act(_ action: BotAction) {
        guard let bot, let mac else { return }
        run { try await mac.bots.control(bot.id, action) }
    }

    private func delete() {
        guard let bot, let mac else { return }
        run { try await mac.bots.delete(bot.id) }
    }

    /// Does it, then closes the sheet; a failure stays here to be read.
    private func run(_ work: @escaping () async throws -> Void) {
        isBusy = true
        Task {
            do {
                try await work()
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            isBusy = false
        }
    }
}

/// One of a bot's projects: when it learned it, what it wrote about it, and the command that shows
/// how the project stands.
private struct BotProjectPage: View {
    let mac: AppModel
    let botID: String
    let project: String
    /// Kept with the rest of the bot's page when you tap Done there.
    @Binding var command: String
    @State private var isAsking = false
    @State private var asked = false
    @State private var problem: String?

    private var bot: Bot? { mac.bots.bot(botID) }
    private var learned: Date? { bot?.learned[project] }

    var body: some View {
        Form {
            Section {
                LabeledContent("Learned", value: learned.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Not Yet")
                Button(learned == nil ? "Learn It" : "Learn It Again", systemImage: "book") { learn() }
                    .disabled(isAsking || asked)
                    .accessibilityIdentifier("bot-learn")
            } footer: {
                Text(asked ? "Asked. It tells you in its chat what it knows, and asks what it couldn't find."
                     : "It studies the project and writes what it knows, then tells you in its chat and asks what it couldn't find. This is work like any other, and uses your plan.")
            }
            if learned != nil, let bot, let key = BotProject.keys(bot.projects)[project] {
                let place = "\(bot.folder)/projects/\(key)/"
                Section {
                    NavigationLink("Map") { BotFileEditor(mac: mac, title: "Map", path: place + BotProject.map) }
                    NavigationLink("Playbook") { BotFileEditor(mac: mac, title: "Playbook", path: place + BotProject.playbook) }
                    NavigationLink("Calendar") { BotFileEditor(mac: mac, title: "Calendar", path: place + BotProject.calendar) }
                } header: {
                    Text("What It Wrote")
                } footer: {
                    Text("The map is what the project is and how it works. The playbook is how things were done, when to act, and how you decide. The calendar is what's coming. They're yours to correct.")
                }
            }
            Section {
                TextField("~/project/status.sh", text: $command, axis: .vertical)
                    .font(.system(.footnote, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...4)
                    .accessibilityIdentifier("bot-status")
            } header: {
                Text("Status Command")
            } footer: {
                Text("One command that only looks, and prints how the project stands. The Mac runs it before each of the bot's wake-ups and whenever the bot checks, so it starts from what is true now. The bot can propose one in its chat for you to approve. A change here is kept when you tap Done on the bot's page.")
            }
        }
        .navigationTitle((project as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn't Do That", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func learn() {
        isAsking = true
        Task {
            do {
                try await mac.bots.learn(botID, project: project)
                asked = true
            } catch {
                problem = error.localizedDescription
            }
            isAsking = false
        }
    }
}

/// Choosing the folders a bot is hired for: the ones already chosen, suggestions (where your
/// terminals are open now, then the Mac's git projects), and the Mac's Desktop to pick from, with
/// any folder under your home a few taps further in.
private struct BotProjectPicker: View {
    let mac: AppModel
    @Binding var chosen: [String]
    /// The folders on the Mac's Desktop. Nil until they've been read.
    @State private var desktop: [FileEntry]?
    @State private var problem: String?
    /// The folder being looked into.
    @State private var browsing: String?

    private var home: String { mac.hello?.home ?? "~" }

    /// Where work is happening on this Mac, the likeliest first: the folders of the spaces open in
    /// Perla, then its git projects, newest first. A bot's own folder isn't a project.
    private var suggestions: [String] {
        let open = (mac.herdr.store?.layout.spaces ?? []).map { $0.liveFolder.isEmpty ? $0.folder : $0.liveFolder }
        let projects = mac.projects.sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }.map(\.path)
        var seen = Set(chosen)
        return (open + projects).filter { path in
            path != home && !path.isEmpty && !path.contains("/Perla/bots") && seen.insert(path).inserted
        }.prefix(8).map { $0 }
    }

    var body: some View {
        List {
            if !chosen.isEmpty {
                Section("Chosen") {
                    ForEach(chosen, id: \.self) { BotFolderRow(path: $0, home: home, chosen: $chosen, browsing: nil) }
                }
            }
            if !suggestions.isEmpty {
                Section {
                    ForEach(suggestions, id: \.self) { BotFolderRow(path: $0, home: home, chosen: $chosen, browsing: nil) }
                } header: {
                    Text("Suggestions")
                } footer: {
                    Text("Where your terminals are open now, and the git projects on \(mac.displayName).")
                }
            }
            Section {
                if let desktop {
                    ForEach(desktop) { BotFolderRow(path: $0.path, home: home, chosen: $chosen, browsing: $browsing) }
                    if desktop.isEmpty { Text("No folders on the Desktop.").foregroundStyle(.secondary) }
                } else if let problem {
                    Text(problem).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            } header: {
                Text("Desktop")
            } footer: {
                Text("Tap a folder to choose it. The arrow looks inside it.")
            }
            Section {
                Button("Browse Your Home Folder", systemImage: "house") { browsing = home }
            }
        }
        .navigationTitle("Projects")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $browsing) { BotFolderBrowser(mac: mac, path: $0, chosen: $chosen) }
        .task {
            if mac.projects.isEmpty { await mac.refreshProjects() }
            do {
                desktop = try await BotFolderBrowser.folders(in: "~/Desktop", on: mac)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// A folder to tick for a bot. Its arrow, when it has one, looks inside it.
private struct BotFolderRow: View {
    let path: String
    let home: String
    @Binding var chosen: [String]
    /// Where to say which folder to look into. Nil for a row that's only ticked.
    let browsing: Binding<String?>?

    var body: some View {
        let isChosen = chosen.contains(path)
        HStack(spacing: 4) {
            Button {
                if isChosen { chosen.removeAll { $0 == path } } else { chosen.append(path) }
            } label: {
                HStack {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    VStack(alignment: .leading, spacing: 2) {
                        Text((path as NSString).lastPathComponent).foregroundStyle(.primary)
                        Text(path.replacingOccurrences(of: home, with: "~"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
            .accessibilityIdentifier("bot-folder")
            if let browsing {
                Button("Look Inside \((path as NSString).lastPathComponent)", systemImage: "chevron.forward") { browsing.wrappedValue = path }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 44, minHeight: 36)
                    .accessibilityIdentifier("bot-folder-open")
            }
        }
    }
}

/// The folders inside a folder on the Mac, to choose one or go further in.
private struct BotFolderBrowser: View {
    let mac: AppModel
    let path: String
    @Binding var chosen: [String]
    @State private var folders: [FileEntry]?
    @State private var problem: String?
    @State private var browsing: String?

    private var home: String { mac.hello?.home ?? "~" }

    /// The folders in a folder on the Mac, without the hidden ones.
    static func folders(in path: String, on mac: AppModel) async throws -> [FileEntry] {
        guard case .files(let entries) = try await mac.connection.request(.fileList(path: path), timeout: 30) else {
            throw AgentFailure("Unexpected reply from the Mac")
        }
        return entries.filter { $0.isDirectory && !$0.name.hasPrefix(".") }
    }

    var body: some View {
        List {
            if path != home {
                Section {
                    BotFolderRow(path: path, home: home, chosen: $chosen, browsing: nil)
                } header: {
                    Text("This Folder")
                }
            }
            Section {
                if let folders {
                    ForEach(folders) { BotFolderRow(path: $0.path, home: home, chosen: $chosen, browsing: $browsing) }
                    if folders.isEmpty { Text("No folders in here.").foregroundStyle(.secondary) }
                } else if let problem {
                    Text(problem).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            } header: {
                if path != home { Text("Inside") }
            }
        }
        .navigationTitle(path == home ? "Home" : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $browsing) { BotFolderBrowser(mac: mac, path: $0, chosen: $chosen) }
        .task {
            do { folders = try await Self.folders(in: path, on: mac) } catch { problem = error.localizedDescription }
        }
    }
}

/// One of a bot's text files, to read and change.
private struct BotFileEditor: View {
    let mac: AppModel
    let title: String
    let path: String

    @State private var text = ""
    @State private var saved: String?
    @State private var problem: String?

    var body: some View {
        Group {
            if saved == nil, problem == nil {
                ProgressView()
            } else if let problem, saved == nil {
                ContentUnavailableView("Couldn't Open It", systemImage: "doc.questionmark", description: Text(problem))
            } else {
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .padding(.horizontal, 12)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(saved == nil || text == saved)
            }
        }
        .task {
            do {
                guard case .file(let file) = try await mac.connection.request(.fileRead(path: path)) else { return }
                text = file.text
                saved = file.text
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func save() {
        let text = text
        Task {
            if await mac.perform(.fileWrite(path: path, content: text)) != nil { saved = text }
        }
    }
}

/// A folder of a bot's, such as its journal: years, then months, then days.
private struct BotFolderList: View {
    let mac: AppModel
    let title: String
    let path: String

    @State private var entries: [FileEntry]?

    var body: some View {
        List {
            // Newest first: this year, this month, today.
            ForEach((entries ?? []).reversed(), id: \.path) { entry in
                NavigationLink {
                    if entry.isDirectory {
                        BotFolderList(mac: mac, title: entry.name, path: entry.path)
                    } else {
                        BotFileEditor(mac: mac, title: entry.name, path: entry.path)
                    }
                } label: {
                    Label(entry.name, systemImage: entry.isDirectory ? "folder" : "doc.text")
                }
            }
        }
        .overlay {
            if entries == nil {
                ProgressView()
            } else if entries?.isEmpty == true {
                ContentUnavailableView("Nothing Here Yet", systemImage: "book.closed",
                                       description: Text("It writes here as it does things worth remembering."))
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if case .files(let list)? = await mac.quietly(.fileList(path: path)) { entries = list } else { entries = [] }
        }
    }
}
