import Foundation
import PerlaKit

/// Sends pushes straight to Apple with the key from `perladev-agent apns-key`. With no key
/// it says so once in the log and sends nothing; everything else works the same.
final class PushSender: @unchecked Sendable {
    private let lock = NSLock()
    private var key: AgentConfig.APNsKey?
    private var credentials: APNs.Credentials?
    private var token: (value: String, made: Date)?
    private var warned = false
    private let session = URLSession(configuration: .ephemeral)
    /// For testing: logs each push instead of sending it, and needs no key.
    private let dryRun = ProcessInfo.processInfo.environment["PERLADEV_PUSH_DRY_RUN"] != nil

    /// Read from the config each time, so a new key works without restarting.
    private func providerToken() -> String? {
        let configured = (try? AgentConfig.loadOrCreate())?.apns
        return lock.withLock {
            if configured != key {
                key = configured
                credentials = nil
                token = nil
                warned = false
            }
            guard let key else {
                if !warned { log("push: no APNs key, so the phone only hears from this Mac while Perla is open. Run `perladev-agent apns-key <file.p8>`.") }
                warned = true
                return nil
            }
            if credentials == nil {
                do {
                    let pem = try String(contentsOfFile: key.path, encoding: .utf8)
                    credentials = try APNs.Credentials(pem: pem, keyID: key.keyID, teamID: key.teamID)
                } catch {
                    if !warned { log("push: can't read the APNs key at \(key.path): \(error.localizedDescription)") }
                    warned = true
                    return nil
                }
            }
            // Apple refuses tokens older than an hour and throttles ones renewed within 20 minutes.
            if let token, Date().timeIntervalSince(token.made) < 50 * 60 { return token.value }
            guard let credentials, let value = try? APNs.token(credentials, issuedAt: Date()) else { return nil }
            token = (value, Date())
            return value
        }
    }

    var isConfigured: Bool { dryRun || providerToken() != nil }

    func send(_ push: APNs.Push) async -> APNs.Outcome {
        if dryRun {
            log("push (dry run): \(push.type.rawValue) \(push.environment.rawValue) priority \(push.priority.map(String.init) ?? "-") \(String(decoding: push.payload, as: UTF8.self))")
            return .sent
        }
        guard let jwt = providerToken() else { return .failed("no APNs key") }
        do {
            let (data, response) = try await session.data(for: push.request(token: jwt))
            let outcome = APNs.Outcome(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
            if outcome == .badProviderToken { lock.withLock { token = nil } }
            return outcome
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// The phones to push to, kept in the config so they survive a restart.
final class PushDevices: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [PushRegistration]

    init() {
        list = (try? AgentConfig.loadOrCreate().pushDevices) ?? []
    }

    var all: [PushRegistration] { lock.withLock { list } }

    /// A phone's latest tokens replace what it said before.
    func register(_ registration: PushRegistration) {
        change { list in
            if let index = list.firstIndex(where: { $0.device == registration.device }) {
                list[index] = registration
            } else {
                list.append(registration)
                log("push: \(registration.name) can now hear from this Mac")
            }
        }
    }

    func remove(device: String) {
        change { $0.removeAll { $0.device == device } }
    }

    /// Unpairing: no phone hears from this Mac until it pairs again.
    func removeAll() {
        change { $0.removeAll() }
    }

    /// Apple said this token is dead.
    func drop(token: String) {
        change { list in
            for index in list.indices {
                if list[index].alertToken == token { list[index].alertToken = nil }
                if list[index].activityStartToken == token { list[index].activityStartToken = nil }
                if list[index].activityToken == token { list[index].activityToken = nil }
                if list[index].widgetToken == token { list[index].widgetToken = nil }
            }
        }
    }

    func update(device: String, _ edit: (inout PushRegistration) -> Void) {
        change { list in
            if let index = list.firstIndex(where: { $0.device == device }) { edit(&list[index]) }
        }
    }

    private func change(_ edit: (inout [PushRegistration]) -> Void) {
        lock.withLock {
            let before = list
            edit(&list)
            guard list != before else { return }
            let saved = list
            do { try AgentConfig.update { $0.pushDevices = saved.isEmpty ? nil : saved } } catch { log("push: couldn't save the phones: \(error)") }
        }
    }
}

/// Phones with Perla open in front right now. They show their own banner, so they get no pushes.
final class ForegroundPhones: @unchecked Sendable {
    private let lock = NSLock()
    private var devices = Set<String>()

    func set(_ devices: Set<String>) { lock.withLock { self.devices = devices } }
    func contains(_ device: String) -> Bool { lock.withLock { devices.contains(device) } }
}
