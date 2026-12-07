import Foundation

// An operator bot's commands: the ones you listed for it, and nothing else. It never runs them
// itself. It asks Perla (`perla run`), which checks the command against your lists word by word and
// runs it without a shell, so what's shown is all that runs.

public enum BotCommand {
    /// A command as its words, split the way a shell would with quotes and nothing more. Nil when
    /// it holds anything a shell would act on (a pipe, a second command, a variable, a wildcard):
    /// none of that would run here, so it isn't let through looking as if it might.
    public static func words(_ text: String) -> [String]? {
        var words: [String] = [], word = "", open: Character?, started = false
        for character in text {
            if let quote = open {
                if character == quote { open = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                open = character
                started = true
            } else if character == " " || character == "\t" {
                if started { words.append(word) }
                word = ""
                started = false
            } else if character.isNewline || ";|&<>$`\\(){}*?[]~#!".contains(character) {
                return nil
            } else {
                word.append(character)
                started = true
            }
        }
        guard open == nil else { return nil }
        if started { words.append(word) }
        return words.isEmpty ? nil : words
    }

    /// Words back as one line, quoted where a word needs it, so that `words` reads the same ones.
    public static func line(_ words: [String]) -> String {
        words.map { word in
            // There are no escapes here, so an apostrophe goes between double quotes of its own.
            word.isEmpty || word.contains { " \t\"'".contains($0) || $0.isNewline || ";|&<>$`\\(){}*?[]~#!".contains($0) }
                ? "'" + word.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" : word
        }.joined(separator: " ")
    }

    /// A line of your list as it's kept: `~/` is your home, and it starts with a program by its
    /// whole path or by its bare name. Nil when it can't be held to.
    public static func entry(_ text: String, home: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("~/") { text = home + String(text.dropFirst(1)) }
        guard let words = words(text), let program = words.first else { return nil }
        // A path from wherever the bot happens to stand could be a file it wrote itself.
        guard program.hasPrefix("/") || !program.contains("/") else { return nil }
        return line(words)
    }

    /// One of the list's lines starts the command, word for word: `admin.sh cpu` lets `admin.sh cpu 6`
    /// through, and not `admin.sh cpuinfo`.
    public static func allows(_ list: [String], _ command: [String]) -> Bool {
        list.contains { line in
            guard let entry = words(line), !entry.isEmpty, entry.count <= command.count else { return false }
            return Array(command.prefix(entry.count)) == entry
        }
    }
}
