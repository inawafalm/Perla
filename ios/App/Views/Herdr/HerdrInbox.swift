import PerlaKit
import SwiftUI

// What the home list's rows share: opening a place, an agent's swipes (right to pin or mark read,
// left to send Esc), and what to say about a Mac whose terminals aren't there.

/// A row that opens its place: a button on a narrow screen, a selection in the sidebar.
struct HerdrRowLink<Label: View>: View {
    @Environment(HerdrNavigator.self) private var nav
    @Environment(\.herdrInSidebar) private var inSidebar
    let place: HerdrPlace
    @ViewBuilder let label: Label

    var body: some View {
        if inSidebar {
            label.tag(place)
        } else {
            Button { nav.push(place) } label: {
                label.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
        }
    }
}

extension View {
    /// Swipe right to pin or mark read, left to send Esc, as in Herdr.
    func herdrAgentSwipes(_ entry: HerdrEntry) -> some View {
        modifier(HerdrAgentSwipes(entry: entry))
    }
}

private struct HerdrAgentSwipes: ViewModifier {
    @Environment(HerdrNavigator.self) private var nav
    let entry: HerdrEntry

    func body(content: Content) -> some View {
        let terminal = entry.terminal, store = entry.store
        content
            .swipeActions(edge: .leading) {
                Button(terminal.isPinned ? "Unpin" : "Pin", systemImage: terminal.isPinned ? "pin.slash" : "pin") {
                    store.setPinned(terminal.address, !terminal.isPinned)
                }
                .tint(HerdrColor.working)
                if terminal.isUnread {
                    Button("Mark Read", systemImage: "envelope.open") { store.markSeen(terminal.address) }.tint(HerdrColor.done)
                } else {
                    Button("Mark Unread", systemImage: "envelope.badge") { store.markUnread(terminal.address) }.tint(HerdrColor.done)
                }
            }
            .swipeActions(edge: .trailing) {
                Button("Esc", systemImage: "escape") {
                    nav.run { try await store.press(["esc"], in: terminal.address) }
                }
                .tint(HerdrColor.blocked)
            }
    }
}

// MARK: - A Mac that isn't ready

/// What's wrong with a Mac's terminals, or nil when they're there.
struct HerdrMacProblem {
    var text: String
    var isLoading = false
    var retry: (() -> Void)?

    @MainActor
    init?(_ mac: AppModel) {
        let name = mac.displayName
        switch mac.state {
        case .connecting, .disconnected:
            // Disconnected is only the moment before a connection starts; removing a Mac is the one that stops.
            (text, isLoading, retry) = ("Connecting to \(name)…", true, nil)
            return
        case .failed(let reason):
            text = HerdrStore.isRefusal(reason) ? "\(name): \(reason)" : "\(name) is offline."
            retry = { Task { await mac.connect() } }
            return
        case .connected:
            break
        }
        guard let store = mac.herdr.store else {
            (text, isLoading, retry) = ("Connecting to \(name)'s terminals…", true, nil)
            return
        }
        switch store.state {
        case .connected: return nil
        case .connecting: (text, isLoading, retry) = ("Connecting to \(name)'s terminals…", true, nil)
        case .failed(let reason): (text, isLoading, retry) = ("Can't reach \(name)'s terminals. \(reason)", false, { store.resume() })
        }
    }
}

struct HerdrMacNote: View {
    let mac: AppModel

    var body: some View {
        if let problem = HerdrMacProblem(mac) {
            HStack(spacing: 10) {
                if problem.isLoading {
                    // Still, not a spinner: a Mac that's off can keep retrying for days.
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(HerdrColor.muted).accessibilityHidden(true)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(HerdrColor.working).accessibilityHidden(true)
                }
                Text(problem.text).font(.subheadline).foregroundStyle(HerdrColor.muted)
                Spacer(minLength: 4)
                if let retry = problem.retry {
                    Button("Try Again", action: retry).font(.subheadline).buttonStyle(.borderless)
                }
            }
            .accessibilityIdentifier("herdr-note")
        }
    }
}
