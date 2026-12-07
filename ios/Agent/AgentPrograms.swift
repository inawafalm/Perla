import Foundation
import PerlaKit

/// The agents this Mac can start from a menu, as the Perla window's own "new" menu lists them,
/// so the phone offers the same ones and starts them the same way.
enum AgentPrograms {
    /// The entries with a command to start in the Mac app's `defaults/programs.json`, in its menu's order:
    /// the most picked first, the rest by key. Keep in step with that file.
    private static let builtIn: [(key: String, name: String, run: [String])] = [
        ("claude", "Claude Code", ["claude"]),
        ("codex", "Codex", ["codex", "--no-daemon"]),
        ("pi", "Pi", ["pi"]),
        ("opencode", "OpenCode", ["opencode"]),
        ("cursor", "Cursor", ["cursor-agent"]),
        ("copilot", "Copilot", ["copilot"]),
        ("amp", "Amp", ["amp"]),
        ("gemini", "Gemini", ["gemini"]),
        ("grok", "Grok", ["grok"]),
        ("antigravity", "Antigravity", ["agy"]),
        ("crush", "Crush", ["crush"]),
        ("dsh-tui", "DeepSeek Harness", ["dsh-tui"]),
        ("hermes", "Hermes", ["hermes"]),
        ("kimi", "Kimi", ["kimi"]),
        ("kiro", "Kiro", ["kiro-cli"]),
        ("pig", "PiG", ["pig"]),
        ("qoder", "Qoder", ["qodercli"]),
        ("tlh", "TLH", ["tlh"]),
    ]

    /// The person's own `programs.json` in the Mac app's folder: an entry there changes a built-in one or adds an agent.
    private struct Table: Decodable {
        struct Entry: Decodable {
            var name: String?
            var run: [String]?
        }
        var programs: [String: Entry]?
    }

    private static var tableFile: URL {
        let environment = ProcessInfo.processInfo.environment
        let set: (String) -> URL? = { key in
            environment[key].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        }
        let folder = set("HERDR_APP_HOME")
            ?? (set("XDG_CONFIG_HOME") ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config"))
                .appendingPathComponent("herdr-app")
        return folder.appendingPathComponent("programs.json")
    }

    private static func table() -> [(key: String, name: String, run: [String])] {
        var entries = builtIn
        guard let data = try? Data(contentsOf: tableFile),
              let mine = try? JSONDecoder().decode(Table.self, from: data).programs else { return entries }
        for (key, entry) in mine.sorted(by: { $0.key < $1.key }) {
            if let index = entries.firstIndex(where: { $0.key == key }) {
                if let name = entry.name { entries[index].name = name }
                if let run = entry.run, !run.isEmpty { entries[index].run = run }
            } else if let run = entry.run, !run.isEmpty {
                entries.append((key, entry.name ?? key, run))
            }
        }
        return entries
    }

    /// The shell terminals start in: the person's own.
    private static var shell: String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty { return shell }
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell { return String(cString: shell) }
        return "/bin/zsh"
    }

    /// The agent in a login shell that stays when the agent exits, exactly as the Mac's window starts one,
    /// so the window knows the terminal as that agent. Words added after it reach the agent as its first message.
    private static func launch(_ run: [String], in shell: String) -> [String] {
        let isFish = (shell as NSString).lastPathComponent == "fish"
        let script = isFish ? "command $argv[2..]; exec $argv[1] -li" : "\"$@\"; exec \"$0\" -li"
        return [shell, "-lic", script, shell] + run
    }

    /// Which commands the person's shell can find. Asked of an interactive shell, so it finds what their
    /// terminal finds, and each answer is a marked line because such a shell may print things of its own.
    private static func found(_ commands: [String], in shell: String) -> Set<String> {
        let isFish = (shell as NSString).lastPathComponent == "fish"
        let line = commands.map { command in
            let word = Shell.quote(command)
            // An alias would pass the check and then not run through `"$@"`.
            let unalias = isFish ? "" : "unalias -- \(word) 2>/dev/null; "
            return "\(unalias)command -v \(word) >/dev/null 2>&1 && printf 'herdr-has:%s\\n' \(word);"
        }.joined(separator: " ")
        let output = (try? Shell.run(shell, ["-ic", line], timeout: 8))?.stdout ?? ""
        var found = Set(output.components(separatedBy: "herdr-has:").dropFirst()
            .compactMap { $0.split(whereSeparator: \.isWhitespace).first.map(String.init) })
        // A shell that was slow or printed nothing still leaves the usual folders to look in.
        for command in commands where Shell.which(command) != nil { found.insert(command) }
        return found
    }

    /// One agent's own command and the shell to start it in, for a bot's brain.
    static func command(for key: String) -> (name: String, run: [String], shell: String)? {
        table().first { $0.key == key }.map { ($0.name, $0.run, shell) }
    }

    private static let lock = NSLock()
    private static var checked: (at: Date, commands: [String], found: Set<String>)?

    /// Every agent the table can start, with whether it's installed. The shell is asked at most once a minute.
    static func list() -> [AgentProgram] {
        let entries = table()
        let commands = entries.compactMap(\.run.first)
        let shell = shell
        lock.lock()
        let recent = checked.flatMap { $0.commands == commands && Date().timeIntervalSince($0.at) < 60 ? $0.found : nil }
        lock.unlock()
        let found = recent ?? {
            let found = found(commands, in: shell)
            lock.lock()
            checked = (Date(), commands, found)
            lock.unlock()
            return found
        }()
        return entries.map { entry in
            AgentProgram(key: entry.key, name: entry.name, launch: launch(entry.run, in: shell),
                         installed: entry.run.first.map(found.contains) ?? false)
        }
    }
}
