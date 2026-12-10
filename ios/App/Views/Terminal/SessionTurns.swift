import PerlaKit
import SwiftUI

// What an agent did for one message, told the way ChatGPT's Codex chat tells it: "Worked for 2m 12s ›"
// over the answer, with the steps folded behind it; "Ran git status" and "Edited Fleet.swift" as plain
// gray lines; and while it works, its mark moving next to what it's doing now, as in Claude and Grok.

/// One message of yours and everything the agent did and said for it.
struct SessionTurn: Identifiable {
    let id: String
    /// Your message. Nil for the part of a turn whose start isn't loaded yet.
    var user: SessionTimeline.Group?
    var groups: [SessionTimeline.Group] = []
    var start: Date?
    var end: Date?
    var toolCount = 0
    var edited: [String] = []

    /// The answer: the agent's last words, when it ended on words.
    var answer: SessionTimeline.Group? {
        guard let last = groups.last, !last.isActivity else { return nil }
        return last
    }
    /// Whether there's anything to fold: steps, or words before the answer.
    var hasWork: Bool { toolCount > 0 }

    var duration: TimeInterval? {
        guard let start, let end, end > start else { return nil }
        return end.timeIntervalSince(start)
    }

    /// The turns of a conversation, oldest first.
    static func turns(_ timeline: SessionTimeline) -> [SessionTurn] {
        var turns: [SessionTurn] = []
        var edited = Set<String>()
        for group in timeline.groups {
            let first = timeline.rows[group.range.lowerBound]
            if first.item.kind == .user || turns.isEmpty {
                edited = []
                var turn = SessionTurn(id: group.id)
                if first.item.kind == .user { turn.user = group } else { turn.groups.append(group) }
                turn.start = first.item.timestamp
                turns.append(turn)
            } else {
                turns[turns.count - 1].groups.append(group)
            }
            let i = turns.count - 1
            for row in timeline.rows[group.range] {
                if let date = row.result?.timestamp ?? row.item.timestamp { turns[i].end = max(turns[i].end ?? date, date) }
                guard row.item.kind == .toolUse else { continue }
                turns[i].toolCount += 1
                let step = SessionStep(row)
                if step.kind == .edit, let file = step.object, edited.insert(file).inserted { turns[i].edited.append(file) }
            }
        }
        return turns
    }
}

/// A tool call in words: what kind of step it was, and on what.
struct SessionStep {
    enum Kind { case command, read, edit, create, search, web, agent, plan, ask, todo, skill, other }
    let kind: Kind
    let name: String
    /// The command, file or query, when there's one worth showing.
    let object: String?
    let failed: Bool
    let done: Bool

    init(_ row: SessionTimeline.Row) {
        let name = row.item.toolName ?? "Tool"
        self.name = name
        failed = row.item.isError || row.result?.isError == true
        done = row.result != nil
        let text = row.item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)
        let plain = line.flatMap { $0.hasPrefix("{") || $0 == name ? nil : $0 }
        let file = plain.map { ($0 as NSString).lastPathComponent }
        switch name.lowercased() {
        case "bash", "shell", "exec_command", "run_terminal_cmd", "local_shell", "bashoutput":
            kind = .command; object = plain
        case "read", "read_file", "view", "ls", "list_files", "list_dir":
            kind = .read; object = file
        case "edit", "multiedit", "apply_patch", "str_replace", "notebookedit", "edit_file", "search_replace":
            kind = .edit; object = file
        case "write", "create_file", "write_file":
            kind = .create; object = file
        case "grep", "glob", "search", "codebase_search", "file_search", "grep_search":
            kind = .search; object = plain
        case "webfetch", "websearch", "web_search", "fetch":
            kind = .web; object = plain.map { URL(string: $0)?.host() ?? $0 }
        case "task", "agent":
            kind = .agent; object = plain
        case "exitplanmode": kind = .plan; object = nil
        case "askuserquestion": kind = .ask; object = nil
        case "todowrite", "update_plan": kind = .todo; object = nil
        case "skill":
            kind = .skill
            if let input = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                object = input["skill"] as? String
            } else { object = plain }
        default:
            kind = .other; object = plain
        }
    }

    var symbol: String {
        if failed { return "exclamationmark.triangle" }
        switch kind {
        case .command: return "apple.terminal"
        case .read: return "doc.text"
        case .edit: return "pencil"
        case .create: return "doc.badge.plus"
        case .search: return "magnifyingglass"
        case .web: return "globe"
        case .agent: return "person.2"
        case .plan: return "list.bullet.clipboard"
        case .ask: return "questionmark.bubble"
        case .todo: return "checklist"
        case .skill: return "sparkles"
        case .other: return "wrench.and.screwdriver"
        }
    }

    /// "Ran", "Running": the step's verb, done or going on.
    var verb: String {
        switch kind {
        case .command: done ? "Ran" : "Running"
        case .read: done ? "Read" : "Reading"
        case .edit: done ? "Edited" : "Editing"
        case .create: done ? "Created" : "Creating"
        case .search: done ? "Searched for" : "Searching for"
        case .web: done ? "Looked at" : "Looking at"
        case .agent: done ? "Ran an agent:" : "Running an agent:"
        case .plan: "Proposed a plan"
        case .ask: "Asked you"
        case .todo: done ? "Updated the to-do list" : "Updating the to-do list"
        case .skill: "Used skill"
        case .other: done ? "Used" : "Using"
        }
    }

    /// What it was used on, or for a tool with nothing to show, its name.
    var shown: String? {
        switch kind {
        case .plan, .ask, .todo: nil
        case .other: object.map { Self.title(name) + " · " + $0 } ?? Self.title(name)
        default: object
        }
    }

    /// "Running npm test": the line under a working agent.
    var sentence: String {
        [verb, shown].compactMap { $0 }.joined(separator: " ")
    }

    /// An MCP tool's name the way people say it: "figma · get screenshot".
    static func title(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name }
        let parts = name.components(separatedBy: "__")
        guard parts.count >= 3 else { return name }
        return parts[1] + " · " + parts.dropFirst(2).joined(separator: " ").replacingOccurrences(of: "_", with: " ")
    }

    /// "Read 3 files, ran 2 commands and edited 1 file", for a fold of steps.
    static func summary(_ steps: [SessionStep]) -> String {
        var order: [Kind] = []
        var counts: [Kind: Int] = [:]
        for step in steps {
            if counts[step.kind] == nil { order.append(step.kind) }
            counts[step.kind, default: 0] += 1
        }
        let parts = order.map { kind -> String in
            let n = counts[kind] ?? 0
            switch kind {
            case .command: return n == 1 ? "ran a command" : "ran \(n) commands"
            case .read: return n == 1 ? "read a file" : "read \(n) files"
            case .edit: return n == 1 ? "edited a file" : "made \(n) edits"
            case .create: return n == 1 ? "created a file" : "created \(n) files"
            case .search: return n == 1 ? "searched" : "searched \(n) times"
            case .web: return n == 1 ? "looked at a page" : "looked at \(n) pages"
            case .agent: return n == 1 ? "ran an agent" : "ran \(n) agents"
            case .plan: return "proposed a plan"
            case .ask: return "asked you"
            case .todo: return "updated the to-do list"
            case .skill: return n == 1 ? "used a skill" : "used \(n) skills"
            case .other: return n == 1 ? "used a tool" : "used \(n) tools"
            }
        }
        let joined = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts.first ?? ""
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }
}

/// "Worked for 2m 12s ›" over a finished turn, opening its steps; "Working for 21s" over the one
/// going on. A hairline under it, as in ChatGPT, sets the work apart from the answer.
struct SessionTurnHeader: View {
    let live: Bool
    let since: Date?
    let duration: TimeInterval?
    let steps: Int
    @Binding var open: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if live {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(since.map { "Working for " + GrokThinking.elapsed(context.date.timeIntervalSince($0)) } ?? "Working")
                }
                .frame(minHeight: 28, alignment: .leading)
            } else {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { open.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(duration.map { "Worked for " + GrokThinking.elapsed($0) } ?? (steps == 1 ? "1 step" : "\(steps) steps"))
                        Image(systemName: "chevron.forward").font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(open ? "Showing \(steps) steps" : "Steps hidden")
                .accessibilityIdentifier("session-turn-header")
            }
            Divider()
        }
        .font(.subheadline).foregroundStyle(.secondary)
    }
}

/// One step, gray, with what it ran or touched in code type. Opens the input and the output.
struct SessionStepRow: View {
    let row: SessionTimeline.Row
    let open: (SessionTimeline.Row) -> Void

    var body: some View {
        let step = SessionStep(row)
        Button { open(row) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: step.symbol).font(.footnote).frame(width: 18)
                    .foregroundStyle(step.failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
                Text("\(step.verb)\(Text(verbatim: step.shown.map { " " + $0 } ?? "").font(step.kind == .command ? .footnote.monospaced() : .subheadline))")
                    .lineLimit(1).truncationMode(.middle)
                if step.failed { Text("failed").font(.caption.weight(.semibold)).foregroundStyle(.orange) }
                Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(minHeight: 32, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows what it ran and what came back")
    }
}

/// Steps in a row, as one line that opens: "Read 3 files and ran 2 commands ⌄". A single step is
/// just its own line.
struct SessionStepGroup: View {
    let rows: ArraySlice<SessionTimeline.Row>
    /// Open from the start: the steps of the work going on now.
    let live: Bool
    let open: (SessionTimeline.Row) -> Void
    @State private var expanded: Bool?

    var body: some View {
        // The step going on now is the working line's, under everything; it joins here once done.
        let steps = rows.filter { $0.item.kind == .toolUse && !(live && $0.result == nil) }
        if steps.count <= 1 {
            ForEach(steps) { SessionStepRow(row: $0, open: open) }
        } else {
            let shown = expanded ?? live
            let failed = steps.contains { SessionStep($0).failed }
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { expanded = !shown }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: failed ? "exclamationmark.triangle" : "square.stack.3d.up")
                            .font(.footnote).frame(width: 18)
                            .foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                            .accessibilityHidden(true)
                        Text(SessionStep.summary(steps.map(SessionStep.init))).lineLimit(2)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(shown ? 0 : -90)).accessibilityHidden(true)
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(minHeight: 36, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(shown ? "Expanded" : "Collapsed")
                if shown {
                    ForEach(steps) { SessionStepRow(row: $0, open: open) }
                }
            }
        }
    }
}

/// "2 files changed ›" under an answer: what the turn edited, a tap away.
struct SessionFilesChanged: View {
    let files: [String]
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc").font(.footnote).accessibilityHidden(true)
                Text(files.count == 1 ? "1 file changed" : "\(files.count) files changed")
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(GrokStyle.chip, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("session-files-changed")
        .sheet(isPresented: $shown) {
            NavigationStack {
                List(files, id: \.self) { file in
                    Label { Text(verbatim: file) } icon: { Image(systemName: "doc.text") }
                }
                .navigationTitle(files.count == 1 ? "1 file changed" : "\(files.count) files changed")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { shown = false } }
            }
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }
}

/// The line under a working agent: its mark moving, as Claude's spark does, and what it's doing now
/// with a light passing over the words, as ChatGPT's "Thinking" has, then for how long.
struct AgentWorkingLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let provider: SessionProvider?
    let label: String
    let since: Date?
    var action: (() -> Void)? = nil

    var body: some View {
        let row = HStack(spacing: 9) {
            AgentWorkingMark(provider: provider)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 6) {
                    ShimmerText(text: label, still: reduceMotion).lineLimit(1).truncationMode(.middle)
                    if let since {
                        Text(verbatim: GrokThinking.elapsed(context.date.timeIntervalSince(since)))
                            .monospacedDigit().foregroundStyle(.tertiary)
                    }
                }
            }
            if action != nil {
                Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .font(.subheadline)
        .frame(minHeight: 44, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agent-working")
        if let action {
            Button(action: action) { row }.buttonStyle(.plain)
        } else {
            row
        }
    }
}

/// The agent's own mark, hopping softly while it works; Grok's dots when the agent has no mark.
private struct AgentWorkingMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let provider: SessionProvider?

    var body: some View {
        Group {
            if let provider {
                Image("provider-" + provider.rawValue).resizable().renderingMode(.template).scaledToFit()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(provider == .claude ? AnyShapeStyle(Color(red: 0.85, green: 0.47, blue: 0.34)) : AnyShapeStyle(.primary))
                    .phaseAnimator(reduceMotion ? [0.0] : [0.0, 1.0, 0.0, 0.0]) { mark, phase in
                        mark.offset(y: -3 * phase).scaleEffect(x: 1 - 0.06 * phase, y: 1 + 0.06 * phase, anchor: .bottom)
                    } animation: { phase in phase == 1 ? .easeOut(duration: 0.22) : .easeIn(duration: 0.3) }
            } else {
                Image(systemName: "circle.grid.3x3.fill").font(.system(size: 11))
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Gray words with a light passing over them, left to right, again and again.
private struct ShimmerText: View {
    let text: String
    let still: Bool
    @State private var phase: CGFloat = -0.4

    var body: some View {
        Text(verbatim: text).foregroundStyle(.secondary)
            .overlay {
                if !still {
                    GeometryReader { box in
                        LinearGradient(colors: [.clear, .primary.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: max(box.size.width * 0.4, 40))
                            .offset(x: phase * box.size.width)
                    }
                    .mask { Text(verbatim: text) }
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard !still else { return }
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1.2 }
            }
    }
}
