import Darwin
import Foundation
import PerlaKit

/// Only a session named by the foreground process or a transcript opened by it may appear here.
enum SessionHistory {
    static func page(provider: SessionProvider, pid: Int32, hint: UUID?, cursor: SessionCursor?, older: Bool) throws -> SessionPage? {
        guard pid > 1, let file = source(provider: provider, pid: pid, hint: hint) else { return nil }
        return try read(file, provider: provider, cursor: cursor, older: older)
    }

    private static func source(provider: SessionProvider, pid: Int32, hint: UUID?) -> URL? {
        let home = URL(fileURLWithPath: PathPolicy.home)
        let root: URL
        var sessionID: UUID?
        switch provider {
        case .claude:
            let config = directory("CLAUDE_CONFIG_DIR", default: home.appendingPathComponent(".claude"))
            root = config.appendingPathComponent("projects")
            let file = config.appendingPathComponent("sessions/\(pid).json")
            if let data = try? Data(contentsOf: file), let record = JSON.parse(data),
               record["pid"].int == Int(pid), let value = record["sessionId"].string {
                sessionID = UUID(uuidString: value)
            }
        case .codex:
            root = directory("CODEX_HOME", default: home.appendingPathComponent(".codex")).appendingPathComponent("sessions")
        case .grok:
            root = directory("GROK_HOME", default: home.appendingPathComponent(".grok")).appendingPathComponent("sessions")
            sessionID = hint
            if sessionID == nil, let data = try? Data(contentsOf: root.deletingLastPathComponent().appendingPathComponent("active_sessions.json")),
               let rows = JSON.parse(data)?.array {
                let matches = rows.filter { $0["pid"].int == Int(pid) }
                if matches.count == 1, let id = matches[0]["session_id"].string { sessionID = UUID(uuidString: id) }
            }
        }

        if let sessionID {
            let id = sessionID.uuidString.lowercased()
            let suffix = provider == .claude ? "\(id).jsonl" : "\(id)/updates.jsonl"
            let groups = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            let matches = groups.map { $0.appendingPathComponent(suffix) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if matches.count == 1 { return matches[0] }
        }
        let prefix = root.resolvingSymlinksInPath().path + "/"
        func matching(_ pid: Int32) -> Set<URL> {
            Set(openPaths(pid).compactMap { path in
                guard path.hasSuffix(".jsonl") else { return nil }
                let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                guard file.path.hasPrefix(prefix) else { return nil }
                switch provider {
                case .claude:
                    guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                          file.pathExtension == "jsonl", file.deletingLastPathComponent().deletingLastPathComponent().path + "/" == prefix else { return nil }
                case .codex:
                    guard file.lastPathComponent.hasPrefix("rollout-"), file.pathExtension == "jsonl" else { return nil }
                case .grok:
                    guard file.lastPathComponent == "updates.jsonl" else { return nil }
                }
                return file
            })
        }
        let direct = matching(pid)
        if !direct.isEmpty { return direct.count == 1 ? direct.first : nil }
        // Some CLI launchers keep a single native worker as their child.
        var children = [Int32](repeating: 0, count: 2)
        let bytes = proc_listchildpids(pid, &children, Int32(2 * MemoryLayout<Int32>.stride))
        guard bytes == MemoryLayout<Int32>.stride else { return nil }
        let child = matching(children[0])
        return child.count == 1 ? child.first : nil
    }

    private static func directory(_ variable: String, default fallback: URL) -> URL {
        guard let path = ProcessInfo.processInfo.environment[variable], path.hasPrefix("/") else { return fallback }
        return URL(fileURLWithPath: path)
    }

    private static func openPaths(_ pid: Int32) -> [String] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: .init(), count: min(8192, Int(bytes) / stride + 8))
        let count = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        return fds.prefix(Int(count) / stride).compactMap { fd in
            guard fd.proc_fdtype == PROX_FDTYPE_VNODE else { return nil }
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, Int32(MemoryLayout.size(ofValue: info))) > 0 else { return nil }
            return withUnsafeBytes(of: &info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    static func read(_ file: URL, provider: SessionProvider, cursor: SessionCursor?, older: Bool) throws -> SessionPage {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var stat = Darwin.stat()
        guard fstat(handle.fileDescriptor, &stat) == 0 else { throw AgentError("Couldn't read the session history.") }
        let fileID = "\(stat.st_dev)-\(stat.st_ino)"
        let size = UInt64(max(0, stat.st_size))
        let valid = cursor.map { $0.file == fileID && $0.offset <= size } ?? false
        let backwards = !valid || older
        let budget: UInt64 = 256 * 1024
        var start: UInt64
        var end: UInt64
        if backwards {
            end = older && valid ? cursor!.offset : size
            start = end - min(end, budget)
        } else {
            start = cursor!.offset
            end = min(size, start + budget)
        }
        // The first byte of a page is always at a line boundary. Read through a long
        // record in bounded chunks, keeping at most 4 MB of its contents.
        func lineStart(_ position: UInt64) throws -> UInt64 {
            var pos = position
            while pos > 0 {
                let length = min(pos, 32768)
                try handle.seek(toOffset: pos - length)
                let bytes = try handle.read(upToCount: Int(length)) ?? Data()
                if let newline = bytes.lastIndex(of: 10) { return pos - length + UInt64(newline) + 1 }
                pos -= length
            }
            return 0
        }
        if backwards { start = try lineStart(start) }
        try handle.seek(toOffset: start)
        var items: [ChatItem] = [], record = Data()
        var position = start, completed = start, tooLarge = false
        while position < size && (position < end || (!backwards && completed < end)) {
            let limit = backwards ? end : size
            let length = min(32768, limit - position)
            guard length > 0, let bytes = try handle.read(upToCount: Int(length)), !bytes.isEmpty else { break }
            var lower = bytes.startIndex
            while lower < bytes.endIndex {
                let newline = bytes[lower...].firstIndex(of: 10)
                let upper = newline ?? bytes.endIndex
                if !tooLarge {
                    if record.count + upper - lower <= 4 * 1024 * 1024 { record.append(bytes[lower..<upper]) }
                    else { tooLarge = true; record.removeAll() }
                }
                position += UInt64(upper - lower)
                guard let newline else { break }
                if !tooLarge, let obj = (try? JSONSerialization.jsonObject(with: record)) as? [String: Any] {
                    items += entries(obj, provider: provider, id: String(completed))
                }
                position += 1
                completed = position
                record.removeAll(keepingCapacity: !tooLarge)
                tooLarge = false
                lower = newline + 1
                if !backwards && completed >= end { break }
            }
        }
        return SessionPage(start: .init(file: fileID, offset: start), end: .init(file: fileID, offset: completed),
                           reset: !valid, items: items)
    }

    static func entries(_ row: [String: Any], provider: SessionProvider, id: String) -> [ChatItem] {
        if provider == .claude { return Transcript.parseEntry(row, fallbackID: id) }
        if provider == .codex {
            guard let payload = row["payload"] as? [String: Any], let type = payload["type"] as? String else { return [] }
            switch (row["type"] as? String, type) {
            case ("event_msg", "user_message"), ("event_msg", "agent_message"):
                guard let text = payload["message"] as? String, !text.isEmpty else { return [] }
                return [ChatItem(id: id, kind: type == "user_message" ? .user : .assistant, text: text)]
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
                let args = payload["arguments"] as? String ?? payload["input"] as? String ?? ""
                let name = payload["name"] as? String ?? "Tool"
                let cmd = JSON.parse(Data(args.utf8))?["cmd"].string ?? args
                return [ChatItem(id: id, kind: .toolUse, text: String(cmd.prefix(4000)), toolName: name, toolCallID: payload["call_id"] as? String)]
            case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
                let output = payload["output"] as? String ?? ""
                return [ChatItem(id: id, kind: .toolResult, text: String(output.prefix(4000)), toolCallID: payload["call_id"] as? String)]
            default: return []
            }
        }
        let params = row["params"] as? [String: Any] ?? row
        let update = params["update"] as? [String: Any] ?? params
        let type = update["sessionUpdate"] as? String ?? update["session_update"] as? String
        switch type {
        case "user_message_chunk", "agent_message_chunk":
            guard let content = update["content"] as? [String: Any], content["type"] as? String == "text",
                  let text = content["text"] as? String else { return [] }
            return [ChatItem(id: id, kind: type == "user_message_chunk" ? .user : .assistant, text: text)]
        case "tool_call", "tool_call_update":
            let name = update["title"] as? String
            let status = update["status"] as? String
            return [ChatItem(id: id, kind: type == "tool_call" ? .toolUse : .toolResult, text: name ?? status ?? "Tool",
                             toolName: name, toolCallID: update["toolCallId"] as? String, isError: status == "failed")]
        default: return []
        }
    }
}
