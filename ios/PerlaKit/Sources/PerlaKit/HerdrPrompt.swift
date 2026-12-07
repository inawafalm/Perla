import Foundation

/// A numbered question an agent is showing, such as Claude Code's "Do you want to proceed?
/// 1. Yes  2. No", read off its screen. The rules are the Mac's answer bar's
/// (herdr-app `defaults/mods/answers/prompt.js`), so both offer the same choices.
public struct HerdrPrompt: Sendable, Hashable {
    public struct Choice: Sendable, Hashable, Identifiable {
        /// The digit in front of it, which is also what choosing it presses.
        public var key: String
        public var title: String
        /// Indented lines under it, when the agent explains the choice.
        public var detail: String?
        /// The keys choosing it presses, one press each: its digit, as the Mac's answer bar presses it,
        /// or for a list drawn without numbers, arrows to it and Return.
        public var presses: [[UInt8]]
        public var id: String { key }

        public init(key: String, title: String, detail: String? = nil, presses: [[UInt8]]? = nil) {
            self.key = key
            self.title = title
            self.detail = detail
            self.presses = presses ?? [Array(key.utf8)]
        }

        /// Everything choosing it presses, in one go.
        public var bytes: [UInt8] { presses.flatMap { $0 } }

        /// "No", which an agent that can be told why lets you add words to.
        public var refuses: Bool {
            let lower = shortTitle.lowercased()
            return lower == "no" || lower.hasPrefix("no,") || lower.hasPrefix("no ")
        }

        /// Choosing it is followed by typing, such as "Type something.", "Chat about this" or
        /// "No, and tell Claude what to do differently".
        public var asksForWords: Bool {
            let lower = title.lowercased()
            return ["type something", "chat about", "tell "].contains { lower.contains($0) }
        }

        /// The title without a trailing key hint such as "(esc)" or "(y)", which means nothing on a touch screen.
        public var shortTitle: String {
            guard let open = title.lastIndex(of: "("), title.hasSuffix(")") else { return title }
            let hint = title[title.index(after: open)..<title.index(before: title.endIndex)]
            guard hint == "esc" || (hint.count == 1 && hint.allSatisfy(\.isLetter)) else { return title }
            let trimmed = title[..<open].trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? title : trimmed
        }
    }

    /// The text just above the first choice, when there is some.
    public var question: String?
    public var choices: [Choice]
    /// What the question is about, as the agent drew it above the question: the command it wants to
    /// run, the edit it wants to make. Lines as they are on the screen, for a screen with room to show them.
    public var context: String?
    /// The choice the agent has highlighted, which Tab and arrow keys start from.
    public var highlighted: Int?
    /// The footer offers "Tab to amend": the highlighted choice can take words, such as "No, and tell
    /// Claude what to do differently", which Claude Code 2.1 no longer lists as a choice of its own.
    public var canAmend: Bool

    public init(question: String?, choices: [Choice], context: String? = nil, highlighted: Int? = nil, canAmend: Bool = false) {
        self.question = question
        self.choices = choices
        self.context = context
        self.highlighted = highlighted
        self.canAmend = canAmend
    }

    /// Claude Code draws a placeholder "…" where an edit's changes go until it has worked them out,
    /// a moment after the question. Until then the question is worth reading again.
    public var isDrawn: Bool {
        !(context ?? "").split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "…" }
    }

    /// The choice that says no, when words can go with it.
    public var refusal: Choice? {
        canAmend && highlighted != nil ? choices.last(where: \.refuses) : nil
    }

    /// What opens a choice for words: arrows from the highlighted choice to it, then Tab.
    public func amending(_ choice: Choice) -> [[UInt8]]? {
        guard canAmend, let from = highlighted, let to = choices.firstIndex(of: choice) else { return nil }
        return Self.arrows(from: from, to: to) + [[0x09]]
    }

    static func arrows(from: Int, to: Int) -> [[UInt8]] {
        Array(repeating: Array((to > from ? "\u{1b}[B" : "\u{1b}[A").utf8), count: abs(to - from))
    }

    /// The most lines of the screen `context` takes.
    static let contextLimit = 30

    /// A line an agent draws straight across to box its question in, where what the question is about ends.
    static func isSolidRule(_ text: String) -> Bool {
        text.count >= 3 && text.allSatisfy { "─━".contains($0) }
    }

    /// The lines above the question, back to the line that boxes it in or `contextLimit` lines,
    /// without the dividers between them or the indent they share.
    static func context(above end: Int, in lines: [String]) -> String? {
        var kept: [String] = []
        var index = end
        // Blank rows don't count: a plan's box can sit well above its question.
        while index >= 0, kept.count(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) < contextLimit {
            let line = lines[index], trimmed = line.trimmingCharacters(in: .whitespaces)
            if isSolidRule(trimmed) {
                // A plan sits in a dashed box above the line that opens its question; anything else is below it.
                let empty = kept.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
                let next = lines[..<index].last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                guard empty, let next, isRule(next.trimmingCharacters(in: .whitespaces)), !isSolidRule(next.trimmingCharacters(in: .whitespaces)) else { break }
                kept = []
                index -= 1
                continue
            }
            // A dashed divider separates parts of the same question, such as a file's name from its changes.
            kept.insert(isRule(trimmed) ? "" : line, at: 0)
            index -= 1
        }
        while kept.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { kept.removeFirst() }
        while kept.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { kept.removeLast() }
        guard !kept.isEmpty else { return nil }
        let indent = kept.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(leadingSpaces).min() ?? 0
        var result: [String] = []
        for line in kept.map({ String($0.dropFirst(min(indent, leadingSpaces($0)))) }) {
            // One blank line between parts is enough.
            if line.isEmpty, result.last?.isEmpty == true { continue }
            result.append(line)
        }
        return result.joined(separator: "\n")
    }

    /// Plan approval ends with "ctrl+g to edit in Vim · <the plan's file>", with no Esc.
    static let footers = ["esc to cancel", "enter to select", "enter to confirm", "to navigate", "to edit in vim"]

    static func isFooter(_ line: String) -> Bool {
        let lower = line.lowercased()
        return footers.contains { lower.contains($0) }
    }

    static func isRule(_ text: String) -> Bool {
        text.count >= 3 && text.allSatisfy { "─━-╌".contains($0) }
    }

    static func leadingSpaces(_ line: String) -> Int {
        line.prefix { $0.isWhitespace }.count
    }

    /// `❯ 1. Yes` → ("1", "Yes", marked). The marker is the highlighted row: Claude Code draws `❯`, Codex `›`.
    static func choiceStart(_ trimmed: String) -> (key: String, title: String, marked: Bool)? {
        var text = Substring(trimmed)
        let marked = text.first.map { "❯>›".contains($0) } ?? false
        if marked { text = text.dropFirst().drop { $0.isWhitespace } }
        guard let digit = text.first, digit.isASCII, digit.isNumber else { return nil }
        let rest = text.dropFirst()
        guard rest.first == "." else { return nil }
        let title = rest.dropFirst().trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (String(digit), title, marked)
    }

    /// A choice, with what Claude Code adds after " · " ("Yes, and switch to auto mode · auto mode
    /// handles these prompts for you") moved under it, where an explanation goes.
    static func choice(key: String, title: String, detail: [String], presses: [[UInt8]]? = nil) -> Choice {
        var title = title, detail = detail
        if let dot = title.range(of: " · ") {
            detail.insert(String(title[dot.upperBound...]), at: 0)
            title = String(title[..<dot.lowerBound])
        }
        return Choice(key: key, title: title, detail: detail.isEmpty ? nil : detail.joined(separator: " "), presses: presses)
    }

    /// Reads the prompt off a screen, or nil when it isn't showing a numbered question.
    ///
    /// Reads upward from the prompt's footer ("Esc to cancel", "Enter to select"…). Reading from the top
    /// would pick up numbered lists in the transcript, and a prompt can contain divider lines.
    public static func parse(_ screen: String) -> HerdrPrompt? {
        let lines = screen.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0.reversed().drop { $0.isWhitespace }.reversed()) }
        guard let footer = lines.lastIndex(where: isFooter) else { return nil }
        let canAmend = lines[footer].lowercased().contains("tab to amend")
        var choices: [Choice] = []
        var detail: [String] = []
        var marked: Int?
        var index = footer - 1
        while index >= 0 {
            let line = lines[index], trimmed = line.trimmingCharacters(in: .whitespaces)
            if let start = choiceStart(trimmed) {
                choices.insert(choice(key: start.key, title: start.title, detail: detail), at: 0)
                marked = start.marked ? 0 : marked.map { $0 + 1 }
                detail = []
                if start.key == "1" { break }
            } else if trimmed.isEmpty || isRule(trimmed) || isFooter(line) {
                // Blanks, dividers and a wrapped footer sit between the choices and the footer.
            } else if line.first == " " {
                detail.insert(trimmed, at: 0)
            } else {
                break
            }
            index -= 1
        }
        guard choices.first?.key == "1" else { return unnumbered(lines, footer: footer, canAmend: canAmend) }

        // The question is the block of text just above choice one.
        var parts: [String] = []
        var indent: Int?
        var above = index - 1
        // The last line above the question, where what it's about ends. None when the question reaches the top.
        var contextEnd = -1
        while above >= 0 {
            let text = lines[above], trimmed = text.trimmingCharacters(in: .whitespaces)
            above -= 1
            if trimmed.isEmpty || isRule(trimmed) {
                if !parts.isEmpty { contextEnd = above + 1; break }
                continue
            }
            // A command being asked about is indented differently from its question.
            let lineIndent = leadingSpaces(text)
            if let indent, indent != lineIndent { contextEnd = above + 1; break }
            indent = lineIndent
            parts.insert(trimmed, at: 0)
        }
        return HerdrPrompt(question: parts.isEmpty ? nil : parts.joined(separator: " "), choices: choices,
                           context: context(above: contextEnd, in: lines), highlighted: marked, canAmend: canAmend)
    }

    /// A list drawn without numbers, such as Claude Code's "Do you trust this folder?": the highlighted
    /// row starts with `❯`, and the others line up with its text. Choosing one is arrows to it, then Return.
    static func unnumbered(_ lines: [String], footer: Int, canAmend: Bool) -> HerdrPrompt? {
        var bottom = footer - 1
        while bottom >= 0, lines[bottom].trimmingCharacters(in: .whitespaces).isEmpty || isFooter(lines[bottom]) { bottom -= 1 }
        var top = bottom
        while top > 0, !lines[top - 1].trimmingCharacters(in: .whitespaces).isEmpty { top -= 1 }
        guard bottom > top else { return nil }

        // The column the highlighted row's text starts at.
        guard let markRow = (top...bottom).last(where: { row in
            let trimmed = lines[row].trimmingCharacters(in: .whitespaces)
            return trimmed.first.map { "❯›".contains($0) } == true && trimmed.dropFirst().first == " "
        }) else { return nil }
        let markLine = lines[markRow]
        let afterMark = markLine.drop { $0.isWhitespace }.dropFirst()
        let column = markLine.count - afterMark.count + afterMark.prefix { $0.isWhitespace }.count

        // Rows line up with it; lines indented further explain the row above. Anything else ends the list.
        var rows: [(title: String, detail: [String], marked: Bool)] = []
        var start = bottom
        for row in (top...bottom).reversed() {
            let line = lines[row], trimmed = line.trimmingCharacters(in: .whitespaces)
            let isMark = row == markRow
            let indent = leadingSpaces(line)
            if isMark || indent == column {
                let title = isMark ? String(afterMark).trimmingCharacters(in: .whitespaces) : trimmed
                rows.insert((title, [], isMark), at: 0)
            } else if indent > column, !rows.isEmpty || row == bottom {
                if rows.isEmpty { return nil }
                rows[0].detail.insert(trimmed, at: 0)
            } else {
                break
            }
            start = row
        }
        // Lines that start "2." are a numbered list whose first choice scrolled away.
        guard rows.count >= 2, let marked = rows.firstIndex(where: \.marked),
              !rows.contains(where: { choiceStart($0.title) != nil }) else { return nil }
        let choices = rows.enumerated().map { index, row in
            choice(key: String(index + 1), title: row.title, detail: row.detail,
                   presses: arrows(from: marked, to: index) + [[0x0d]])
        }

        // The question is the nearest paragraph above that asks something, else the nearest one.
        var paragraphs: [String] = []
        var current: [String] = []
        var row = start - 1
        while row >= 0 {
            let trimmed = lines[row].trimmingCharacters(in: .whitespaces)
            if isSolidRule(trimmed) { break }
            if trimmed.isEmpty || isRule(trimmed) {
                if !current.isEmpty { paragraphs.append(current.joined(separator: " ")); current = [] }
            } else {
                current.insert(trimmed, at: 0)
            }
            row -= 1
        }
        if !current.isEmpty { paragraphs.append(current.joined(separator: " ")) }
        let question = paragraphs.first { $0.contains("?") } ?? paragraphs.first
        return HerdrPrompt(question: question, choices: choices, context: context(above: start - 1, in: lines),
                           highlighted: marked, canAmend: canAmend)
    }
}
