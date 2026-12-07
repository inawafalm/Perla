import PerlaKit
import SwiftUI

/// A conversation that opens at its end, as ChatGPT's and Claude's do. The scroll view is turned
/// over, so its own start is the latest message: a chat opens there with nothing to scroll once
/// the rows are laid out, and older messages join at the far end, where a lazy stack takes new
/// rows without moving the ones on screen. Rows come newest first and turn themselves back with
/// `chatRow()`.
///
/// The scroll view keeps the room the system gives it for the bars and the keyboard. Turned over
/// about the middle of the safe area, that room is still where the bars are, so nothing here
/// measures them.
struct ChatScroller<Rows: View>: View {
    var spacing: CGFloat = 0
    /// A conversation shorter than the screen starts at the top, or sits in the middle.
    var centersShort = false
    /// Adds the page before the oldest row and says whether it did. Nil when nothing is further back.
    let loadOlder: (() async -> Bool)?
    @Binding var atLatest: Bool
    @Binding var position: ScrollPosition
    @ViewBuilder let rows: Rows
    @State private var nearOldest = true

    var body: some View {
        GeometryReader { area in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: spacing) {
                    rows
                    if loadOlder != nil {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 10).chatRow()
                    }
                }
                .frame(maxWidth: 740, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .frame(minHeight: area.size.height, alignment: centersShort ? .center : .bottom)
            }
            // The bars' blur would be drawn for the wrong ends, over the newest messages.
            .scrollEdgeEffectHidden(true, for: .all)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.contentInsets.top < 60
            } action: { _, latest in atLatest = latest }
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentSize.height - g.visibleRect.maxY < 1400
            } action: { _, near in nearOldest = near }
            .scaleEffect(x: 1, y: -1)
            // Turned over, the part under the bars isn't the bars' height any more; the chat's bars
            // are solid, so messages end at their edges.
            .clipped()
        }
        // Pages keep coming while the oldest rows are close, so the top is rarely reached.
        .task(id: nearOldest && loadOlder != nil) {
            while nearOldest, let loadOlder, !Task.isCancelled {
                guard await loadOlder() else { return }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }
}

extension View {
    /// A row of a `ChatScroller`, the right way up.
    func chatRow() -> some View { scaleEffect(x: 1, y: -1) }
}

extension ScrollPosition {
    /// The latest message of a `ChatScroller`, which is the start of its scroll view.
    mutating func scrollToLatest() { scrollTo(edge: .top) }
}

/// Goes to the latest message; the dot says something new was said while reading further up.
struct ChatLatestButton: View {
    let unseen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Latest message", systemImage: "arrow.down").labelStyle(.iconOnly)
                .font(.body.weight(.semibold)).frame(width: 26, height: 26)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).tint(.primary)
        .overlay(alignment: .topTrailing) {
            if unseen { Circle().fill(.blue).frame(width: 9, height: 9).accessibilityLabel("New messages") }
        }
        .padding(6)
        .transition(.scale(scale: 0.7).combined(with: .opacity))
    }
}

/// A wait too short to notice shows nothing.
struct ChatLoading: View {
    @State private var shown = false

    var body: some View {
        ProgressView().controlSize(.large).opacity(shown ? 1 : 0)
            .accessibilityLabel("Loading conversation")
            .task {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                withAnimation { shown = true }
            }
    }
}

/// A chat whose Mac hasn't answered yet. It waits quietly before saying what's wrong, so opening
/// Perla straight into a chat doesn't flash "Not Connected" on the way in.
struct ChatWaiting<Late: View>: View {
    var patience = 8.0
    @ViewBuilder let late: Late
    @State private var overdue = false

    var body: some View {
        ZStack { if overdue { late } else { ChatLoading() } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: patience) {
                do { try await Task.sleep(for: .seconds(patience)) } catch { return }
                overdue = true
            }
    }
}

/// A coding session's conversation as loaded so far. It outlives its screen, so going back into
/// a chat shows what was already there instead of loading it again.
@MainActor @Observable
final class SessionChat {
    typealias Fetch = @MainActor (_ cursor: SessionCursor?, _ older: Bool) async throws -> SessionPage?

    let provider: SessionProvider?
    /// What the screen shows: all that's loaded, or all up to when the reader left the end.
    private(set) var timeline = SessionTimeline()
    /// The Mac has answered at least once.
    private(set) var loaded = false
    /// Something was said while the reader was further up.
    private(set) var unseen = false
    var problem: String?
    private var start: SessionCursor?
    private var end: SessionCursor?

    @ObservationIgnored private var items: [ChatItem] = []
    @ObservationIgnored private var shownCount = 0
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var loadingOlder = false

    init(provider: SessionProvider?) { self.provider = provider }

    var hasOlder: Bool { (start?.offset ?? 0) > 0 }
    /// The agent has written a conversation file.
    var hasFile: Bool { end != nil }

    /// While the reader is away from the end, what's new waits, so nothing moves under their eyes.
    func setReading(_ value: Bool) {
        guard reading != value else { return }
        reading = value
        guard !value else { return }
        unseen = false
        if shownCount != items.count { shownCount = items.count; rebuild() }
    }

    /// Adds what was said since the last look.
    func refresh(_ fetch: Fetch) async throws {
        guard let page = try await fetch(end, false) else {
            try Task.checkCancellation()
            if end != nil { clear() }
            loaded = true
            return
        }
        try Task.checkCancellation()
        // The newest answers are formatted before they show, so they open at their real height.
        let answers = page.items.filter { $0.kind == .assistant }.map(\.text)
        await SessionMarkdown.warm(Array(answers.suffix(12)))
        try Task.checkCancellation()
        if page.reset { clear(); start = page.start }
        end = page.end
        let caughtUp = shownCount == items.count
        items.append(contentsOf: page.items)
        if reading, !page.reset {
            if !page.items.isEmpty { unseen = true }
        } else {
            shownCount = items.count
            if caughtUp { timeline.append(page.items, provider: provider) } else { rebuild() }
        }
        loaded = true
        problem = nil
        if answers.count > 12 { Task { await SessionMarkdown.warm(answers) } }
    }

    /// Adds the page before the oldest one, and says whether it did.
    func loadOlder(_ fetch: Fetch) async -> Bool {
        guard let cursor = start, cursor.offset > 0 else { return false }
        if loadingOlder {
            try? await Task.sleep(for: .milliseconds(200))
            return hasOlder && !Task.isCancelled
        }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            guard let page = try await fetch(cursor, true), !page.reset, page.end == cursor,
                  page.start.offset < cursor.offset else { return false }
            await SessionMarkdown.warm(page.items.filter { $0.kind == .assistant }.map(\.text))
            guard start == cursor, !Task.isCancelled else { return false }
            // An older page may extend the first tool group or supply the call for its result.
            items.insert(contentsOf: page.items, at: 0)
            shownCount += page.items.count
            start = page.start
            rebuild()
            return true
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
            return false
        }
    }

    private func clear() {
        items = []
        shownCount = 0
        timeline = SessionTimeline()
        start = nil
        end = nil
        unseen = false
    }

    private func rebuild() {
        var built = SessionTimeline()
        built.append(shownCount == items.count ? items : Array(items.prefix(shownCount)), provider: provider)
        timeline = built
    }
}

/// The conversations opened lately, kept while Perla runs.
@MainActor
enum SessionChats {
    private static var chats: [String: SessionChat] = [:]
    private static var recent: [String] = []

    static func chat(_ key: String, provider: SessionProvider?) -> SessionChat {
        if let chat = chats[key] { return chat }
        let chat = SessionChat(provider: provider)
        chats[key] = chat
        recent.append(key)
        if recent.count > 8 { chats[recent.removeFirst()] = nil }
        return chat
    }

    static func opened(_ key: String) {
        recent.removeAll { $0 == key }
        recent.append(key)
    }
}
