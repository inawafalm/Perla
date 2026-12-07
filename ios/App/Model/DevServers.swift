import Foundation
import Network
import os
import PerlaKit

/// Something listening on a port on a Mac, such as `npm run dev` on localhost:3000, with where it was started.
struct DevServer: Identifiable, Hashable {
    var listener: ListeningPort
    /// The folder its process is in, when the Mac can say.
    var folder: String?

    var id: Int { listener.port }
    var port: Int { listener.port }
    var process: String { listener.process }

    /// The folder's name, which is usually the project: "perla-web". Nil for the home folder and the like,
    /// which say nothing about what it is.
    var place: String? {
        guard let folder, folder != "/", folder.range(of: #"^/Users/[^/]+$"#, options: .regularExpression) == nil else { return nil }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// "node on port 3000 in perla-web"
    var spoken: String { "\(process) on port \(port)" + (place.map { " in \($0)" } ?? "") }
}

extension ListeningPort {
    /// One a browser would open: a port somebody chose, and not a database. The ports the system hands out
    /// itself, 49152 and up, are tools talking to themselves.
    var looksLikeSite: Bool { port < 49152 && !Self.notSites.contains(process) }

    /// As `lsof` names them, whole or cut at nine letters.
    private static let notSites: Set<String> = ["postgres", "redis-server", "redis-ser", "mysqld", "mongod", "memcached"]
}

extension AppModel {
    /// What's listening on this Mac, lowest port first. Throws when the Mac can't say.
    /// `sitesOnly` leaves out what a browser wouldn't open.
    func devServers(sitesOnly: Bool = false) async throws -> [DevServer] {
        guard case .ports(var ports) = try await connection.request(.ports) else { return [] }
        if sitesOnly { ports.removeAll { !$0.looksLikeSite } }
        // Where each was started tells a "node" from another "node". Going without is fine.
        var folders: [String: String] = [:]
        if case .processFolders(let found)? = try? await connection.request(.processFolders(pids: ports.map(\.pid)), timeout: 10) {
            folders = found
        }
        return ports.map { DevServer(listener: $0, folder: folders[String($0.pid)]) }
    }

    /// The address a browser on this device opens for what the Mac serves on a port. It's the port itself
    /// at the address this device reaches the Mac at, which over Tailscale is the Mac's Tailscale address,
    /// so it's the same address every time. A server that only listens on localhost, or doesn't answer
    /// there, gets a port the Mac passes on.
    func address(ofPort port: Int, localOnly: Bool) async throws -> URL {
        let host = pairing?.host
        if !localOnly, let host, await PortProbe.answers(host: host, port: port), let direct = Self.site(host, port) {
            return direct
        }
        guard case .forward(let named, let forwarded) = try await connection.request(.portForward(port: port)),
              // The Mac only lets this device through, and this is the address it knows this device by.
              let passed = Self.site(host ?? named, forwarded) else {
            throw AgentFailure("\(displayName) couldn't open port \(port).")
        }
        return passed
    }

    private static func site(_ host: String, _ port: Int) -> URL? {
        URL(string: "http://\(host.contains(":") ? "[\(host)]" : host):\(port)/")
    }
}

/// Whether something accepts a connection on a port, asked from this device.
enum PortProbe {
    static func answers(host: String, port: Int, within seconds: Double = 1.5) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let answered = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { continuation in
            connection.stateUpdateHandler = { state in
                let accepted: Bool
                switch state {
                case .ready: accepted = true
                case .failed, .waiting, .cancelled: accepted = false
                default: return
                }
                // The first answer counts; closing the connection reports a second one.
                let first = answered.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: accepted) }
                connection.cancel()
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { connection.cancel() }
        }
    }
}
