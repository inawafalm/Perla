import Foundation
import PerlaKit

/// Turns Claude Code's JSONL transcript into chat items.
enum Transcript {
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parse(_ data: Data) -> [ChatItem] {
        var items: [ChatItem] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            items += parseEntry(obj)
        }
        return items
    }

    static func parseEntry(_ obj: [String: Any], fallbackID: String? = nil) -> [ChatItem] {
        let uuid = obj["uuid"] as? String ?? fallbackID ?? UUID().uuidString
        let date = (obj["timestamp"] as? String).flatMap { isoFormatter.date(from: $0) }
        // Where Claude Code compacted the conversation: one quiet line, as its own terminal shows.
        if obj["type"] as? String == "system", obj["subtype"] as? String == "compact_boundary", (obj["isSidechain"] as? Bool) != true {
            return [ChatItem(id: uuid, kind: .system, text: "Conversation compacted", timestamp: date)]
        }
        guard let type = obj["type"] as? String, type == "user" || type == "assistant",
              let message = obj["message"] as? [String: Any],
              (obj["isSidechain"] as? Bool) != true,
              // The summary Claude Code writes for itself after compacting ("This session is being
              // continued from a previous conversation…"). It's for the model, not a message from you.
              (obj["isCompactSummary"] as? Bool) != true, (obj["isVisibleInTranscriptOnly"] as? Bool) != true
        else { return [] }
        let isMeta = obj["isMeta"] as? Bool ?? false

        if let text = message["content"] as? String {
            guard !isMeta else { return [] }
            if type == "assistant" { return [ChatItem(id: uuid, kind: .assistant, text: text, timestamp: date)] }
            return [userTextItem(id: uuid, text: text, date: date)].compactMap { $0 }
        }
        guard let blocks = message["content"] as? [[String: Any]] else { return [] }

        var items: [ChatItem] = []
        for (i, block) in blocks.enumerated() {
            let id = "\(uuid)#\(i)"
            switch block["type"] as? String {
            case "text":
                let text = block["text"] as? String ?? ""
                guard !text.isEmpty else { continue }
                if type == "assistant" {
                    items.append(ChatItem(id: id, kind: .assistant, text: text, timestamp: date))
                } else if !isMeta, let item = userTextItem(id: id, text: text, date: date) {
                    items.append(item)
                }
            case "tool_use":
                let name = block["name"] as? String ?? "Tool"
                let input = block["input"] as? [String: Any] ?? [:]
                items.append(ChatItem(id: id, kind: .toolUse, text: summarize(tool: name, input: input),
                                      toolName: name, toolCallID: block["id"] as? String, timestamp: date))
            case "tool_result":
                let text = resultText(block["content"])
                items.append(ChatItem(id: id, kind: .toolResult, text: String(text.prefix(4000)),
                                      toolCallID: block["tool_use_id"] as? String, isError: block["is_error"] as? Bool ?? false, timestamp: date))
            default:
                continue // thinking, images, …
            }
        }
        return items
    }

    /// Slash-command echoes and local command output show as system lines.
    private static func userTextItem(id: String, text: String, date: Date?) -> ChatItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("<command-name>") || trimmed.hasPrefix("<local-command") || trimmed.hasPrefix("<command-message>") {
            let cleaned = trimmed.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : ChatItem(id: id, kind: .system, text: cleaned, timestamp: date)
        }
        if trimmed.hasPrefix("<system-reminder>") { return nil }
        return ChatItem(id: id, kind: .user, text: trimmed, timestamp: date)
    }

    private static func resultText(_ content: Any?) -> String {
        if let s = content as? String { return s }
        if let blocks = content as? [[String: Any]] {
            return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }

    /// One readable line for a tool call, e.g. the Bash command or the edited file.
    static func summarize(tool: String, input: [String: Any]) -> String {
        for key in ["command", "file_path", "notebook_path", "url", "pattern", "query", "description", "prompt", "plan"] {
            if let value = input[key] as? String, !value.isEmpty {
                return String(value.prefix(1500))
            }
        }
        guard !input.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
        else { return tool }
        return String(String(decoding: data, as: UTF8.self).prefix(1500))
    }
}
