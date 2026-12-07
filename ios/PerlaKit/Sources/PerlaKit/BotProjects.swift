import Foundation

// Knowing a project. A bot that's given one studies it and keeps what it learned in three files of
// its own, the same three for every project, so it works from what's written and not from what it
// remembers. Perla adds what a bot can't be trusted to keep by itself: how things stand right now
// (a status command this Mac runs), what changed since it last looked, and what you decided.

public enum BotProject {
    /// What a bot keeps about each project, in `projects/<key>/` of its own folder.
    public static let map = "MAP.md"
    public static let playbook = "PLAYBOOK.md"
    public static let calendar = "CALENDAR.md"

    /// Every answer you tapped, written by Perla in the bot's folder.
    public static let decisions = "DECISIONS.md"

    /// Each project's folder name in the bot's own folder, from the project's name: `~/Desktop/Hiking App`
    /// is `hiking-app`. Two projects of one name get `name` and `name-2`, in the order they were chosen.
    public static func keys(_ projects: [String]) -> [String: String] {
        var keys: [String: String] = [:], taken = Set<String>()
        for project in projects where keys[project] == nil {
            let key = BotText.slug((project as NSString).lastPathComponent, taken: taken)
            taken.insert(key)
            keys[project] = key
        }
        return keys
    }

    /// The project a bot means by a folder, a folder's name or a key, when it's one of its own.
    public static func named(_ word: String, among projects: [String]) -> String? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = word.hasSuffix("/") && word.count > 1 ? String(word.dropLast()) : word
        if let exact = projects.first(where: { $0 == plain }) { return exact }
        let keys = keys(projects)
        let found = projects.filter { ($0 as NSString).lastPathComponent.caseInsensitiveCompare(plain) == .orderedSame || keys[$0] == plain.lowercased() }
        return found.count == 1 ? found[0] : nil
    }
}

extension BotText {
    /// A project was given to the bot, or you asked it to look again: study it and write what you know.
    /// `again` when its files are there already; `hasStatus` when the project has a status command.
    public static func learn(project: String, key: String, folder: String, person: String, again: Bool, hasStatus: Bool) -> String {
        let name = (project as NSString).lastPathComponent
        let place = "\(folder)/projects/\(key)"
        var lines: [String] = []
        if again {
            lines.append("\(person) asked you to learn the project \(name) again: \(project)")
            lines.append("Your files about it are in \(place). Read them, then read what changed since you wrote them (`perla changes \(key)`, and the project itself), and bring \(BotProject.map), \(BotProject.playbook) and \(BotProject.calendar) up to date. Keep what is still true, and remove what isn't.")
        } else {
            lines.append("\(person) gave you the project \(name): \(project)")
            lines.append("Learn it now, well enough to answer for it without asking what it is. Read what it holds: its README and CLAUDE.md files, its docs and notes, its scripts, its git history, and each of its folders. Then write three files in \(place):")
            lines.append("- \(BotProject.map): what the project is and who it's for, how it works, where each thing lives, how it's built, tested and released, what is live and what isn't, and the rules it sets for whoever works on it.")
            lines.append("- \(BotProject.playbook): how things were done before and what each time taught; a table of \"when this happens, prepare that\"; and a section \"How \(person) decides\", empty for now.")
            lines.append("- \(BotProject.calendar): the dates that are coming and what each needs, and what was done when.")
            lines.append("Point at the project's own files instead of copying them. Write what you read or were told, never a guess; what you couldn't find out goes in a list of open questions at the end of \(BotProject.map).")
        }
        if !hasStatus {
            lines.append("Look for one read-only command that prints how the project stands right now. If there is one, propose it: perla status set \(key) <the command>. \(person) approves it once, and from then on you start every wake-up from what it says.")
        }
        lines.append("When you're done, send \(person) \"What I know about \(name)\": a few lines, not the files. Then ask what you're unsure of, one question at a time with `perla ask`, and fix the files with each answer.")
        return note(lines.joined(separator: "\n"), event: "learn")
    }

    /// The weekly wake-up Perla sets for a bot with a project.
    public static func lookAhead(person: String) -> String {
        "Look ahead: read \(BotProject.calendar) of each of your projects and what changed (`perla changes`). For each date in the next 14 days that needs something, set a wake-up early enough to prepare it. Tell \(person) only what needs them."
    }

    /// What a project's status command said, as it's put on top of a wake-up and printed by `perla status`.
    public static func standing(project: String, command: String, said: String, status: Int32) -> String {
        let name = (project as NSString).lastPathComponent
        let ended = status == 0 ? "" : " (it ended with status \(status))"
        // No backticks: a bot that quotes this in a message would have a shell act on them.
        return "How \(name) stands now, from \(command)\(ended):\n\(said.isEmpty ? "(it printed nothing)" : said)"
    }

    /// Your yes to a status command: it's kept, and this is what it says.
    public static func statusSet(project: String, command: String, said: String, status: Int32, by person: String) -> String {
        let name = (project as NSString).lastPathComponent
        let ended = status == 0 ? "It said just now" : "It ended with status \(status) just now and said"
        return note("\(person) approved the status command for \(name): \(command)\n\(ended):\n\(said.isEmpty ? "(nothing)" : said)\n`perla status` runs it whenever you ask, and every wake-up starts with what it says.", event: "approved")
    }

    /// The first lines of DECISIONS.md.
    public static func decisionsHead(person: String) -> String {
        "# Decisions\n\nEvery answer \(person) tapped, written by Perla as it happened. Read it to see how they decide.\n\n"
    }

    /// One answer, as a line of DECISIONS.md.
    public static func decision(_ answer: String, to question: String, command: String?, at date: Date, calendar: Calendar = .current) -> String {
        let flat: (String) -> String = { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        var line = "- \(minute(date, calendar: calendar)): "
        let asked = flat(question)
        if let command {
            line += "asked to run `\(flat(command))`" + (asked.isEmpty ? "" : " (\(asked))")
        } else {
            line += "asked \"\(asked)\""
        }
        return line + ". Answer: \(flat(answer))\n"
    }
}
