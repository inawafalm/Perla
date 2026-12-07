import PerlaKit
import SwiftUI

/// The session's state in words. Colored only when it needs you.
struct ClaudeStatePill: View {
    let state: ClaudeState
    var pending = 0

    var body: some View {
        Group {
            switch state {
            case .waitingApproval:
                Text(pending > 1 ? "\(pending) approvals" : "Needs approval").foregroundStyle(Theme.warning)
            case .working: Text("Working").foregroundStyle(.secondary)
            case .starting: Text("Starting").foregroundStyle(.secondary)
            case .idle: Text("Ready").foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
    }
}

struct ClaudeSessionView: View {
    enum Mode: String, CaseIterable { case chat = "Chat", terminal = "Terminal" }

    @Environment(AppModel.self) private var model
    let name: String
    @State private var mode: Mode = .chat

    private var session: ClaudeSession? { model.claudeSessions.first { $0.name == name } }

    var body: some View {
        Group {
            switch mode {
            case .chat: ClaudeChatView(name: name)
            case .terminal: TerminalScreenBody(session: model.terminal(name))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if let session {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Changes", systemImage: "plusminus") { model.showChanges(in: session.project) }
                }
                ToolbarItem(placement: .topBarTrailing) { ClaudeStatePill(state: session.state) }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
    }
}

/// The raw terminal for a session, attaching while visible.
struct TerminalScreenBody: View {
    @Environment(AppModel.self) private var model
    let session: TerminalSession

    var body: some View {
        TerminalHost(session: session)
            .background(Theme.terminalBackground)
            .task(id: model.state) {
                if model.state == .connected, !session.isAttached { await session.attach() }
            }
    }
}

private struct ClaudeChatView: View {
    @Environment(AppModel.self) private var model
    let name: String
    @State private var draft = ""
    @State private var isSending = false

    private var items: [ChatItem] { model.transcripts[name] ?? [] }
    private var project: String? { model.claudeSessions.first { $0.name == name }?.project }
    private var approvals: [Approval] { model.approvals.filter { $0.session == name } }
    private var isWorking: Bool {
        guard let state = model.claudeSessions.first(where: { $0.name == name })?.state else { return false }
        return state == .working || state == .waitingApproval
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if items.isEmpty {
                    ContentUnavailableView("New conversation", systemImage: "sparkles",
                                           description: Text("Messages you send are typed into Claude on your Mac."))
                        .padding(.top, 60)
                }
                ForEach(items) { ChatRow(item: $0, project: project) }
                if isWorking {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Claude is working…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 10) {
                ForEach(approvals) { ApprovalCard(approval: $0) }
                composer
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .sensoryFeedback(.warning, trigger: approvals.count) { old, new in new > old }
        .task(id: model.state) {
            if model.state == .connected { await model.watchClaude(name) }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message Claude…", text: $draft, axis: .vertical)
                .lineLimit(1...8)
                .textFieldStyle(.roundedBorder)
            if isWorking {
                Button("Interrupt Claude", systemImage: "stop.fill") {
                    model.connection.notify(.claudeInterrupt(session: name))
                }
                .buttonStyle(.bordered)
            }
            Button("Send", systemImage: "arrow.up") {
                let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                isSending = true
                Task {
                    if await model.sendToClaude(name, text: text) { draft = "" }
                    isSending = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSending
    }
}

private struct ChatRow: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .body) private var markWidth = 22.0
    @ScaledMetric(relativeTo: .caption) private var toolIconWidth = 16.0
    let item: ChatItem
    let project: String?
    @State private var expanded = false

    /// File edits link to their diff in Repository.
    private var editedFile: String? {
        guard ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(item.toolName ?? ""),
              let project, item.text.hasPrefix(project + "/") else { return nil }
        return item.text
    }

    /// Lines up tool activity under the assistant's text.
    private var toolIndent: CGFloat { markWidth + 10 }

    var body: some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 48)
                Text(item.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 18))
            }
        case .assistant:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.tint)
                    .frame(width: markWidth)
                SessionMarkdown(source: item.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .toolUse:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: ToolIcon.name(item.toolName ?? ""))
                            .frame(width: toolIconWidth)
                        Text(item.toolName ?? "Tool").fontWeight(.semibold)
                        Text(item.text)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(expanded ? nil : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if let file = editedFile, let project {
                    Button("Diff", systemImage: "plusminus") {
                        Task { await model.showDiff(ofFile: file, in: project) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .accessibilityLabel("Show diff of \(URL(fileURLWithPath: file).lastPathComponent)")
                }
            }
            .padding(.leading, toolIndent)
        case .toolResult:
            Button {
                expanded.toggle()
            } label: {
                Text(item.text.isEmpty ? "(no output)" : item.text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(item.isError ? Theme.danger : Color.secondary)
                    .lineLimit(expanded ? nil : 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, toolIndent)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Collapse output" : "Expand output")
        case .system:
            Text(item.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

}
