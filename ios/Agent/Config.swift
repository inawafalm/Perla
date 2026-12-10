import Foundation
import MachO
import PerlaKit

/// 0.2.0 has bots; 0.3.0 gives them voices; 0.3.1 a model for a bot's brain and a list of each provider's speech models.
/// 0.4.0 has live calls and speaks through realtime voice models.
/// 0.5.0 lets a bot send voice messages, be set to answer with them, and ring you.
let agentVersion = "0.9.4"

/// The linker's UUID, read from this process's own image, so a running agent
/// keeps reporting what it was built as after its file is replaced on disk.
let agentBuild: String = {
    guard let header = _dyld_get_image_header(0) else { return "unknown" }
    var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
    for _ in 0..<header.pointee.ncmds {
        let load = command.load(as: load_command.self)
        if load.cmd == UInt32(LC_UUID) {
            return UUID(uuid: command.load(as: uuid_command.self).uuid).uuidString
        }
        command = command.advanced(by: Int(load.cmdsize))
    }
    return "unknown"
}()

/// ~/.perladev/config.json — created on first run with a random token.
struct AgentConfig: Codable {
    var token: String
    var port: UInt16
    /// Folders scanned for git projects.
    var projectRoots: [String]
    /// Also accept connections from the LAN, not just Tailscale and localhost.
    var allowLAN: Bool
    /// Whether phones may connect at all. Absent in older files, meaning yes.
    var phoneAccess: Bool?

    var isPhoneAccessOn: Bool { phoneAccess ?? true }
    /// The APNs key that lets this Mac push to the phone, from `perladev-agent apns-key`.
    var apns: APNsKey?
    /// Where each paired phone can be reached with pushes. Unpairing forgets them.
    var pushDevices: [PushRegistration]?

    struct APNsKey: Codable, Equatable {
        /// The .p8 file, copied next to this config.
        var path: String
        var keyID: String
        var teamID: String
    }

    static let directory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".perladev")
    static let fileURL = directory.appendingPathComponent("config.json")
    static let claudeSettingsURL = directory.appendingPathComponent("claude-settings.json")

    static func loadOrCreate() throws -> AgentConfig {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        if let data = try? Data(contentsOf: fileURL),
           let config = try? JSONDecoder().decode(AgentConfig.self, from: data) {
            return config
        }
        let home = NSHomeDirectory()
        let candidates = ["Desktop", "Developer", "Projects", "Documents/GitHub", "src", "code"]
            .map { home + "/" + $0 }
            .filter { fm.fileExists(atPath: $0) }
        let config = AgentConfig(token: randomToken(), port: PDProtocol.defaultPort,
                                 projectRoots: candidates, allowLAN: false)
        try config.save()
        return config
    }

    /// Changes the saved file, keeping whatever else is in it.
    static func update(_ change: (inout AgentConfig) -> Void) throws {
        var config = try loadOrCreate()
        change(&config)
        try config.save()
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.fileURL.path)
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Paths the phone may touch: anything inside the user's home folder.
enum PathPolicy {
    static let home = NSHomeDirectory()

    static func resolve(_ raw: String) throws -> String {
        let expanded = (raw as NSString).expandingTildeInPath
        let path = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
        guard path == home || path.hasPrefix(home + "/") else {
            throw AgentError("Path is outside your home folder: \(raw)")
        }
        return path
    }
}

struct AgentError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
