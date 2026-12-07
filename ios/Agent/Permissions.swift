import AppKit
import ApplicationServices
import PerlaKit

/// The macOS privacy permissions the agent's own code depends on. Runs in the
/// `serve` process, since macOS attributes a permission to the process using it.
enum Permissions {
    private static let settings = "x-apple.systempreferences:com.apple.preference.security?"
    private static let systemEvents = "com.apple.systemevents"
    private static let folderServices = ["kTCCServiceSystemPolicyDesktopFolder",
                                         "kTCCServiceSystemPolicyDocumentsFolder",
                                         "kTCCServiceSystemPolicyDownloadsFolder"]

    /// Opens System Settings on this Mac where one of `current()` is turned on. Only these panes,
    /// whatever a phone asks for.
    static func openSettings(_ id: String) throws {
        let panes = ["screen": "Privacy_ScreenCapture", "accessibility": "Privacy_Accessibility",
                     "automation": "Privacy_Automation", "files": "Privacy_FilesAndFolders",
                     "pasteboard": "Privacy_Pasteboard"]
        guard let url = panes[id].flatMap({ URL(string: settings + $0) }) else { throw AgentError("No permission called \(id)") }
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
    }

    /// None of these checks shows a prompt. Slow enough to stay off the agent queue.
    static func current() -> [MacPermission] {
        var list = [
            MacPermission(id: "screen", name: "Screen Recording",
                          why: "Streams this Mac's screen to your phone.",
                          granted: CGPreflightScreenCaptureAccess(),
                          settingsURL: settings + "Privacy_ScreenCapture"),
            MacPermission(id: "accessibility", name: "Accessibility",
                          why: "Lets your phone use the mouse and keyboard, and fit windows to its screen.",
                          granted: AXIsProcessTrusted(),
                          settingsURL: settings + "Privacy_Accessibility"),
            MacPermission(id: "automation", name: "Automation (System Events)",
                          why: "Lets your phone sleep, restart or shut down this Mac.",
                          granted: automation(ask: false),
                          settingsURL: settings + "Privacy_Automation"),
            MacPermission(id: "files", name: "Files and Folders",
                          why: "Lets your phone reach projects and files in Desktop, Documents and Downloads.",
                          granted: folderAccess,
                          settingsURL: settings + "Privacy_FilesAndFolders"),
        ]
        if #available(macOS 15.4, *) {
            list.append(MacPermission(id: "pasteboard", name: "Paste from Other Apps",
                                      why: "Lets your phone read this Mac's clipboard without a prompt each time.",
                                      granted: NSPasteboard.general.accessBehavior == .alwaysAllow,
                                      settingsURL: settings + "Privacy_Pasteboard"))
        }
        return list
    }

    /// Shows the system prompt, when macOS still has one to show, and answers
    /// whether the permission is granted now. Can wait for the user.
    static func request(_ id: String) throws -> Bool {
        switch id {
        case "screen":
            return DispatchQueue.main.sync { CGRequestScreenCaptureAccess() }
        case "accessibility":
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            return DispatchQueue.main.sync { AXIsProcessTrustedWithOptions(options) }
        case "automation":
            return automation(ask: true)
        case "files":
            // Only touching a folder makes macOS ask about it.
            for folder in ["Desktop", "Documents", "Downloads"] {
                _ = try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/" + folder)
            }
            return folderAccess
        case "pasteboard":
            guard #available(macOS 15.4, *) else { break }
            let board = NSPasteboard.general
            // Reading is the only thing that asks. The text is thrown away.
            if board.accessBehavior != .alwaysAllow, board.accessBehavior != .alwaysDeny { _ = board.string(forType: .string) }
            return board.accessBehavior == .alwaysAllow
        default:
            break
        }
        throw AgentError("Unknown permission: \(id)")
    }

    /// Whether the agent may send System Events its sleep, restart and shut down events.
    private static func automation(ask: Bool) -> Bool {
        guard let target = NSAppleEventDescriptor(bundleIdentifier: systemEvents).aeDesc else { return false }
        var status = AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, ask)
        // macOS can only answer about a running app, and System Events comes and goes.
        if status == OSStatus(procNotFound) {
            _ = try? Shell.run("/usr/bin/open", ["-g", "-j", "-b", systemEvents], timeout: 5)
            for _ in 0..<10 where status == OSStatus(procNotFound) {
                Thread.sleep(forTimeInterval: 0.2)
                status = AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, ask)
            }
        }
        return status == noErr
    }

    /// There's no public way to ask without showing the prompt, so this uses
    /// the call Finder-style tools use; 0 is granted.
    private static var folderAccess: Bool {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_LAZY),
              let symbol = dlsym(handle, "TCCAccessPreflight")
        else { return false }
        let preflight = unsafeBitCast(symbol, to: Preflight.self)
        return folderServices.allSatisfy { preflight($0 as CFString, nil) == 0 }
    }
}

/// Names peers after their Tailscale node. Answers from a cache and refreshes it
/// in the background, so looking up a name never waits for the subprocess.
final class PeerNames: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String: String] = [:]
    private var fetched = Date.distantPast
    private var refreshing = false

    func refresh() {
        lock.lock()
        defer { lock.unlock() }
        startRefresh(olderThan: 0)
    }

    func device(_ rawAddress: String) -> ConnectedDevice {
        let address = PeerAddress.normalized(rawAddress)
        if PeerAddress.isLoopback(address) { return ConnectedDevice(name: "This Mac", address: address) }
        lock.lock()
        defer { lock.unlock() }
        let name = names[address]
        // A phone that joined the tailnet moments ago is looked up sooner.
        startRefresh(olderThan: name == nil ? 15 : 60)
        return ConnectedDevice(name: name ?? address, address: address)
    }

    /// Called with `lock` held.
    private func startRefresh(olderThan age: TimeInterval) {
        guard !refreshing, Date().timeIntervalSince(fetched) >= age else { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async { [self] in
            let status = SystemInfo.tailscaleStatus()
            lock.lock()
            defer { lock.unlock() }
            if let status { names = status.names }
            fetched = Date()
            refreshing = false
        }
    }
}
