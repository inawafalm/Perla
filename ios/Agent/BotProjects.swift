import Foundation
import PerlaKit

/// What happened in a project since a bot last looked, in words for the bot (`perla changes`). A
/// project is whatever folder you gave it: a git repository, a folder of several, or plain files.
/// Runs off the agent's queue.
enum ProjectChanges {
    /// Folders that hold what was built or fetched, not what someone wrote.
    private static let skipped: Set<String> = ["node_modules", "build", "Build", "DerivedData", "Pods", "dist", "target", "vendor", "venv", "__pycache__"]

    private static func git(_ folder: String, _ arguments: [String]) -> String? {
        // A repository's own settings can name a program for git to run; looking doesn't need one.
        let quiet = ["-c", "core.fsmonitor=false", "-c", "color.ui=false", "-c", "core.quotepath=false", "--no-optional-locks"]
        guard let result = try? Shell.run("git", ["-C", folder] + quiet + arguments, timeout: 20), result.ok else { return nil }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isRepository(_ folder: String) -> Bool {
        git(folder, ["rev-parse", "--is-inside-work-tree"]) == "true"
    }

    static func report(_ project: String, since: Date, first: Bool) -> String {
        let name = (project as NSString).lastPathComponent
        let from = first ? "the last 7 days" : "since you last looked (\(BotText.minute(since)))"
        var parts: [String] = []
        if isRepository(project) {
            parts.append(repository(project, since: since, label: nil))
        } else {
            // A folder of projects: each repository in it, then the files beside them.
            let children = ((try? FileManager.default.contentsOfDirectory(atPath: project)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
            let repositories = children.filter { FileManager.default.fileExists(atPath: "\(project)/\($0)/.git") }.prefix(20)
            for child in repositories {
                let said = repository("\(project)/\(child)", since: since, label: child)
                if !said.isEmpty { parts.append(said) }
            }
            let files = changedFiles(project, since: since, skipping: Set(repositories))
            if !files.isEmpty { parts.append("Files that changed\(repositories.isEmpty ? "" : " outside those"):\n" + files) }
        }
        let body = parts.filter { !$0.isEmpty }.joined(separator: "\n")
        return "\(name), \(from):\n" + (body.isEmpty ? "  Nothing changed." : body)
    }

    /// A repository's commits since then, and what isn't committed. Empty when there's neither.
    private static func repository(_ folder: String, since: Date, label: String?) -> String {
        let stamp = ISO8601DateFormatter().string(from: since)
        let commits = git(folder, ["log", "--since=\(stamp)", "-n", "40", "--date=format:%Y-%m-%d %H:%M", "--pretty=format:%h  %ad  %an  %s", "--", "."]) ?? ""
        let pending = (git(folder, ["status", "--short", "--", "."]) ?? "").split(whereSeparator: \.isNewline).map(String.init)
        guard !commits.isEmpty || !pending.isEmpty else { return "" }
        var lines: [String] = []
        if let label {
            let branch = git(folder, ["branch", "--show-current"]) ?? ""
            lines.append("\(label)\(branch.isEmpty ? "" : " (branch \(branch))"):")
        }
        if !commits.isEmpty {
            lines.append("  Commits:")
            lines += commits.split(whereSeparator: \.isNewline).map { "    \($0)" }
        }
        if !pending.isEmpty {
            lines.append("  Not committed: \(pending.count) \(pending.count == 1 ? "file" : "files")")
            lines += pending.prefix(15).map { "    \($0)" }
            if pending.count > 15 { lines.append("    and \(pending.count - 15) more") }
        }
        return lines.joined(separator: "\n")
    }

    /// The files written since then, newest first, for a folder git doesn't keep.
    private static func changedFiles(_ folder: String, since: Date, skipping: Set<String>) -> String {
        // As the walk names it: a folder reached through a link is named by where the link points.
        let root = URL(fileURLWithPath: folder).resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return "" }
        var found: [(path: String, date: Date)] = [], seen = 0
        for case let url as URL in walker {
            seen += 1
            // A very large folder is looked at only so far.
            if seen > 40_000 { break }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            let path = url.resolvingSymlinksInPath().path
            let relative = path.hasPrefix(root.path + "/") ? String(path.dropFirst(root.path.count + 1)) : url.lastPathComponent
            if values?.isDirectory == true {
                if skipped.contains(url.lastPathComponent) || (skipping.contains(relative)) { walker.skipDescendants() }
                continue
            }
            if let date = values?.contentModificationDate, date > since { found.append((relative, date)) }
        }
        found.sort { $0.date > $1.date }
        var lines = found.prefix(40).map { "    \(BotText.minute($0.date))  \($0.path)" }
        if found.count > 40 { lines.append("    and \(found.count - 40) more") }
        return lines.joined(separator: "\n")
    }
}
