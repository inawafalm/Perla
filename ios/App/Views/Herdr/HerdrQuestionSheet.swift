import PerlaKit
import SwiftUI

// A waiting agent's question over its own terminal, as a sheet: the question, what it's about, and
// each choice as a button with its explanation, so answering isn't reading and tapping small text
// in the terminal. Choosing presses the choice's key, as the inbox's answer bar does. The terminal
// stays live behind it, and the sheet can be put away to answer there instead.

/// The question the terminal on screen is asking.
struct HerdrQuestion: Identifiable, Hashable {
    /// What makes it the same question: when the agent started waiting, its words and its choices' keys.
    /// A new size can wrap a question differently without making it another one.
    struct Key: Hashable {
        let since: Date?
        let question: String?
        let keys: [String]
    }

    let place: HerdrPlace
    let prompt: HerdrPrompt
    let since: Date?

    var id: HerdrPlace { place }
    var key: Key { Key(since: since, question: prompt.question, keys: prompt.choices.map(\.key)) }
}

struct HerdrQuestionSheet: View {
    @Environment(HerdrAnswers.self) private var answers
    @Environment(\.dismiss) private var dismiss
    let question: HerdrQuestion
    let terminal: HerdrTerminal?
    /// Told the choice once its key has been pressed.
    let onAnswer: (HerdrPrompt.Choice) -> Void
    @State private var problem: String?
    @State private var isAnswering = false

    /// The question as it is on the agent's screen now, which a new size may have redrawn.
    private var prompt: HerdrPrompt { answers.prompts[question.place] ?? question.prompt }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    words
                    if let context = prompt.context { about(context) }
                    VStack(spacing: 10) {
                        let displayed = prompt
                        ForEach(displayed.choices) { choice in button(for: choice, in: displayed) }
                    }
                    .disabled(isAnswering)
                    if prompt.refusal != nil {
                        HerdrRefusalField(place: question.place, prompt: prompt) { dismiss() }
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(HerdrColor.working)
                            .accessibilityIdentifier("question-problem")
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(HerdrColor.canvas.ignoresSafeArea())
            .navigationTitle(terminal?.displayName ?? "Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Show Terminal", systemImage: "chevron.down") { dismiss() }
                        .accessibilityIdentifier("question-hide")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // The terminal behind stays scrollable while the sheet takes half the screen.
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .preferredColorScheme(.dark)
        .tint(HerdrColor.accent)
    }

    /// The question, under the agent's own words when it gave some: they say what "Do you want to proceed?" is about.
    @ViewBuilder
    private var words: some View {
        let message = terminal?.message
        VStack(alignment: .leading, spacing: 6) {
            if let message, prompt.question != nil, message != prompt.question {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(HerdrColor.muted)
            }
            if let title = prompt.question ?? message {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(HerdrColor.foreground)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("question-title")
            }
        }
    }

    /// What the question is about, as the agent drew it: a command, an edit. Its newest lines show first.
    private func about(_ context: String) -> some View {
        ScrollView {
            Text(context)
                .font(.footnote.monospaced())
                .foregroundStyle(HerdrColor.terminalText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: 190)
        .fixedSize(horizontal: false, vertical: true)
        .background(HerdrColor.terminal, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(HerdrColor.border) }
        .accessibilityIdentifier("question-about")
    }

    /// One choice with its explanation. The first is the agent's default, so it stands out, as on the Mac.
    @ViewBuilder
    private func button(for choice: HerdrPrompt.Choice, in displayed: HerdrPrompt) -> some View {
        let button = Button {
            answer(choice, in: displayed)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(choice.key)
                    .font(.body.monospacedDigit().weight(.semibold))
                    .opacity(0.7)
                VStack(alignment: .leading, spacing: 3) {
                    Text(choice.shortTitle)
                        .font(.body.weight(.medium))
                    if let detail = choice.detail {
                        Text(detail)
                            .font(.footnote)
                            .opacity(0.75)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        }
        .accessibilityIdentifier("question-choice")
        if choice.key == "1" { button.buttonStyle(.glassProminent) } else { button.buttonStyle(.glass) }
    }

    /// Presses the choice's key. The sheet goes when the agent has its answer; a question that changed
    /// meanwhile is shown in its place, with why nothing was pressed.
    private func answer(_ choice: HerdrPrompt.Choice, in displayed: HerdrPrompt) {
        problem = nil
        isAnswering = true
        Task {
            do {
                try await answers.answer(choice, at: question.place, expected: displayed)
                onAnswer(choice)
            } catch {
                problem = error.localizedDescription
            }
            isAnswering = false
        }
    }
}

/// "No, and tell Claude what to do differently". Claude Code 2.1 no longer lists it as a choice: Tab
/// opens "No" for words. So the words are written here, and Perla presses the keys and types them.
struct HerdrRefusalField: View {
    @Environment(HerdrAnswers.self) private var answers
    let place: HerdrPlace
    let prompt: HerdrPrompt
    /// Told once the words are with the agent.
    let sent: () -> Void
    @State private var words = ""
    @State private var sending = false
    @State private var problem: String?

    private var ready: Bool {
        !sending && !answers.isSent(place) && !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 0) {
                TextField("No, and say what to do instead", text: $words, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(.vertical, 11).padding(.leading, 14)
                    .accessibilityIdentifier("question-refuse-words")
                Button(action: send) {
                    Label("Say No", systemImage: "arrow.up.circle.fill")
                        .labelStyle(.iconOnly).font(.title2)
                        .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .accessibilityIdentifier("question-refuse")
            }
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        }
    }

    private func send() {
        guard ready else { return }
        problem = nil
        sending = true
        Task {
            do {
                try await answers.refuse(saying: words, at: place, expected: prompt)
                words = ""
                sent()
            } catch {
                problem = error.localizedDescription
            }
            sending = false
        }
    }
}
