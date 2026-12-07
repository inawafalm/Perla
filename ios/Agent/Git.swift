import Foundation
import PerlaKit

/// Git via the git CLI, so the user's credentials, hooks and config all apply.
enum Git {
    private static func repoPath(_ repo: String) throws -> String {
        let path = try PathPolicy.resolve(repo)
        guard FileManager.default.fileExists(atPath: path + "/.git") else {
            throw AgentError("Not a git repository: \(path)")
        }
        return path
    }

    private static func git(_ repo: String, _ args: [String]) throws -> String {
        try Shell.check("git", ["-c", "color.ui=false", "-c", "core.quotepath=false"] + args, cwd: repoPath(repo))
    }

    static func status(_ repo: String) throws -> GitStatus {
        let out = try git(repo, ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"])
        var branch = "HEAD", upstream: String?, ahead = 0, behind = 0
        var files: [GitFileChange] = []

        var fields = out.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let entry = fields.next() {
            let line = String(entry)
            if line.hasPrefix("# branch.head ") {
                branch = String(line.dropFirst("# branch.head ".count))
            } else if line.hasPrefix("# branch.upstream ") {
                upstream = String(line.dropFirst("# branch.upstream ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.split(separator: " ")
                ahead = Int(parts[2].dropFirst()) ?? 0
                behind = Int(parts[3].dropFirst()) ?? 0
            } else if line.hasPrefix("? ") {
                files.append(GitFileChange(path: String(line.dropFirst(2)), index: "?", worktree: "?", conflicted: false))
            } else if let kind = line.first, "12u".contains(kind) {
                // Fields before the path: 1 → 8, 2 → 9, u → 10.
                let skip = kind == "1" ? 8 : kind == "2" ? 9 : 10
                let parts = line.split(separator: " ", maxSplits: skip, omittingEmptySubsequences: false)
                guard parts.count == skip + 1 else { continue }
                let xy = Array(parts[1])
                files.append(GitFileChange(path: String(parts[skip]), index: xy[0], worktree: xy[1], conflicted: kind == "u"))
                if kind == "2" { _ = fields.next() } // original path of a rename
            }
        }
        return GitStatus(branch: branch, upstream: upstream, ahead: ahead, behind: behind,
                         files: files.sorted { $0.path < $1.path })
    }

    static func diff(_ repo: String, path: String?, staged: Bool, untracked: Bool) throws -> String {
        let limit = 512 * 1024
        let text: String
        if untracked, let path {
            // `--no-index` exits 1 when files differ, so don't treat that as failure.
            text = try Shell.run("git", ["diff", "--no-color", "--no-index", "--", "/dev/null", path], cwd: repoPath(repo)).stdout
        } else {
            var args = ["diff", "--no-color"]
            if staged { args.append("--cached") }
            if let path { args += ["--", path] }
            text = try git(repo, args)
        }
        return text.count > limit ? String(text.prefix(limit)) + "\n… diff truncated" : text
    }

    static func log(_ repo: String, limit: Int) throws -> [GitCommit] {
        let format = ["%H", "%h", "%an", "%at", "%D", "%s"].joined(separator: "%x1f") + "%x1e"
        let out = try git(repo, ["log", "-n", String(min(max(limit, 1), 500)), "--format=\(format)"])
        return out.split(separator: "\u{1e}").compactMap { record in
            let f = record.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 6 else { return nil }
            return GitCommit(hash: f[0], shortHash: f[1], author: f[2],
                             date: Date(timeIntervalSince1970: TimeInterval(f[3]) ?? 0), refs: f[4], subject: f[5])
        }
    }

    static func branches(_ repo: String) throws -> [GitBranch] {
        let format = "%(refname)%1f%(refname:short)%1f%(HEAD)%1f%(upstream:short)%1f%(upstream:track)"
        let out = try git(repo, ["for-each-ref", "--sort=-committerdate", "--format=\(format)", "refs/heads", "refs/remotes"])
        return out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5, !f[0].hasSuffix("/HEAD") else { return nil }
            return GitBranch(name: f[1], isCurrent: f[2] == "*", isRemote: f[0].hasPrefix("refs/remotes/"),
                             upstream: f[3].isEmpty ? nil : f[3], track: f[4])
        }
    }

    static func stage(_ repo: String, _ paths: [String]) throws -> String {
        try git(repo, ["add", "--"] + paths)
    }

    static func unstage(_ repo: String, _ paths: [String]) throws -> String {
        try git(repo, ["restore", "--staged", "--"] + paths)
    }

    /// Reverts unstaged changes to tracked files. Untracked files are never deleted.
    static func discard(_ repo: String, _ paths: [String]) throws -> String {
        try git(repo, ["restore", "--worktree", "--"] + paths)
    }

    static func commit(_ repo: String, message: String) throws -> String {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentError("Commit message is empty")
        }
        return try git(repo, ["commit", "-m", message])
    }

    static func checkout(_ repo: String, branch: String) throws -> String {
        try git(repo, ["switch", branch])
    }

    static func push(_ repo: String) throws -> String {
        let status = try status(repo)
        let args = status.upstream == nil ? ["push", "-u", "origin", "HEAD"] : ["push"]
        let result = try Shell.run("git", args, cwd: repoPath(repo))
        guard result.ok else { throw AgentError(result.combined) }
        return result.combined.isEmpty ? "Pushed" : result.combined
    }

    static func pull(_ repo: String) throws -> String {
        let result = try Shell.run("git", ["pull", "--ff-only"], cwd: repoPath(repo))
        guard result.ok else { throw AgentError(result.combined) }
        return result.combined
    }
}

enum Projects {
    private static let skipped: Set<String> = ["node_modules", "Pods", "DerivedData", "build", "target", "dist",
                                               "Library", "Applications", "Movies", "Music", "Pictures"]

    /// Git repositories up to four levels below each root, most recently touched first.
    static func scan(roots: [String]) -> [Project] {
        var found: [String: Project] = [:]
        for root in roots {
            walk(URL(fileURLWithPath: (root as NSString).expandingTildeInPath), depth: 0, into: &found)
        }
        return found.values.sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
    }

    private static func walk(_ dir: URL, depth: Int, into found: inout [String: Project]) {
        let fm = FileManager.default
        let gitURL = dir.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: gitURL.path, isDirectory: &isDir) {
            var branch: String?
            var modified: Date?
            if isDir.boolValue {
                let head = (try? String(contentsOf: gitURL.appendingPathComponent("HEAD"), encoding: .utf8)) ?? ""
                if head.hasPrefix("ref: refs/heads/") {
                    branch = head.dropFirst("ref: refs/heads/".count).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                modified = (try? fm.attributesOfItem(atPath: gitURL.appendingPathComponent("index").path))?[.modificationDate] as? Date
            }
            found[dir.path] = Project(path: dir.path, name: dir.lastPathComponent, branch: branch, lastModified: modified)
        }
        guard depth < 4,
              let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return }
        for child in children where !skipped.contains(child.lastPathComponent) {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            walk(child, depth: depth + 1, into: &found)
        }
    }
}
