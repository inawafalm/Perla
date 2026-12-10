import PerlaKit
import QuickLook
import SwiftUI

// The chat with a bot, laid out as Messages lays out a conversation: its face and name at the top,
// your words in blue on the right and its words in gray on the left, the time between stretches of
// talk, and the field at the bottom with audio recording in it. Voice works as an audio message does
// there: tap the waveform and it records at once, stop it to listen, add to it, send it or drop it,
// or hold the waveform, talk, and let go to send. A note in a bubble has its real shape, plays and
// pauses, follows a finger along it, and its Play button held offers the speed; its words are behind a button under it. Everything is the system's own
// (a scroll view, the navigation bar, a bar in the safe area), so it sits right on every screen,
// around an iPhone Duo's side bar and fold included.

struct BotChatScreen: View {
    @Environment(AppModel.self) private var mac
    @Environment(HerdrNavigator.self) private var nav
    let botID: String

    /// What you've sent that the Mac hasn't confirmed yet.
    @AppStorage("perla.modernSessions") private var modern = true
    @State private var atBottom = true
    @State private var sending: [Outgoing] = []
    /// Voice notes that are on this phone, by message.
    @State private var voices: [String: URL] = [:]
    /// Pictures that are on this phone, by message.
    @State private var pictures: [String: URL] = [:]
    /// Their shapes, by message: drawn while recording, or read from the sound.
    @State private var shapes: [String: [CGFloat]] = [:]
    /// The waveform is being held: letting go sends what was said.
    @State private var isHolding = false
    /// A finger is down on the waveform: this is what decides, a moment later, that it's a hold.
    @State private var press: Task<Void, Never>?
    @State private var classicDraft = ""
    private func draft(for bot: Bot) -> Binding<String> {
        guard modern else { return $classicDraft }
        let key = BotEntry(mac: mac, bot: bot).draftKey
        let drafts = HerdrDrafts.shared
        return Binding(get: { drafts[key].text }, set: { drafts[key].text = $0 })
    }
    @State private var recorder = BotRecorder()
    @State private var problem: String?
    @State private var showsInfo = false
    @AppStorage(BotVoice.speaksKey) private var speaksReplies = false
    @FocusState private var isTyping: Bool
    /// Where the chat is scrolled to: its end, until you scroll away, and again when something new is said.
    @State private var position = ScrollPosition(idType: String.self)
    /// The last line and the bot's state when the reader left the end. What's new waits until
    /// they're back, so nothing moves under their eyes.
    @State private var held: (line: String, state: BotState)?

    /// Something of yours on its way to the Mac.
    private struct Outgoing: Identifiable {
        let id = UUID().uuidString
        var text: String
        var voice: Double?
        var samples: [CGFloat] = []
        let date = Date()
    }

    var body: some View {
        Group {
            if let bot = mac.bots.bot(botID) {
                chat(bot)
            } else {
                // Just opened, the Mac hasn't listed its bots yet.
                ChatWaiting(patience: mac.state == .connected ? 3 : 8) {
                    ContentUnavailableView("This Bot Is Gone", systemImage: "person.slash",
                                           description: Text("It was deleted, or \(mac.displayName) hasn't answered yet."))
                }
            }
        }
        .messagesLook()
    }

    private func chat(_ bot: Bot) -> some View {
        let shown = lines(bot)
        let introductory = modern && shown.isEmpty && mac.bots.complete.contains(botID)
            && bot.state != .working && bot.state != .needsYou
        return conversation(bot, shown: shown, introductory: introductory)
    }

    /// Adds the messages before the oldest one. Nil when nothing is further back.
    private var older: (() async -> Bool)? {
        guard mac.bots.chats[botID] != nil, !mac.bots.complete.contains(botID) else { return nil }
        let bots = mac.bots, id = botID
        return {
            let first = bots.chats[id]?.first?.id
            await bots.loadOlder(id)
            return bots.chats[id]?.first?.id != first
        }
    }

    @ViewBuilder private func introduction(_ bot: Bot) -> some View {
        VStack(spacing: 10) {
            BotAvatar(name: bot.name, size: 60)
            Text(bot.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if !bot.about.isEmpty {
                Text(verbatim: bot.about).font(.body).foregroundStyle(.secondary)
            }
            if !bot.projectNames.isEmpty {
                Label(bot.projectNames.joined(separator: ", "), systemImage: "folder")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Button("Agent details") { showsInfo = true }.buttonStyle(.bordered)
        }
        .multilineTextAlignment(.center).frame(maxWidth: 420).padding(20)
        .frame(maxWidth: .infinity)
    }

    /// What the bot is doing now, under the last line.
    @ViewBuilder private func stateRow(_ bot: Bot, state: BotState) -> some View {
        if state == .working {
            if modern {
                // Its brain's mark turning, with what it's doing when its terminal says.
                let terminal = bot.terminal.flatMap { mac.herdr.store?.terminals[$0] }
                let task = terminal?.task.flatMap { $0.isEmpty ? nil : $0 }
                AgentWorkingLine(provider: terminal?.provider ?? SessionProvider(command: bot.brain), label: task ?? "Thinking",
                                 since: terminal?.statusSince,
                                 action: task == nil ? nil : { if let address = bot.terminal { nav.push(.terminal(macID: mac.macID, address: address)) } })
                    .id("typing")
            } else { TypingBubble().id("typing") }
        } else if state == .needsYou, let terminal = bot.terminal {
            // It stopped on a question only its terminal can take.
            if modern {
                Button {
                    nav.push(.terminal(macID: mac.macID, address: terminal))
                } label: {
                    Label("Review in terminal", systemImage: "exclamationmark.bubble")
                }
                .buttonStyle(.bordered).padding(.vertical, 10).id("stuck")
            } else {
                VStack(spacing: 4) {
                    Text("\(bot.name) is waiting on a question in its terminal.")
                    Button("Open Terminal") { nav.push(.terminal(macID: mac.macID, address: terminal)) }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 10)
                .id("stuck")
            }
        }
    }

    @ViewBuilder private func scroll(_ bot: Bot, shown: [BotLine], introductory: Bool) -> some View {
        if modern {
            let last = held.flatMap { held in shown.lastIndex { $0.id == held.line } } ?? shown.count - 1
            ChatScroller(centersShort: introductory, loadOlder: older, atLatest: $atBottom, position: $position) {
                stateRow(bot, state: held?.state ?? bot.state).padding(.horizontal, 16).chatRow()
                ForEach(shown.prefix(last + 1).reversed()) { line in
                    BotLineView(line: line, modern: true, voice: voices[line.id], picture: pictures[line.id],
                                answer: { await answer(line.message, $0) }) { said in speak(said) }
                        .padding(.horizontal, 16)
                        .chatRow()
                }
                if introductory { introduction(bot).chatRow() }
            }
            .overlay(alignment: .bottom) {
                if !atBottom {
                    ChatLatestButton(unseen: held.map { $0.line != shown.last?.id } ?? false) {
                        held = nil
                        toEnd()
                    }
                }
            }
            .animation(.snappy(duration: 0.2), value: atBottom)
            .onChange(of: atBottom) { _, latest in
                held = latest ? nil : shown.last.map { ($0.id, bot.state) }
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if mac.bots.chats[botID] != nil, !mac.bots.complete.contains(botID) {
                        EarlierMessagesButton { await mac.bots.loadOlder(botID) }
                    }
                    ForEach(shown) { line in
                        BotLineView(line: line, modern: false, voice: voices[line.id], picture: pictures[line.id],
                                    answer: { await answer(line.message, $0) }) { said in speak(said) }
                            .id(line.id)
                    }
                    stateRow(bot, state: bot.state)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }
            .scrollPosition($position)
            .defaultScrollAnchor(.bottom)
        }
    }

    private func conversation(_ bot: Bot, shown: [BotLine], introductory: Bool) -> some View {
        scroll(bot, shown: shown, introductory: introductory)
        .scrollDismissesKeyboard(.interactively)
        .background(modern ? ModernSurface.canvas : Color(.systemBackground))
        // The newest word stays in view as the chat grows and as the keyboard comes up. Its end is
        // asked for, not a line in it, so it holds when what was just said hasn't been laid out yet.
        .onChange(of: shown.last?.id) { if !modern || atBottom { toEnd() } }
        .onChange(of: bot.state) { if !modern || atBottom { toEnd() } }
        .onChange(of: recorder.phase) { toEnd() }
        .onChange(of: isTyping) { _, typing in if typing { toEnd() } }
        .safeAreaBar(edge: .bottom) {
            compose(bot)
        }
        .toolbarBackgroundVisibility(modern ? .visible : .automatic, for: .navigationBar, .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                // Its face and name: its page is behind them, as a contact's is in Messages.
                Button { showsInfo = true } label: {
                    if modern {
                        VStack(spacing: 1) {
                            HStack(spacing: 4) {
                                Text(bot.name).font(.headline)
                                Image(systemName: "chevron.down").font(.caption2)
                            }
                            HStack(spacing: 4) {
                                if let provider = SessionProvider(command: bot.brain) {
                                    Image("provider-" + provider.rawValue).resizable().scaledToFit().frame(width: 12, height: 12)
                                }
                                Text(SessionProvider(command: bot.brain)?.name ?? bot.brain)
                                if bot.access == .readOnly { Image(systemName: "lock") }
                            }.font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1)
                    } else {
                        VStack(spacing: 1) {
                            BotAvatar(name: bot.name, size: 26)
                            HStack(spacing: 2) {
                                Text(bot.name).font(.caption2).foregroundStyle(.primary)
                                if bot.access == .readOnly {
                                    Image(systemName: "lock.fill").font(.caption2).imageScale(.small).foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.forward").font(.caption2).imageScale(.small).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(bot.name), \(bot.state.label)\(bot.access == .readOnly ? ", read only" : "")")
                .accessibilityHint("Shows its page")
                .accessibilityIdentifier("bot-title")
            }
            if mac.bots.hasCalls, !modern {
                ToolbarItem(placement: .topBarTrailing) {
                    // Speech to speech: the same bot, on the phone.
                    Button("Call", systemImage: "phone") {
                        isTyping = false
                        Task { await BotCall.shared.start(bot, on: mac) }
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("bot-call-button")
                }
            }
            ToolbarItem(placement: .topBarTrailing) { menu(bot) }
        }
        .sheet(isPresented: $showsInfo) { BotEditor(bot: bot).environment(mac).environment(nav).messagesLook() }
        .alert("Couldn't Send That", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
        .task(id: mac.state == .connected) {
            mac.bots.open = botID
            await mac.bots.load(botID)
        }
        .task(id: mac.bots.chats[botID]?.count) { await fetchVoices() }
        .onDisappear {
            if mac.bots.open == botID { mac.bots.open = nil }
            recorder.cancel()
            BotVoice.shared.stop()
            BotAudioPlayer.shared.stop()
        }
    }

    private func toEnd() {
        withAnimation(.snappy) {
            if modern { position.scrollToLatest() } else { position.scrollTo(edge: .bottom) }
        }
    }

    private func menu(_ bot: Bot) -> some View {
        Menu("More", systemImage: "ellipsis") {
            if modern { ModernAgentPin(entry: BotEntry(mac: mac, bot: bot)) }
            SessionModePicker(modern: $modern)
            Toggle("Read Answers Aloud", systemImage: "speaker.wave.2", isOn: $speaksReplies)
            if let terminal = bot.terminal {
                Button("Open Its Terminal", systemImage: "apple.terminal") {
                    nav.push(.terminal(macID: mac.macID, address: terminal))
                }
            }
            if bot.state == .working {
                Button("Stop What It's Doing", systemImage: "stop.circle") {
                    nav.run { try await mac.bots.control(botID, .interrupt) }
                }
            }
            Button(modern ? "Agent details" : "Info", systemImage: "info.circle") { showsInfo = true }
        }
        .tint(.primary)
        .accessibilityIdentifier("bot-menu")
    }

    // MARK: The field

    /// The name the recording goes by in the player while it's listened to before sending.
    private static let draftNote = "draft-note"

    /// The bar at the bottom: the field with the waveform in it, the recording while one is being
    /// made, or the recording to listen to before it's sent.
    @ViewBuilder private func compose(_ bot: Bot) -> some View {
        if modern, recorder.phase == .idle { grokCompose(bot) } else { messagesCompose(bot) }
    }

    /// Grok's message box: the words on top; under them the projects it works in, then a voice note,
    /// a call, or send.
    private func grokCompose(_ bot: Bot) -> some View {
        let draft = draft(for: bot)
        let empty = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return GrokComposer(text: draft, placeholder: "Ask " + bot.name, focus: $isTyping, onSubmit: { sendText(draft) }) {
            if let project = bot.projectNames.first {
                GrokChip(title: bot.projectNames.count > 1 ? "\(project) +\(bot.projectNames.count - 1)" : project,
                         image: Image(systemName: "folder"))
                    .accessibilityLabel("Works in " + bot.projectNames.formatted(.list(type: .and)))
            }
        } trailing: {
            if empty {
                recordControl
                if mac.bots.hasCalls {
                    GrokSpeakButton {
                        isTyping = false
                        Task { await BotCall.shared.start(bot, on: mac) }
                    }
                }
            } else {
                GrokSendButton(enabled: true) { sendText(draft) }.accessibilityIdentifier("bot-send")
            }
        }
        .padding(.bottom, 6)
    }

    private func messagesCompose(_ bot: Bot) -> some View {
        let phase = recorder.phase
        let draft = draft(for: bot)
        let empty = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                if phase != .idle {
                    // Where Messages puts it: outside the field, at its start.
                    Button("Cancel", systemImage: "xmark") { dropRecording() }
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 38, height: 38)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityIdentifier("bot-record-cancel")
                        .transition(.scale.combined(with: .opacity))
                }
                HStack(alignment: .bottom, spacing: 6) {
                    switch phase {
                    case .idle:
                        TextField(modern ? "Message " + bot.name : "Message", text: draft, axis: .vertical)
                            .lineLimit(1...6)
                            .focused($isTyping)
                            .padding(.vertical, 8)
                            .accessibilityIdentifier("bot-field")
                            .returnSends(draft) { sendText(draft) }
                    case .recording:
                        // What's being said, in red, the newest at the end.
                        Waveform(samples: recorder.samples, tint: .red.opacity(0.3), played: .red, isLive: true)
                            .frame(height: 38)
                        length(recorder.seconds).foregroundStyle(.red)
                    case .review:
                        review
                    }
                    if phase == .review || (phase == .idle && !empty) {
                        sendButton { phase == .review ? sendRecording() : sendText(draft) }
                    } else {
                        recordControl
                    }
                }
                .padding(.leading, phase == .review ? 4 : 14)
                .padding(.trailing, 4)
                .frame(minHeight: 38)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .animation(.snappy, value: phase)
        .sensoryFeedback(.impact, trigger: phase == .recording)
    }

    /// The recording, stopped: play it, see how far along it is, or add to it.
    @ViewBuilder
    private var review: some View {
        let player = BotAudioPlayer.shared
        let loaded = player.current == Self.draftNote
        Button(loaded && player.isPlaying ? "Pause" : "Play", systemImage: loaded && player.isPlaying ? "pause.fill" : "play.fill") {
            if let take = recorder.take { player.toggle(Self.draftNote, at: take) }
        }
        .labelStyle(.iconOnly)
        .font(.body)
        .foregroundStyle(.primary)
        .frame(width: 36, height: 38)
        .accessibilityIdentifier("bot-record-play")
        Waveform(samples: recorder.shape, progress: loaded ? player.progress : 0, tint: .secondary.opacity(0.45), played: .primary)
            .frame(height: 38)
        length(loaded ? player.time : recorder.seconds).foregroundStyle(.secondary)
        Button("Add to Recording", systemImage: "plus") { record() }
            .labelStyle(.iconOnly)
            .font(.body.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(width: 32, height: 38)
            .accessibilityIdentifier("bot-record-add")
    }

    private func length(_ seconds: Double) -> some View {
        Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
            .font(.subheadline)
            .monospacedDigit()
            .frame(height: 38)
    }

    /// The waveform at the end of the field. A tap starts recording, and then it's the stop button;
    /// held, it records for as long as it's held and sends when let go. It stays the one view through
    /// all of that, and follows the finger itself, so the hold isn't lost when the field around it changes.
    private var recordControl: some View {
        let recording = recorder.phase == .recording
        let stops = recording && !isHolding
        let tap = {
            if recorder.phase == .recording { stopRecording() } else if recorder.phase == .idle { record() }
        }
        return Image(systemName: stops ? "stop.circle.fill" : modern ? "mic" : "waveform")
            .font(stops ? .title : .body.weight(.medium))
            .foregroundStyle(recording ? .red : .secondary)
            .frame(width: 36, height: 38)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard press == nil else { return }
                    // Still down after a moment, it's a hold.
                    press = Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        guard !Task.isCancelled, recorder.phase == .idle else { return }
                        isHolding = true
                        record()
                    }
                }
                .onEnded { touch in
                    press?.cancel()
                    press = nil
                    if isHolding {
                        isHolding = false
                        sendRecording()
                    } else if abs(touch.translation.width) < 30, abs(touch.translation.height) < 30 {
                        tap()
                    }
                })
            .accessibilityElement()
            .accessibilityLabel(recording ? "Stop" : "Record Audio")
            .accessibilityHint(recording ? "" : "Touch and hold to record and send when you let go")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, tap)
            .accessibilityIdentifier(recording ? "bot-stop" : "bot-record")
    }

    private func sendButton(_ action: @escaping () -> Void) -> some View {
        Button("Send", systemImage: "arrow.up.circle.fill", action: action)
            .labelStyle(.iconOnly)
            .font(.title)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .blue)
            .frame(minWidth: 36, minHeight: 36)
            .accessibilityIdentifier("bot-send")
    }

    // MARK: Sending

    private func sendText(_ draft: Binding<String>) {
        let text = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft.wrappedValue = ""
        let outgoing = Outgoing(text: text)
        sending.append(outgoing)
        // What you say shows at once, wherever you were reading.
        if modern { held = nil; toEnd() }
        Task {
            do {
                _ = try await mac.bots.send(botID, text: text)
            } catch {
                problem = error.localizedDescription
                let next = draft.wrappedValue
                draft.wrappedValue = next.isEmpty ? text : text + "\n" + next
            }
            sending.removeAll { $0.id == outgoing.id }
        }
    }

    /// Starts recording, or adds to the recording that was stopped.
    private func record() {
        isTyping = false
        Task {
            do {
                try await recorder.start()
            } catch {
                isHolding = false
                problem = error.localizedDescription
            }
        }
    }

    /// Stops, and leaves the recording in the field to listen to before it's sent.
    private func stopRecording() {
        isHolding = false
        Task { await recorder.stop() }
    }

    private func dropRecording() {
        isHolding = false
        if BotAudioPlayer.shared.current == Self.draftNote { BotAudioPlayer.shared.stop() }
        recorder.cancel()
    }

    /// A voice note goes with its words. The phone writes them down itself; the Mac does it again
    /// through your voice provider when it has one, which hears other languages better, and says
    /// so when neither made out any.
    private func sendRecording() {
        if BotAudioPlayer.shared.current == Self.draftNote { BotAudioPlayer.shared.stop() }
        Task {
            guard let note = await recorder.finish() else { return }
            let outgoing = Outgoing(text: "", voice: note.seconds, samples: note.samples)
            sending.append(outgoing)
            do {
                let said = (try? await BotVoice.transcribe(note.url)) ?? ""
                let message = try await mac.bots.send(botID, text: said, voice: (try Data(contentsOf: note.url), note.seconds))
                BotVoice.keep(note.url, samples: note.samples, as: message.id)
                shapes[message.id] = note.samples
                voices[message.id] = BotVoice.file(message.id)
            } catch {
                problem = error.localizedDescription
            }
            try? FileManager.default.removeItem(at: note.url)
            sending.removeAll { $0.id == outgoing.id }
        }
    }

    /// Your tap on one of a question's answers. False when it didn't reach the Mac, so the buttons come back.
    private func answer(_ question: BotMessage, _ choice: String) async -> Bool {
        do {
            try await mac.bots.answer(botID, question: question.id, choice: choice)
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    private func speak(_ message: BotMessage) {
        if message.from == .bot { BotVoice.shared.say(message, in: mac.bots) } else { BotVoice.shared.speak(message.text) }
    }

    /// Voice notes from the bot or another device, or from before this phone's cache was cleared,
    /// come from the Mac; a note with no shape yet gets it from its sound. The newest first: they're
    /// the ones on screen.
    private func fetchVoices() async {
        for message in (mac.bots.chats[botID] ?? []).reversed() where message.image != nil && pictures[message.id] == nil {
            if let url = await mac.bots.picture(message) { pictures[message.id] = url }
        }
        for message in (mac.bots.chats[botID] ?? []).reversed() where message.voice != nil {
            if voices[message.id] == nil, let url = await mac.bots.voice(message) { voices[message.id] = url }
            guard shapes[message.id] == nil else { continue }
            if let saved = BotVoice.savedShape(message.id) {
                shapes[message.id] = saved
            } else if let url = voices[message.id], let read = await Task.detached(operation: { BotVoice.shape(of: url) }).value {
                BotVoice.keepShape(read, as: message.id)
                shapes[message.id] = read
            }
        }
    }

    // MARK: Lines

    /// The chat as it's drawn: what the Mac has, then what's still on its way there, each knowing
    /// whether a time goes over it and whether it ends a run from the same side.
    private func lines(_ bot: Bot) -> [BotLine] {
        let chat = mac.bots.chats[botID] ?? []
        // The Mac's copy can arrive a moment before the send finishes; don't show both.
        let waiting = sending.filter { pending in
            !chat.contains { $0.from == .you && $0.date >= pending.date.addingTimeInterval(-2)
                && (pending.voice != nil ? $0.voice != nil : $0.text == pending.text) }
        }
        let all = chat.map { BotLine(message: $0, samples: shapes[$0.id] ?? []) }
            + waiting.map { BotLine(message: BotMessage(id: $0.id, bot: botID, from: .you, text: $0.text, date: $0.date, voice: $0.voice),
                                    samples: $0.samples, isSending: true) }
        var lines = all
        let lastOfYours = lines.lastIndex { $0.message.from == .you }
        let answered = Set(chat.compactMap(\.answers))
        // What you wrote yourself, as against an answer you tapped, which is for its own question only.
        let lastWritten = lines.lastIndex { $0.message.from == .you && $0.message.answers == nil }
        for index in lines.indices {
            let message = lines[index].message
            let before = index > 0 ? lines[index - 1].message : nil
            let after = index + 1 < lines.count ? lines[index + 1].message : nil
            // A time over the first line, and wherever the talk paused for an hour.
            lines[index].showsTime = before.map { message.date.timeIntervalSince($0.date) > 3600 } ?? true
            lines[index].startsRun = lines[index].showsTime || before?.from != message.from
            lines[index].endsRun = after.map { $0.from != message.from || $0.date.timeIntervalSince(message.date) > 3600 } ?? true
            // Under the last thing you said, when nothing has come after it.
            lines[index].showsDelivery = index == lastOfYours && index == lines.count - 1
            // A question keeps its buttons until it's answered. Writing back answers a plain one;
            // a command waits for a tap, since only a tap can run it.
            if message.from == .bot, message.choices != nil, !answered.contains(message.id) {
                lines[index].isOpen = message.command != nil || !(lastWritten.map { $0 > index } ?? false)
            }
        }
        return lines
    }
}

/// One line of the chat, with what drawing it needs to know about its neighbors.
private struct BotLine: Identifiable {
    var message: BotMessage
    /// A voice note's shape.
    var samples: [CGFloat]
    var isSending = false
    var showsTime = false
    var startsRun = true
    var endsRun = true
    var showsDelivery = false
    /// A question still waiting for your answer: its buttons show.
    var isOpen = false
    var id: String { message.id }
}

/// A line as Messages draws one: a bubble on its side, the time over it when the talk paused, and
/// "Delivered" under the last thing you said.
private struct BotLineView: View {
    let line: BotLine
    let modern: Bool
    /// The voice note's file, once it's on this phone.
    let voice: URL?
    /// The picture's file, once it's on this phone.
    let picture: URL?
    /// Your tap on one of a question's answers. False when it didn't go through.
    let answer: (String) async -> Bool
    let speak: (BotMessage) -> Void
    /// A voice note's words are shown: they're hidden until asked for.
    @State private var showsWords = false
    /// An answer was tapped and is on its way to the Mac.
    @State private var isAnswering = false

    var body: some View {
        let message = line.message
        VStack(spacing: 0) {
            if line.showsTime {
                Text(Self.time(message.date))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
            }
            if message.from == .perla {
                // Perla's own word, such as why a message didn't arrive: a note, not a bubble.
                Text(message.text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 8)
            } else if modern, message.from == .bot, message.voice == nil {
                VStack(alignment: .leading, spacing: 10) {
                    if message.image != nil { BotPicture(url: picture) }
                    if !message.text.isEmpty {
                        SessionMarkdown(source: message.text)
                            .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text } }
                    }
                    question(message)
                    if !message.text.isEmpty { GrokReplyActions(text: message.text) { speak(message) }.padding(.top, -6) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            } else {
                let mine = message.from == .you
                HStack(spacing: 0) {
                    if mine { Spacer(minLength: 56) }
                    VStack(alignment: .leading, spacing: 4) {
                        if message.image != nil { BotPicture(url: picture) }
                        if message.voice != nil || !message.text.isEmpty { bubble(message, mine: mine) }
                    }
                    if !mine { Spacer(minLength: 56) }
                }
                .padding(.top, line.startsRun ? 8 : 2)
                if message.from == .bot, message.choices != nil {
                    VStack(alignment: .leading, spacing: 10) { question(message) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                        .padding(.trailing, 56)
                }
                if line.showsDelivery || line.isSending {
                    Text(line.isSending ? "Sending…" : "Delivered")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 6)
                        .padding(.top, 3)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// What a question adds under its words: the command a yes would run, exactly as it will run,
    /// and a button for each answer while it's still yours to give.
    @ViewBuilder private func question(_ message: BotMessage) -> some View {
        if let command = message.command {
            VStack(alignment: .leading, spacing: 6) {
                Text("Wants to run")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(command)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("bot-command")
        }
        if line.isOpen, let choices = message.choices {
            // Side by side when they fit, one under the other when they don't.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { answers(choices) }
                VStack(alignment: .leading, spacing: 8) { answers(choices) }
            }
            .disabled(isAnswering)
        }
    }

    /// The first answer is the one the question leans to, so it's the filled one.
    @ViewBuilder private func answers(_ choices: [String]) -> some View {
        ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
            Group {
                if index == 0 {
                    Button(choice) { pick(choice) }.buttonStyle(.borderedProminent)
                } else {
                    Button(choice) { pick(choice) }.buttonStyle(.bordered)
                }
            }
            .buttonBorderShape(.capsule)
            .lineLimit(1)
            .accessibilityIdentifier("bot-answer-\(index)")
        }
    }

    /// The buttons wait while the answer goes to the Mac, and come back if it didn't get there.
    private func pick(_ choice: String) {
        isAnswering = true
        Task { if await !answer(choice) { isAnswering = false } }
    }

    private func bubble(_ message: BotMessage, mine: Bool) -> some View {
        let modernText = modern && mine && message.voice == nil
        return VStack(alignment: .leading, spacing: 6) {
            if let seconds = message.voice {
                VoiceNote(id: message.id, seconds: seconds, samples: line.samples, url: voice, mine: mine)
            }
            if message.voice != nil, !message.text.isEmpty {
                // What was said stays out of the way until it's asked for, then sits under the note
                // and no wider than it.
                Button(showsWords ? "Hide Transcript" : "Show Transcript") {
                    withAnimation(.snappy) { showsWords.toggle() }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.plain)
                .opacity(0.75)
                .accessibilityIdentifier("bot-transcript")
                if showsWords {
                    Text(message.text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: VoiceNote.width, alignment: .leading)
                        .textSelection(.enabled)
                }
            } else if !message.text.isEmpty {
                Text(message.text).textSelection(.enabled)
            }
        }
        .padding(.horizontal, modernText ? 14 : 13)
        .padding(.vertical, modernText ? 10 : 8)
        .foregroundStyle(mine && !modernText ? Color.white : Color.primary)
        .background {
            if modernText {
                RoundedRectangle(cornerRadius: 18).fill(ModernSurface.userBubble)
            } else {
                BubbleShape(mine: mine, hasTail: line.endsRun).fill(mine ? Color.blue : Color(.systemGray5))
            }
        }
        .opacity(line.isSending ? 0.6 : 1)
        .contextMenu {
            if !message.text.isEmpty {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                Button("Read Aloud", systemImage: "speaker.wave.2") { speak(message) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(mine ? "You" : "It") said: \(message.text.isEmpty ? "a voice note" : message.text)")
    }

    /// "Today 14:21", "Monday 09:03", "12 Nov 2026 at 18:40", as Messages writes the time over a stretch of talk.
    static func time(_ date: Date) -> AttributedString {
        let calendar = Calendar.current
        let clock = date.formatted(date: .omitted, time: .shortened)
        let day: String
        if calendar.isDateInToday(date) {
            day = "Today"
        } else if calendar.isDateInYesterday(date) {
            day = "Yesterday"
        } else if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 6 {
            day = date.formatted(.dateTime.weekday(.wide))
        } else {
            day = date.formatted(date: .abbreviated, time: .omitted)
        }
        var text = AttributedString(day + " ")
        text.font = .caption2.weight(.semibold)
        return text + AttributedString(clock)
    }
}

/// A picture in the chat, as Messages shows one: rounded, no bubble, and opened full size with a tap.
private struct BotPicture: View {
    /// Its file on this phone, once it's here.
    let url: URL?
    @State private var image: UIImage?
    @State private var shown: URL?

    var body: some View {
        Group {
            if let image {
                Button { shown = url } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 260, maxHeight: 340, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Picture")
            } else {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color(.systemGray5))
                    .frame(width: 200, height: 150)
                    .overlay { ProgressView() }
            }
        }
        .accessibilityIdentifier("bot-picture")
        .quickLookPreview($shown)
        .task(id: url) {
            guard let url else { return }
            // Made ready off the main thread, at the size it's drawn.
            image = await Task.detached { UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 780, height: 1020)) ?? UIImage(contentsOfFile: url.path) }.value
        }
    }
}

/// A bubble: rounded all round, with a tail at its bottom outer corner when it ends a run.
private struct BubbleShape: Shape {
    var mine: Bool
    var hasTail: Bool

    func path(in rect: CGRect) -> Path {
        let path = Path(roundedRect: rect, cornerRadius: min(18, rect.height / 2), style: .continuous)
        guard hasTail else { return path }
        // Mirrored for the other side.
        let edge = mine ? rect.maxX : rect.minX
        let out: CGFloat = mine ? 1 : -1
        var tail = Path()
        tail.move(to: CGPoint(x: edge - out * 9, y: rect.maxY - 15))
        tail.addQuadCurve(to: CGPoint(x: edge + out * 6, y: rect.maxY), control: CGPoint(x: edge - out * 1, y: rect.maxY - 3))
        tail.addQuadCurve(to: CGPoint(x: edge - out * 14, y: rect.maxY - 3), control: CGPoint(x: edge - out * 4, y: rect.maxY + 1))
        tail.closeSubpath()
        // Joined, not added: drawn the other way round, an added tail would cut a hole where it overlaps.
        return path.union(tail)
    }
}

/// "…" in a gray bubble while the bot works, as when someone is typing.
private struct TypingBubble: View {
    var body: some View {
        HStack {
            Image(systemName: "ellipsis")
                .font(.title2)
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.systemGray5), in: BubbleShape(mine: false, hasTail: true))
            Spacer()
        }
        .padding(.top, 8)
        .accessibilityLabel("Working")
    }
}

/// A voice note in a bubble, as Messages draws an audio message: Play, its shape filling as it plays,
/// and how long it is. A finger along the shape moves through it; Play held offers the speed.
private struct VoiceNote: View {
    let id: String
    let seconds: Double
    let samples: [CGFloat]
    let url: URL?
    let mine: Bool
    private var player: BotAudioPlayer { .shared }

    private static let shapeWidth: CGFloat = 150
    /// The whole of it, which its words under it keep to.
    static let width: CGFloat = 32 + 8 + shapeWidth + 8 + 36

    var body: some View {
        let loaded = player.current == id
        let playing = loaded && player.isPlaying
        HStack(spacing: 8) {
            Menu {
                Picker("Speed", selection: Bindable(player).rate) {
                    ForEach(BotAudioPlayer.rates, id: \.self) { rate in
                        Text("\(rate.formatted())x").tag(rate)
                    }
                }
            } label: {
                Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 32, height: 36)
                    .contentShape(.rect)
            } primaryAction: {
                if let url { player.toggle(id, at: url) }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .disabled(url == nil)
            .accessibilityHint("Touch and hold for the speed")
            Waveform(samples: samples, progress: loaded ? player.progress : 0,
                     tint: mine ? .white.opacity(0.45) : .primary.opacity(0.3), played: mine ? .white : .primary)
                .frame(width: Self.shapeWidth, height: 28)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 6)
                    .onChanged { drag in if let url { player.seek(id, at: url, to: drag.location.x / Self.shapeWidth) } }
                    .onEnded { _ in player.resume(id) })
            Text(Duration.seconds(loaded ? player.time : seconds).formatted(.time(pattern: .minuteSecond)))
                .font(.caption)
                .monospacedDigit()
                .frame(width: 36, alignment: .trailing)
        }
    }
}

/// A recording's shape: thin bars, as many as fit, each as tall as that stretch is loud, the played
/// part in its own color. Before the shape is known it's a line of dots.
struct Waveform: View {
    let samples: [CGFloat]
    var progress: Double = 0
    let tint: Color
    let played: Color
    /// A recording being made: the newest sound stays at the end as it grows, all of it drawn as played.
    var isLive = false

    private static let bar: CGFloat = 2.5
    private static let gap: CGFloat = 2

    var body: some View {
        Canvas { context, size in
            let count = max(Int((size.width + Self.gap) / (Self.bar + Self.gap)), 1)
            let levels = isLive ? Self.newest(samples, count) : Self.fitted(samples, to: count)
            for (index, level) in levels.enumerated() {
                let height = max(Self.bar, min(size.height, 28) * level)
                let frame = CGRect(x: CGFloat(index) * (Self.bar + Self.gap), y: (size.height - height) / 2, width: Self.bar, height: height)
                let isPlayed = isLive ? level > 0 : Double(index) + 0.5 < progress * Double(count)
                context.fill(Path(roundedRect: frame, cornerRadius: Self.bar / 2), with: .color(isPlayed ? played : tint))
            }
        }
        .accessibilityHidden(true)
    }

    /// A level is loudness in decibels, which draws speech as a wall. Drawn by its swing instead,
    /// as a waveform is, a loud word stands over a soft one and a pause is a dot.
    private static func swing(_ level: CGFloat) -> CGFloat {
        pow(10, (level - 1) * 2.5)
    }

    private static func height(_ level: CGFloat, of loudest: CGFloat) -> CGFloat {
        min(swing(level) / swing(loudest), 1)
    }

    /// The whole shape in this many bars, the loudest of it as tall as there's room for.
    private static func fitted(_ samples: [CGFloat], to count: Int) -> [CGFloat] {
        guard !samples.isEmpty else { return Array(repeating: 0, count: count) }
        let loudest = max(samples.max() ?? 1, 0.4)
        return (0..<count).map { bar in
            let from = bar * samples.count / count
            let to = max((bar + 1) * samples.count / count, from + 1)
            return height(samples[from..<min(to, samples.count)].max() ?? 0, of: loudest)
        }
    }

    /// The last this many samples, at the end, with dots before them until there are enough.
    private static func newest(_ samples: [CGFloat], _ count: Int) -> [CGFloat] {
        let recent = samples.suffix(count).map { max(height($0, of: 0.85), 0.06) }
        return Array(repeating: 0, count: count - recent.count) + recent
    }
}

struct EarlierMessagesButton: View {
    let load: () async -> Void
    @State private var loading = false

    var body: some View {
        Button {
            guard !loading else { return }
            loading = true
            Task { await load(); loading = false }
        } label: {
            HStack(spacing: 7) {
                if loading { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.up") }
                Text(loading ? "Loading…" : "Earlier messages")
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 8).frame(minHeight: 32)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .overlay { Capsule().strokeBorder(Color(.separator)).allowsHitTesting(false) }
        .disabled(loading)
        .frame(maxWidth: .infinity).padding(.vertical, 6)
    }
}
