import Foundation

/// Terminals that run in the same folder, such as every agent working on one project.
public struct HerdrFolder: Identifiable, Sendable, Hashable {
    /// A terminal, with the helpers it started under it, as the inbox shows them.
    public struct Item: Identifiable, Sendable, Hashable {
        public let terminal: HerdrTerminal
        public let helpers: [HerdrTerminal]
        public var id: String { terminal.address }
    }

    public let path: String
    public let name: String
    public let items: [Item]
    public var id: String { path }

    /// Groups live terminals by where they are now: A to Z, agents before terminals. Two folders with
    /// the same name also show their parent. Helpers sit under the agent that started them.
    public static func group(_ terminals: [HerdrTerminal], home: String?) -> [HerdrFolder] {
        let live = terminals.filter(\.isLive)
        let addresses = Set(live.map(\.address))
        let tops = live.filter { $0.parent.map { !addresses.contains($0) } ?? true }
        let groups = Dictionary(grouping: tops, by: \.folder)
        let names = groups.keys.map { name(of: $0, home: home) }
        let repeated = Set(names.filter { name in names.count { $0 == name } > 1 })
        return groups.map { path, members in
            var name = name(of: path, home: home)
            if repeated.contains(name) {
                let parent = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                if !parent.isEmpty, parent != "/" { name = "\(parent)/\(name)" }
            }
            let items = members
                .sorted { a, b in
                    if a.isAgent != b.isAgent { return a.isAgent }
                    return HerdrStore.isOrdered(a.address, b.address)
                }
                .map { top in
                    Item(terminal: top, helpers: live.filter { $0.parent == top.address }.sorted { HerdrStore.isOrdered($0.address, $1.address) })
                }
            return HerdrFolder(path: path, name: name, items: items)
        }
        .sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.path < b.path : order == .orderedAscending
        }
    }

    /// The folder's last part, "Home" for a home folder.
    public static func name(of path: String, home: String?) -> String {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        if trimmed.isEmpty { return "Unknown Folder" }
        if trimmed == "~" || trimmed == home || trimmed.range(of: #"^/Users/[^/]+$"#, options: .regularExpression) != nil { return "Home" }
        return (trimmed as NSString).lastPathComponent
    }
}

extension HerdrStore {
    /// This Mac's terminals by the folder they run in.
    public var folders: [HerdrFolder] { HerdrFolder.group(Array(terminals.values), home: home) }
}
