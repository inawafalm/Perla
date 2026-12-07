import PerlaKit
import SwiftUI

// A waiting agent's question and its choices, under its row in the inbox, so answering doesn't mean
// opening the terminal. Tapping a choice presses its key; the row moves on when the agent does.

struct HerdrAnswerBar: View {
    @Environment(HerdrAnswers.self) private var answers
    @Environment(HerdrNavigator.self) private var nav
    @Environment(\.herdrInSidebar) private var inSidebar
    let entry: HerdrEntry

    var body: some View {
        if entry.terminal.status == .blocked, let prompt = answers.prompts[entry.id] {
            VStack(alignment: .leading, spacing: 10) {
                // The agent's own words when it gave some; they say more than "Do you want to proceed?".
                if let question = entry.terminal.message ?? prompt.question {
                    Text(question)
                        .font(.subheadline)
                        .foregroundStyle(HerdrColor.foreground)
                        .lineLimit(3)
                        .accessibilityIdentifier("answer-question")
                }
                if answers.isSent(entry.id) {
                    Label("Answer sent…", systemImage: "checkmark")
                        .font(.subheadline)
                        .foregroundStyle(HerdrColor.muted)
                        .accessibilityIdentifier("answer-sent")
                } else {
                    // One line when the choices are short, else one under another so none is cut off.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { buttons(prompt, wide: false) }
                        VStack(alignment: .leading, spacing: 8) { buttons(prompt, wide: true) }
                    }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder
    private func buttons(_ prompt: HerdrPrompt, wide: Bool) -> some View {
        ForEach(prompt.choices) { choice in
            HerdrChoiceButton(choice: choice, prompt: prompt, place: entry.id, wide: wide, id: "answer-choice")
        }
        Button {
            if inSidebar { nav.selection = entry.id } else { nav.push(entry.id) }
        } label: {
            Text("Open").frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
        }
        .buttonStyle(.glass)
        .accessibilityHint("Opens its terminal")
        .accessibilityIdentifier("answer-open")
    }
}

/// One choice, as "1. Yes". The first is the agent's default, so it stands out, as on the Mac.
struct HerdrChoiceButton: View {
    @Environment(HerdrAnswers.self) private var answers
    @Environment(HerdrNavigator.self) private var nav
    let choice: HerdrPrompt.Choice
    let prompt: HerdrPrompt
    let place: HerdrPlace
    var wide = false
    let id: String
    var onAnswer: () -> Void = {}

    var body: some View {
        let button = Button {
            onAnswer()
            nav.run { try await answers.answer(choice, at: place, expected: prompt) }
        } label: {
            Text("\(choice.key). \(choice.shortTitle)")
                .lineLimit(wide ? 2 : 1)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
        }
        .accessibilityIdentifier(id)
        if choice.key == "1" { button.buttonStyle(.glassProminent) } else { button.buttonStyle(.glass) }
    }
}

extension HerdrAnswers {
    /// It's waiting and its question was found, so it gets an answer bar.
    func asks(_ entry: HerdrEntry) -> Bool {
        entry.terminal.status == .blocked && prompts[entry.id] != nil
    }
}
