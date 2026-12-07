import PerlaKit
import SwiftUI

// While the app is open, a banner at the top says when an agent needs you or is done.
// Tapping it opens that terminal. The terminal already on screen doesn't get one.
// A question with choices short enough for one line gets them as buttons.

struct HerdrBanner: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @Environment(HerdrAnswers.self) private var answers
    @State private var shown: Notice?

    private struct Notice: Equatable, Identifiable {
        let id = UUID()
        let place: HerdrPlace
        let title: String
        let needsYou: Bool
    }

    private struct Mark: Equatable {
        let attention: HerdrTerminal.Attention
        let turn: Int
    }

    private var marks: [HerdrPlace: Mark] {
        var all: [HerdrPlace: Mark] = [:]
        for mac in fleet.macs {
            guard let store = mac.herdr.store, store.isConnected else { continue }
            for terminal in store.terminals.values where terminal.isLive && terminal.isAgent {
                // A bot's finished turn is its message in the chat, which has its own notice.
                let attention = terminal.bot != nil && terminal.attention == .done ? .idle : terminal.attention
                all[.terminal(macID: mac.macID, address: terminal.address)] = Mark(attention: attention, turn: terminal.turn)
            }
        }
        return all
    }

    var body: some View {
        ZStack {
            if let shown {
                banner(shown)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: shown.id) {
                        try? await Task.sleep(for: .seconds(5))
                        // Choices take longer to read and decide on.
                        if prompt(for: shown) != nil { try? await Task.sleep(for: .seconds(7)) }
                        guard !Task.isCancelled else { return }
                        withAnimation(.snappy) { self.shown = nil }
                    }
            }
        }
        .animation(.snappy, value: shown)
        .onChange(of: marks) { before, after in announce(before: before, after: after) }
    }

    /// Only changes count, so connecting to a Mac full of waiting agents stays quiet.
    private func announce(before: [HerdrPlace: Mark], after: [HerdrPlace: Mark]) {
        for (place, mark) in after {
            guard let old = before[place], place != nav.onScreen else { continue }
            let needsYou = mark.attention == .needsYou && old.attention != .needsYou
            let finished = mark.attention == .done && mark.turn > old.turn
            guard needsYou || finished, case .terminal(let macID, let address) = place,
                  let mac = fleet.mac(macID), let store = mac.herdr.store, let terminal = store.terminals[address] else { continue }
            let space = store.layout.place(of: address)?.space.displayName
            let title = [space, terminal.headline].compactMap { $0 }.joined(separator: " · ")
            shown = Notice(place: place, title: title, needsYou: needsYou)
            AccessibilityNotification.Announcement("\(title) \(needsYou ? "needs you" : "is done")").post()
            if needsYou { return }
        }
    }

    /// The question's choices, while it's asking and nobody has answered yet.
    private func prompt(for alert: Notice) -> HerdrPrompt? {
        guard alert.needsYou, !answers.isSent(alert.place) else { return nil }
        return answers.prompts[alert.place]
    }

    private func banner(_ alert: Notice) -> some View {
        let prompt = prompt(for: alert)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                nav.open(alert.place)
                shown = nil
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "bell.fill").foregroundStyle(nav.chatLibrary ? Color.primary : HerdrColor.accent).accessibilityHidden(true)
                    let status = Text(alert.needsYou ? "needs you" : "is done").foregroundStyle(nav.chatLibrary ? Color.primary : (alert.needsYou ? HerdrColor.working : HerdrColor.done))
                    Text("\(Text(alert.title).foregroundStyle(nav.chatLibrary ? Color.primary : HerdrColor.foreground)) \(status)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 50)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens this terminal")
            .accessibilityIdentifier("herdr-banner")
            if !nav.chatLibrary, let prompt {
                // Only when they all fit on one line; otherwise the inbox has them.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        ForEach(prompt.choices) { choice in
                            HerdrChoiceButton(choice: choice, prompt: prompt, place: alert.place, id: "banner-choice") { shown = nil }
                        }
                    }
                    .padding(.bottom, 12)
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, 18)
        // Height 50 makes this the capsule it is without choices.
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 25))
        .frame(maxWidth: 520)
        .padding(.horizontal)
        .gesture(DragGesture(minimumDistance: 10).onEnded { if $0.translation.height < 0 { shown = nil } })
    }
}
