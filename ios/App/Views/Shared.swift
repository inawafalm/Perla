import PerlaKit
import SwiftUI

struct BannerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if model.pairing != nil, model.state != .connected {
                ConnectionPill(state: model.state)
            }
            if let message = model.banner {
                Label {
                    Text(message)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                }
                .font(.footnote)
                .padding(.horizontal)
                .padding(.vertical, 10)
                .glassEffect(in: .capsule)
                .contentShape(.capsule)
                .onTapGesture { model.banner = nil }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Dismisses this message")
                .frame(maxWidth: 520)
            }
        }
        .padding(.horizontal)
        .animation(.default, value: model.banner)
        .animation(.default, value: model.state)
    }
}

private struct ConnectionPill: View {
    @Environment(AppModel.self) private var model
    let state: ConnectionState

    var body: some View {
        Button {
            Task { await model.connect() }
        } label: {
            if state == .connecting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("Connecting to your Mac…")
                }
            } else {
                Label {
                    Text("Mac offline · Retry")
                } icon: {
                    Image(systemName: "network.slash")
                        .foregroundStyle(Theme.danger)
                }
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.primary)
        .buttonStyle(.glass)
    }
}

/// Permission request from Claude, with one-tap answers. Plain content, so it can be a List row
/// or sit on its own. Its buttons are styled so that a tap on one doesn't trigger the whole row.
struct ApprovalCard: View {
    @Environment(AppModel.self) private var model
    @Environment(Fleet.self) private var fleet
    let approval: Approval
    var showsSession = false
    var showsMac = false
    @State private var denyReason = ""
    @State private var isDenying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    heading
                    Spacer(minLength: 8)
                    toolName
                }
                VStack(alignment: .leading, spacing: 6) {
                    heading
                    toolName
                }
            }
            if showsSession {
                Button {
                    fleet.select(model)
                    model.openClaude(approval.session)
                } label: {
                    sessionLink
                        .font(.footnote)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Open session \(approval.session)")
            }
            Text(approval.summary)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    allowButton
                    denyButton
                    moreMenu { Image(systemName: "ellipsis").frame(minWidth: 30, maxHeight: .infinity) }
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) {
                    allowButton
                    denyButton
                    moreMenu {
                        Label("More options", systemImage: "ellipsis").frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .alert("Deny \(approval.toolName)?", isPresented: $isDenying) {
            TextField("Tell Claude why (optional)", text: $denyReason)
            Button("Deny", role: .destructive) {
                Task { await model.resolve(approval, .deny(reason: denyReason)) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var heading: some View {
        Label("Approval needed", systemImage: "exclamationmark.circle.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.warning)
    }

    private var toolName: some View {
        Label(approval.toolName, systemImage: ToolIcon.name(approval.toolName))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
    }

    /// One piece of text, so a long Mac or project name wraps as a sentence.
    private var sessionLink: Text {
        let project = model.claudeSessions.first { $0.name == approval.session }
            .map { URL(fileURLWithPath: $0.project).lastPathComponent } ?? approval.session
        let arrow = Text(Image(systemName: "arrow.up.right"))
        guard showsMac else { return Text("\(project) \(arrow)") }
        return Text("\(Image(systemName: "desktopcomputer")) \(model.displayName) · \(project) \(arrow)")
    }

    private var allowButton: some View {
        Button {
            Task { await model.resolve(approval, .allow) }
        } label: {
            Label("Allow", systemImage: "checkmark")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.borderedProminent)
    }

    private var denyButton: some View {
        Button {
            isDenying = true
        } label: {
            Label("Deny", systemImage: "xmark")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.bordered)
    }

    private func moreMenu(@ViewBuilder label: () -> some View) -> some View {
        Menu {
            Button("Answer in Terminal", systemImage: "terminal") {
                Task { await model.resolve(approval, .askInTerminal) }
            }
        } label: {
            label()
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("More options")
    }
}

/// SF Symbol for a Claude tool.
enum ToolIcon {
    static func name(_ tool: String) -> String {
        switch tool {
        case "Bash": "terminal"
        case "Edit", "MultiEdit", "Write", "NotebookEdit": "pencil"
        case "Read": "doc.text"
        case "Grep", "Glob": "magnifyingglass"
        case "WebFetch", "WebSearch": "globe"
        case "Task", "Agent": "person.2"
        case "TodoWrite": "checklist"
        default: "wrench.and.screwdriver"
        }
    }
}

extension Int64 {
    var byteString: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

extension TimeInterval {
    var durationString: String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = self > 86_400 ? [.day, .hour] : [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: self) ?? ""
    }
}

extension String {
    /// Replaces the Mac home folder with ~.
    func abbreviatingHome(_ home: String?) -> String {
        guard let home, hasPrefix(home) else { return self }
        return "~" + dropFirst(home.count)
    }
}
