import Foundation

/// Answers "is this client reached directly or through a DERP relay?" —
/// a relayed path adds 50–200 ms RTT that no codec tuning can fix, so the
/// viewer HUD must say so instead of letting the codec take the blame.
///
/// Shells out to `tailscale status --json` (same pattern as HostEnvironment
/// probes). Blocking — call off the main queue. Callers cache the result;
/// the connection refreshes at most every 15 s on the ping cadence, so an
/// idle host runs nothing (24/7 discipline).
nonisolated enum TailscalePathProbe {
    static func probe(clientIP: String) -> String {
        guard !clientIP.isEmpty, let binary = tailscaleBinary() else { return "unknown" }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["status", "--json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return "unknown"
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let peers = root["Peer"] as? [String: [String: Any]]
        else { return "unknown" }

        for peer in peers.values {
            let ips = (peer["TailscaleIPs"] as? [String]) ?? []
            guard ips.contains(clientIP) else { continue }
            let curAddr = (peer["CurAddr"] as? String) ?? ""
            if !curAddr.isEmpty { return "direct" }
            // Connected but no direct address → traffic rides a DERP relay.
            let relay = (peer["Relay"] as? String) ?? ""
            return relay.isEmpty ? "unknown" : "relay"
        }
        return "unknown"
    }

    private static func tailscaleBinary() -> String? {
        let candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            NSHomeDirectory() + "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale",
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }
}
