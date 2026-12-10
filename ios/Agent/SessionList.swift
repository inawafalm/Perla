import Darwin
import Foundation
import PerlaKit

/// The conversations agents had in a folder, newest first, read from their own records: Claude Code's
/// `projects/<folder>/<id>.jsonl` and Codex's dated `sessions/…/rollout-*.jsonl`. Only the start of
/// each file is read, for a title.
enum SessionList {
    static func recent(folder: String, limit: Int) -> [PastSession] {
        let all = claude(folder: folder, limit: limit) + codex(folder: folder, limit: limit)
        return Array(all.sorted { $0.date > $1.date }.prefix(limit))
    }

    // MARK: Claude Code

    private static func claude(folder: String, limit: Int) -> [PastSession] {
        let config = directory("CLAUDE_CONFIG_DIR", default: home.appendingPathComponent(".claude"))
        // Claude Code names a folder's records after its path, every other character a dash.
        let name = String(folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let records = config.appendingPathComponent("projects").appendingPathComponent(name)
        let running = runningClaude(config)
        var sessions: [PastSession] = []
        for (file, date) in newest(in: records, limit: limit * 2) where file.pathExtension == "jsonl" {
            let id = file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id) != nil, let title = claudeTitle(file) else { continue }
            sessions.append(PastSession(id: id, provider: .claude, title: title, date: date, pid: running[id.lowercased()]))
            if sessions.count == limit { break }
        }
        return sessions
    }

    /// The name it was given (`/rename`), its summary, else the first thing you asked.
    private static func claudeTitle(_ file: URL) -> String? {
        var first: String?
        for row in head(file) {
            if let title = row["customTitle"] as? String, !title.isEmpty { return line(title) }
            if row["type"] as? String == "summary", let summary = row["summary"] as? String, !summary.isEmpty { return line(summary) }
            if first == nil, row["type"] as? String == "user", row["isMeta"] as? Bool != true, row["isSidechain"] as? Bool != true {
                for item in Transcript.parseEntry(row, fallbackID: "") where item.kind == .user {
                    first = line(item.text)
                    break
                }
            }
        }
        return first
    }

    /// Session id → the Claude Code still running it, from its `sessions/<pid>.json`.
    private static func runningClaude(_ config: URL) -> [String: Int32] {
        let folder = config.appendingPathComponent("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var running: [String: Int32] = [:]
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), let record = JSON.parse(data),
                  let pid = record["pid"].int, let id = record["sessionId"].string, kill(Int32(pid), 0) == 0 else { continue }
            running[id.lowercased()] = Int32(pid)
        }
        return running
    }

    // MARK: Codex

    private static func codex(folder: String, limit: Int) -> [PastSession] {
        let root = directory("CODEX_HOME", default: home.appendingPathComponent(".codex")).appendingPathComponent("sessions")
        var sessions: [PastSession] = []
        var looked = 0
        // Year, month and day folders, the newest first; a few hundred files at most.
        for year in children(root) {
            for month in children(year) {
                for day in children(month) {
                    for (file, date) in newest(in: day, limit: 200) where file.lastPathComponent.hasPrefix("rollout-") {
                        looked += 1
                        if looked > 300 || sessions.count == limit { return sessions }
                        guard let found = codexSession(file, folder: folder, date: date) else { continue }
                        sessions.append(found)
                    }
                }
            }
        }
        return sessions
    }

    private static func codexSession(_ file: URL, folder: String, date: Date) -> PastSession? {
        let rows = head(file)
        guard let meta = rows.first(where: { $0["type"] as? String == "session_meta" })?["payload"] as? [String: Any],
              meta["cwd"] as? String == folder, let id = meta["id"] as? String else { return nil }
        let asked = rows.lazy.compactMap { row -> String? in
            guard let payload = row["payload"] as? [String: Any], row["type"] as? String == "event_msg",
                  payload["type"] as? String == "user_message", let text = payload["message"] as? String else { return nil }
            return text
        }.first
        return PastSession(id: id, provider: .codex, title: line(asked ?? "Codex session"), date: date)
    }

    // MARK: Files

    private static var home: URL { URL(fileURLWithPath: PathPolicy.home) }

    private static func directory(_ variable: String, default fallback: URL) -> URL {
        guard let path = ProcessInfo.processInfo.environment[variable], path.hasPrefix("/") else { return fallback }
        return URL(fileURLWithPath: path)
    }

    /// A folder's files by when they last changed, newest first.
    private static func newest(in folder: URL, limit: Int) -> [(URL, Date)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        return files.compactMap { file -> (URL, Date)? in
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, let date = values?.contentModificationDate else { return nil }
            return (file, date)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(limit).map { $0 }
    }

    /// Sub-folders, the last by name first: Codex names them by date.
    private static func children(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// The rows in a file's first 256 KB.
    private static func head(_ file: URL) -> [[String: Any]] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256 * 1024) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }

    /// One line of at most 120 characters.
    private static func line(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 120 ? String(trimmed.prefix(119)) + "…" : trimmed
    }
}
