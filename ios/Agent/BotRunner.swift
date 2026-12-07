import Foundation

/// Runs a command for a bot, off the agent's queue: one of an operator's listed commands, word for
/// word and with no shell in between, or a full bot's check, in your login shell.
enum BotRunner {
    struct Outcome {
        var status: Int32
        /// What it printed, both streams, trimmed, and cut in the middle when it's very long.
        var said: String
    }

    /// Your login shell's PATH, asked once. The agent starts from launchd with a bare one, and a
    /// script of yours expects the tools your terminal finds.
    static let path: String = {
        let fallback = Shell.searchPath.joined(separator: ":")
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let isFish = (shell as NSString).lastPathComponent == "fish"
        let script = isFish ? "printf '\\n__PERLA_PATH__%s__\\n' (string join : $PATH)" : "printf '\\n__PERLA_PATH__%s__\\n' \"$PATH\""
        guard let result = try? Shell.run(shell, ["-lic", script], timeout: 15),
              let line = result.stdout.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("__PERLA_PATH__") && $0.hasSuffix("__") }) else {
            return fallback
        }
        let found = line.dropFirst("__PERLA_PATH__".count).dropLast(2).split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (found + Shell.searchPath).filter { seen.insert($0).inserted }.joined(separator: ":")
    }()

    private static var environment: [String: String] {
        var environment = Shell.environment
        environment["PATH"] = path
        // It isn't a bot's brain and isn't inside a terminal of the engine.
        for name in ["HC_TERMINAL_ID", "PERLA_BOT", "PERLA_READONLY"] { environment.removeValue(forKey: name) }
        return environment
    }

    /// A program by its whole path, or found by its bare name on your PATH.
    private static func program(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        return path.split(separator: ":").map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// One command as its words. A script runs in its own folder, as it would from your terminal there;
    /// a program found by its bare name runs in `folder`, or in your home.
    static func run(_ words: [String], timeout: TimeInterval, folder: String? = nil) -> Outcome {
        guard let first = words.first, let program = program(first) else {
            return Outcome(status: 127, said: "\(words.first ?? "It") isn't a program this Mac can run.")
        }
        let folder = first.hasPrefix("/") ? (program as NSString).deletingLastPathComponent : folder ?? NSHomeDirectory()
        return finish { try Shell.run(program, Array(words.dropFirst()), cwd: folder, timeout: timeout, environment: environment) }
    }

    /// A full bot's check: a line for your shell, in the folder the bot stood in when it set it.
    static func shell(_ command: String, folder: String, timeout: TimeInterval) -> Outcome {
        finish { try Shell.run("/bin/sh", ["-c", command], cwd: folder, timeout: timeout, environment: environment) }
    }

    private static func finish(_ work: () throws -> Shell.Result) -> Outcome {
        do {
            let result = try work()
            var said = result.combined
            if said.count > 12_000 { said = said.prefix(4_000) + "\n… (\(said.count - 12_000) characters left out) …\n" + said.suffix(8_000) }
            return Outcome(status: result.status, said: said)
        } catch {
            return Outcome(status: 127, said: String(describing: error))
        }
    }
}
