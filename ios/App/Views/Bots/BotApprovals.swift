import PerlaKit
import SwiftUI

// Approvals: every question a bot is waiting on, from every bot on every Mac, in one list, so
// answering doesn't mean opening each chat. A bot doesn't stop for a question; this is where its
// questions wait for you.

/// One question that waits for you, with the bot that asked it and the Mac it lives on.
struct BotApproval: Identifiable {
    let mac: AppModel
    let bot: Bot
    let question: BotMessage
    var id: String { "\(mac.macID):\(question.id)" }
}

extension Fleet {
    /// What every bot waits on you for. The one that has waited longest comes first.
    var approvals: [BotApproval] {
        macs.flatMap { mac in mac.bots.list.flatMap { bot in bot.questions.map { BotApproval(mac: mac, bot: bot, question: $0) } } }
            .sorted { $0.question.date < $1.question.date }
    }
}

/// The toolbar's button for them, with how many wait on it.
struct BotApprovalsItem: ToolbarContent {
    let count: Int
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            // The count is the symbol itself. An iPhone Duo's side bar draws neither the system's badge
            // on a button nor a label made of views, only a plain symbol.
            Button("Approvals", systemImage: count > 0 ? "\(min(count, 50)).circle.fill" : "checklist", action: action)
                .tint(count > 0 ? .red : nil)
                .accessibilityIdentifier("bot-approvals")
                .accessibilityValue(count == 0 ? "None waiting" : "\(count) waiting")
        }
    }
}

struct BotApprovals: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @AppStorage("perla.modernSessions") private var modern = true
    /// Questions whose answer is on its way to the Mac.
    @State private var answering = Set<String>()
    @State private var problem: String?

    var body: some View {
        let waiting = fleet.approvals
        NavigationStack {
            List(waiting) { approval in
                Section {
                    asker(approval)
                    question(approval)
                }
            }
            .overlay {
                if waiting.isEmpty {
                    ContentUnavailableView("Nothing Waiting", systemImage: "checkmark.circle",
                                           description: Text("When \(modern ? "an agent" : "a bot") needs a decision from you, it waits here, and the \(modern ? "agent" : "bot") carries on with the rest of its work."))
                }
            }
            .navigationTitle("Approvals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Couldn't Do That", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
    }

    /// Who asks and since when. A tap opens the chat, for an answer in your own words.
    private func asker(_ approval: BotApproval) -> some View {
        Button {
            dismiss()
            nav.push(.bot(macID: approval.mac.macID, id: approval.bot.id))
        } label: {
            HStack(spacing: 10) {
                BotAvatar(name: approval.bot.name, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(approval.bot.name).font(.headline)
                    Text(since(approval))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the chat")
    }

    /// When it asked, and on which Mac when there's more than one.
    private func since(_ approval: BotApproval) -> String {
        let asked = approval.question.date.formatted(.relative(presentation: .named))
        return fleet.macs.count > 1 ? "\(approval.mac.displayName) · \(asked)" : asked
    }

    /// Its words, the command a yes would run exactly as it will run, and a button for each answer.
    private func question(_ approval: BotApproval) -> some View {
        let message = approval.question
        return VStack(alignment: .leading, spacing: 12) {
            if !message.text.isEmpty {
                Text(message.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
            }
            // Side by side when they fit, one under the other when they don't.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { answers(approval) }
                VStack(alignment: .leading, spacing: 8) { answers(approval) }
            }
            .disabled(answering.contains(approval.id))
        }
        .padding(.vertical, 4)
    }

    /// The first answer is the one the question leans to, so it's the filled one.
    @ViewBuilder private func answers(_ approval: BotApproval) -> some View {
        ForEach(Array((approval.question.choices ?? []).enumerated()), id: \.offset) { index, choice in
            Group {
                if index == 0 {
                    Button(choice) { pick(choice, for: approval) }.buttonStyle(.borderedProminent)
                } else {
                    Button(choice) { pick(choice, for: approval) }.buttonStyle(.bordered)
                }
            }
            .buttonBorderShape(.capsule)
            .lineLimit(1)
            .accessibilityIdentifier("approval-answer-\(index)")
        }
    }

    /// The buttons wait while the answer goes to the Mac. Answered, the question leaves the list.
    private func pick(_ choice: String, for approval: BotApproval) {
        answering.insert(approval.id)
        Task {
            do {
                try await approval.mac.bots.answer(approval.bot.id, question: approval.question.id, choice: choice)
            } catch {
                problem = error.localizedDescription
                // It may have been answered somewhere else since.
                await approval.mac.bots.refresh(includingHistory: false)
            }
            answering.remove(approval.id)
        }
    }
}
