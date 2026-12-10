import PerlaKit
import SwiftUI

struct SessionModePicker: View {
    @Binding var modern: Bool
    var body: some View {
        Picker("App layout", selection: $modern) {
            Label("Classic", systemImage: "terminal").tag(false)
            Label("Modern", systemImage: "bubble.left").tag(true)
        }
    }
}

/// Multiline chat fields keep Return for line breaks. This control dismisses the keyboard.
struct ComposerDismissButton: View {
    let focus: FocusState<Bool>.Binding

    var body: some View {
        if focus.wrappedValue {
            Button("Dismiss keyboard", systemImage: "keyboard.chevron.compact.down") {
                focus.wrappedValue = false
            }
            .labelStyle(.iconOnly)
            .font(.body).foregroundStyle(.secondary)
            .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            .accessibilityIdentifier("dismiss-composer-keyboard")
        }
    }
}

struct SessionMark: View {
    let provider: SessionProvider?
    @ScaledMetric(relativeTo: .body) private var size = 19.0
    var body: some View {
        Group {
            if let provider {
                Image("provider-" + provider.rawValue).resizable().scaledToFit()
            } else {
                Image(systemName: "apple.terminal").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(provider?.name ?? "Terminal")
    }
}

struct SessionNewChatMenu: View {
    let mac: AppModel
    let start: (AgentProgram) -> Void

    var body: some View {
        Menu {
            if mac.agentPrograms.isEmpty {
                Text("No agents available")
            } else {
                HerdrAgentChoices(mac: mac, start: start)
            }
        } label: {
            Label("New chat", systemImage: "square.and.pencil")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
    }
}

struct ModernSession: View {
    @Environment(AppModel.self) private var mac
    @Environment(HerdrNavigator.self) private var nav
    @Environment(HerdrAnswers.self) private var answers
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scene
    let store: HerdrStore
    let terminal: HerdrTerminal
    let classic: () -> Void
    @State private var dictation = HerdrDictation()
    @State private var beforeDictation = ""
    @State private var pendingAttachments = 0
    @State private var waitingForWords = false
    @State private var reviewing = false
    @State private var approvalDetent: PresentationDetent = .large
    @State private var actionProblem: String?
    @State private var sending = false
    @State private var atLatest = true
    @State private var position = ScrollPosition(edge: .top)
    /// Whether the agent was working when the reader left the end; its row waits there with the rest.
    @State private var heldWorking: Bool?
    @State private var activityDetail: SessionTimeline.Row?
    /// Finished turns whose steps you opened.
    @State private var openTurns: Set<String> = []
    @FocusState private var focused: Bool

    private var place: HerdrPlace { .terminal(macID: mac.macID, address: terminal.address) }
    private var botID: String? { terminal.labels["perla.bot"] }
    private var canReadHistory: Bool {
        guard terminal.provider != nil, !terminal.address.contains("/"), terminal.foregroundPID != nil,
              let version = mac.hello?.agentVersion else { return false }
        return version.compare("0.7.0", options: .numeric) != .orderedAscending
    }
    /// The conversation, kept between visits. A new program in the terminal is a new conversation.
    private var chat: SessionChat {
        SessionChats.chat(chatKey, provider: terminal.provider)
    }
    private var chatKey: String {
        "\(draftKey)#\(terminal.foregroundPID ?? 0)#\(terminal.provider?.rawValue ?? "")"
    }
    private var working: Bool { heldWorking ?? (terminal.status == .working) }
    /// Nil when nothing is further back.
    private var older: (() async -> Bool)? {
        if let id = botID {
            guard !mac.bots.complete.contains(id), !botMessages.isEmpty else { return nil }
            let bots = mac.bots
            return {
                let first = bots.chats[id]?.first?.id
                await bots.loadOlder(id)
                return bots.chats[id]?.first?.id != first
            }
        }
        let chat = chat
        guard chat.hasOlder else { return nil }
        return { await chat.loadOlder { try await page($0, older: $1) } }
    }
    private var botMessages: [BotMessage] { botID.flatMap { mac.bots.chats[$0] } ?? [] }
    private var draft: Binding<String> {
        let key = HerdrDrafts.key(store, terminal.address)
        return Binding(get: { HerdrDrafts.shared[key].text }, set: { HerdrDrafts.shared[key].text = $0 })
    }

    var body: some View {
        let chat = chat
        let timeline = chat.timeline
        ChatScroller(spacing: 18, loadOlder: older, atLatest: $atLatest, position: $position) {
            if let problem = chat.problem {
                Text(problem).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16).chatRow()
            }
            if working {
                // What it's doing now, under the rest: the step going on, else its own words for it.
                Group {
                    if let tool = timeline.latestTool, tool.result == nil {
                        AgentWorkingLine(provider: terminal.provider, label: SessionStep(tool).sentence,
                                         since: tool.item.timestamp ?? terminal.statusSince) { activityDetail = tool }
                            .accessibilityHint("Shows what it's running")
                    } else {
                        AgentWorkingLine(provider: terminal.provider, label: terminal.task.flatMap { $0.isEmpty ? nil : $0 } ?? "Thinking",
                                         since: terminal.statusSince)
                    }
                }
                .padding(.horizontal, 16).chatRow()
            }
            if botID != nil {
                ForEach(botMessages.reversed()) { message in
                    messageView(message.text, mine: message.from == .you, note: message.from == .perla)
                        .padding(.horizontal, 16).chatRow()
                }
            } else {
                ForEach(turnRows(timeline).reversed()) { row in
                    turnRow(row, timeline: timeline)
                        .padding(.horizontal, 16).chatRow()
                }
            }
        }
        .opacity(botID == nil && timeline.rows.isEmpty && !working ? 0 : 1)
        .animation(.easeOut(duration: 0.18), value: timeline.rows.isEmpty)
        .overlay {
            if botID == nil, timeline.rows.isEmpty {
                if terminal.provider != nil, canReadHistory, !chat.loaded || chat.hasOlder {
                    ChatLoading()
                } else {
                    VStack { emptyConversation }.padding(.horizontal, 16)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if !atLatest {
                ChatLatestButton(unseen: chat.unseen) {
                    chat.setReading(false)
                    withAnimation(.snappy) { position.scrollToLatest() }
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: atLatest)
        .onChange(of: atLatest) { _, latest in
            heldWorking = latest ? nil : terminal.status == .working
            chat.setReading(!latest)
        }
        // A reader near the end stays with it as more is said.
        .onChange(of: timeline.rows.count) { if atLatest { position.scrollToLatest() } }
        .onChange(of: botMessages.last?.id) { if atLatest { position.scrollToLatest() } }
        .onAppear { SessionChats.opened(chatKey); chat.setReading(false) }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if botID != nil || terminal.provider != nil || terminal.status == .blocked {
                controls
            }
        }
        .task(id: "\(store.generation)-\(store.isConnected)-\(scene == .active)-\(mac.state == .connected)-\(canReadHistory)") {
            guard store.isConnected, scene == .active else { return }
            if let id = botID { await mac.bots.load(id); return }
            await follow()
        }
        .onDisappear { dictation.cancel() }
        .onChange(of: dictation.transcript) { _, words in
            if !words.isEmpty { draft.wrappedValue = HerdrDrafts.joined(beforeDictation, words) }
        }
        .sheet(item: $activityDetail) { selected in
            let row = timeline.rows.first(where: { $0.id == selected.id }) ?? selected
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(verbatim: row.item.text)
                        if let output = row.result {
                            Divider()
                            Text(output.isError ? "Error" : "Output").font(.headline)
                            Text(verbatim: output.text.isEmpty ? "No output" : output.text)
                        }
                    }.font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle(row.item.toolName ?? "Activity").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { activityDetail = nil } }
            }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $reviewing) {
            NavigationStack {
                if let prompt = answers.prompts[place] {
                    approvalReview(prompt)
                }
            }
            .presentationDetents([.medium, .large], selection: $approvalDetent)
            .presentationDragIndicator(.visible)
            .preferredColorScheme(scheme)
            .tint(.primary)
        }
        .onChange(of: answers.prompts[place]) { _, prompt in
            if prompt != nil { waitingForWords = false } else { reviewing = false }
        }
        .onChange(of: terminal.status) { _, status in
            if status != .blocked { waitingForWords = false; reviewing = false }
        }
        .background(ModernSurface.canvas)
        .toolbarBackground(ModernSurface.canvas, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
    }

    @ViewBuilder private var emptyConversation: some View {
        if let provider = terminal.provider {
            if let version = mac.hello?.agentVersion, version.compare("0.7.0", options: .numeric) == .orderedAscending {
                ContentUnavailableView("Update the Mac agent", systemImage: "laptopcomputer",
                    description: Text("Version 0.7.0 or later can show this conversation."))
                Button("Open terminal", systemImage: "terminal", action: classic)
            } else if !chat.hasFile, chat.loaded {
                ContentUnavailableView("Chat with \(provider.name)", systemImage: "bubble.left.and.bubble.right",
                    description: Text("Messages appear here when the agent writes its conversation history."))
                Button("Open terminal", systemImage: "terminal", action: classic)
            } else {
                ContentUnavailableView("Chat with \(provider.name)", systemImage: "bubble.left.and.bubble.right")
            }
        } else {
            ContentUnavailableView {
                Label("Shell terminal", systemImage: "terminal")
            } description: {
                Text("Start a new chat in this workspace to talk to an agent.")
            } actions: {
                Button("Open terminal", action: classic)
            }
        }
    }

    // MARK: Turns

    /// A line of the conversation: your message, the "Worked for" line, a step or words of the
    /// agent's, or its answer.
    private struct TurnRow: Identifiable {
        enum Kind { case user, header, part, answer }
        let id: String
        let kind: Kind
        let turn: SessionTurn
        /// Part of the turn the agent is working on now.
        let live: Bool
        var group: SessionTimeline.Group?
    }

    /// The turns as rows, oldest first. A finished turn shows its answer under "Worked for …", its
    /// steps folded behind that line; the turn going on shows everything as it comes.
    private func turnRows(_ timeline: SessionTimeline) -> [TurnRow] {
        let turns = SessionTurn.turns(timeline)
        var rows: [TurnRow] = []
        for (i, turn) in turns.enumerated() {
            let live = working && i == turns.count - 1
            if let user = turn.user { rows.append(TurnRow(id: "u" + user.id, kind: .user, turn: turn, live: live, group: user)) }
            let answer = live ? nil : turn.answer
            // Nothing to fold when it only talked, or when there's no answer to stand for the rest.
            let folds = turn.hasWork && answer != nil
            if turn.hasWork { rows.append(TurnRow(id: "h" + turn.id, kind: .header, turn: turn, live: live)) }
            if !folds || openTurns.contains(turn.id) {
                for group in turn.groups where group.id != answer?.id {
                    rows.append(TurnRow(id: "p" + group.id, kind: .part, turn: turn, live: live, group: group))
                }
            }
            if let answer { rows.append(TurnRow(id: "a" + answer.id, kind: .answer, turn: turn, live: live, group: answer)) }
        }
        return rows
    }

    @ViewBuilder private func turnRow(_ row: TurnRow, timeline: SessionTimeline) -> some View {
        let live = row.live
        switch row.kind {
        case .user:
            if let group = row.group { messageView(timeline.rows[group.range.lowerBound].item.text, mine: true, note: false) }
        case .header:
            SessionTurnHeader(live: live, since: row.turn.start ?? terminal.statusSince, duration: row.turn.duration,
                              steps: row.turn.toolCount,
                              open: Binding(get: { openTurns.contains(row.turn.id) },
                                            set: { if $0 { openTurns.insert(row.turn.id) } else { openTurns.remove(row.turn.id) } }))
        case .part:
            if let group = row.group {
                let item = timeline.rows[group.range.lowerBound].item
                if group.isActivity {
                    SessionStepGroup(rows: timeline.rows[group.range], live: live) { activityDetail = $0 }
                } else {
                    messageView(item.text, mine: item.kind == .user, note: item.kind == .system, answer: false)
                }
            }
        case .answer:
            if let group = row.group {
                VStack(alignment: .leading, spacing: 8) {
                    messageView(timeline.rows[group.range.lowerBound].item.text, mine: false, note: false, answer: true)
                    if !row.turn.edited.isEmpty { SessionFilesChanged(files: row.turn.edited) }
                }
            }
        }
    }

    @ViewBuilder private func messageView(_ text: String, mine: Bool, note: Bool, answer: Bool = true) -> some View {
        if mine {
            Text(verbatim: text).textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(ModernSurface.userBubble, in: .rect(cornerRadius: 18))
                .padding(.leading, 36).frame(maxWidth: .infinity, alignment: .trailing)
        } else if note {
            Text(verbatim: text).font(.footnote).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                SessionMarkdown(source: text)
                // Copy and share are for answers, not the words it says between steps.
                if answer { GrokReplyActions(text: text) }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if terminal.status == .blocked, !answers.isSent(place) {
                if let prompt = answers.prompts[place] {
                    Button {
                        actionProblem = nil
                        focused = false
                        approvalDetent = prompt.context != nil || prompt.choices.count > 2 || typeSize.isAccessibilitySize
                            || chat.timeline.proposedPlan != nil ? .large : .medium
                        reviewing = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "hand.raised")
                            Text("Review request").font(.body.weight(.semibold))
                            Spacer()
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                        }
                        .padding(.horizontal, 16).frame(minHeight: 48).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                    .accessibilityLabel("Review request, " + (prompt.question ?? "Approval needed"))
                    .accessibilityHint("Show the command and available responses")
                } else {
                    Button("Review in Classic", systemImage: "hand.raised", action: classic)
                }
            }
            if let actionProblem, !reviewing { Text(actionProblem).foregroundStyle(.red).font(.footnote) }
            if case .failed(let message) = dictation.state { Text(message).font(.footnote).foregroundStyle(.red) }
            if pendingAttachments > 0 { ProgressView("Adding attachment…").font(.caption) }
            if !attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(attachments) { attachment in
                            HStack(spacing: 6) {
                                if let image = attachment.thumbnail {
                                    Image(uiImage: image).resizable().scaledToFill().frame(width: 32, height: 32).clipped()
                                } else {
                                    Label(attachment.name, systemImage: "doc").lineLimit(1)
                                }
                                Button("Remove attachment", systemImage: "xmark.circle.fill") {
                                    HerdrDrafts.shared.remove(attachment, from: draftKey)
                                }.labelStyle(.iconOnly).frame(minWidth: 36, minHeight: 36)
                            }
                            .font(.caption).padding(.horizontal, 8)
                            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 10))
                        }
                    }
                }
            }
            if terminal.status != .blocked || waitingForWords { messageComposer }
        }
        .frame(maxWidth: 740).padding(.horizontal, 12).padding(.bottom, 5)
    }

    /// Grok's message box: the words on top; under them what to add, where it runs, and talk, stop or send.
    private var messageComposer: some View {
        GrokComposer(text: draft, placeholder: botID != nil || terminal.provider != nil ? "Ask Anything" : "Command",
                     focus: $focused, onSubmit: send) {
            if botID == nil, terminal.status != .blocked {
                ChatAttachmentsMenu(store: store, address: terminal.address, pending: $pendingAttachments, problem: $actionProblem)
                    .frame(width: 36, height: 36).background(GrokStyle.chip, in: .circle)
                    .disabled(!store.isConnected || !terminal.isLive)
            }
            // The project it runs in, a tap away: where Grok has its mode.
            if let space = store.layout.place(of: terminal.address)?.space {
                Button { nav.push(.space(macID: mac.macID, spaceID: space.id)) } label: {
                    GrokChip(title: space.displayName, image: Image(systemName: "folder"))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Project, " + space.displayName)
            }
        } trailing: {
            ComposerDismissButton(focus: $focused)
            if botID == nil, dictation.isActive || (terminal.status != .working && terminal.status != .blocked && draft.wrappedValue.isEmpty && attachments.isEmpty) {
                Button {
                    Task {
                        if dictation.isActive { await dictation.stop() }
                        else { beforeDictation = draft.wrappedValue; await dictation.start() }
                    }
                } label: {
                    Label(dictation.isActive ? "Stop dictation" : "Dictate", systemImage: dictation.isActive ? "stop.circle" : "mic")
                        .labelStyle(.iconOnly).font(.system(size: 17))
                        .foregroundStyle(dictation.isActive ? .red : .primary)
                        .frame(width: 36, height: 36).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!store.isConnected || !terminal.isLive)
            } else if terminal.status != .working || !draft.wrappedValue.isEmpty {
                GrokSendButton(enabled: canSend, action: send)
            }
            if terminal.status == .working {
                GrokStopButton(enabled: store.isConnected) {
                    Task { do { try await store.interrupt(terminal.address) } catch { actionProblem = error.localizedDescription } }
                }
            }
        }
        .padding(.horizontal, -10)
    }

    private var draftKey: String { HerdrDrafts.key(store, terminal.address) }
    private var attachments: [HerdrDrafts.Attachment] { HerdrDrafts.shared[draftKey].attachments }

    private var canSend: Bool {
        !sending && store.isConnected && terminal.isLive && (terminal.status != .blocked || waitingForWords)
            && pendingAttachments == 0 && HerdrDrafts.shared[draftKey].ready
    }

    private func approvalReview(_ prompt: HerdrPrompt) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(prompt.question ?? "Review request").font(.title3.weight(.semibold))
                // A plan reads better whole, as Markdown, than as the end of it the screen has room for.
                if let plan = chat.timeline.proposedPlan {
                    SessionMarkdown(source: plan)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
                } else if let context = prompt.context {
                    Text(verbatim: context).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
                }
                VStack(spacing: 8) {
                    ForEach(prompt.choices) { choice in
                        Button {
                            Task {
                                do {
                                    try await answers.answer(choice, at: place, expected: prompt)
                                    reviewing = false
                                    if choice.asksForWords { waitingForWords = true; focused = true }
                                } catch { actionProblem = error.localizedDescription }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(choice.shortTitle).font(.body.weight(.medium))
                                    if let detail = choice.detail {
                                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.forward").font(.footnote).foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            .background(ModernSurface.inset, in: .rect(cornerRadius: 14))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).disabled(answers.isSent(place))
                    }
                }
                if prompt.refusal != nil {
                    HerdrRefusalField(place: place, prompt: prompt) { reviewing = false }
                }
                if let actionProblem { Text(actionProblem).font(.footnote).foregroundStyle(.red) }
            }
            .padding(20)
        }
        .background(ModernSurface.canvas)
        .navigationTitle("Approval").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Close", systemImage: "xmark") { reviewing = false } }
    }

    private func send() {
        guard canSend else { return }
        let key = draftKey
        let current = HerdrDrafts.shared[key]
        let text = current.message
        let sentIDs = Set(current.attachments.map(\.id))
        sending = true
        actionProblem = nil
        // The box empties at once, as in Messages. Dictation would fill it again, so it stops.
        if dictation.isActive { dictation.cancel() }
        HerdrDrafts.shared[key].text = ""
        HerdrDrafts.shared[key].attachments.removeAll { sentIDs.contains($0.id) }
        Task {
            defer { sending = false }
            do {
                if let id = botID { _ = try await mac.bots.send(id, text: text) }
                else { try await store.compose(text, to: terminal.address, force: terminal.status == .blocked && waitingForWords) }
                waitingForWords = false
                // The keyboard can finish an autocorrection just after Send ("manythings" → "many
                // things") and put the sent words back; those go, anything new stays.
                if Self.sameWords(HerdrDrafts.shared[key].text, current.text) { HerdrDrafts.shared[key].text = "" }
                chat.setReading(false)
                withAnimation(.snappy) { position.scrollToLatest() }
            } catch {
                // Not sent: the words come back, unless something new was written meanwhile.
                let draft = HerdrDrafts.shared[key]
                if draft.text.isEmpty || Self.sameWords(draft.text, current.text) { HerdrDrafts.shared[key].text = current.text }
                let lost = current.attachments.filter { item in !draft.attachments.contains { $0.id == item.id } }
                HerdrDrafts.shared[key].attachments.insert(contentsOf: lost, at: 0)
                actionProblem = error.localizedDescription
            }
        }
    }

    /// The same words once spaces, punctuation and case are set aside.
    private static func sameWords(_ a: String, _ b: String) -> Bool {
        let letters: (String) -> String = { String($0.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init)) }
        let x = letters(a)
        return !x.isEmpty && x == letters(b)
    }

    private func page(_ cursor: SessionCursor?, older: Bool) async throws -> SessionPage? {
        guard canReadHistory, let provider = terminal.provider, let pid = terminal.foregroundPID else { return nil }
        let response = try await mac.connection.request(.sessionHistory(provider: provider, pid: pid, hint: terminal.sessionHint, cursor: cursor, older: older))
        if case .sessionHistory(let page) = response { return page }
        throw AgentFailure("This Mac couldn't read the session.")
    }

    private func follow() async {
        let chat = chat
        while !Task.isCancelled {
            do {
                try await chat.refresh { try await page($0, older: $1) }
            } catch {
                if Task.isCancelled { return }
                chat.problem = error.localizedDescription
            }
            try? await Task.sleep(for: .seconds(store.terminals[terminal.address]?.status == .working ? 1 : 2))
        }
    }
}
