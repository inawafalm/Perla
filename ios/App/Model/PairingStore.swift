import Foundation
import PerlaKit
import Security

/// A paired Mac. Host, port and name live in UserDefaults; the token in the Keychain.
struct SavedMac: Codable, Identifiable, Equatable {
    var id: String
    var host: String
    var port: UInt16
    /// Your own name for it; otherwise the Mac's hostname.
    var name: String?
    /// The id the Mac gives itself, the same on every device. Nil until its agent has said.
    var machine: String?
}

enum PairingStore {
    private static let macsKey = "macs"
    private static let service = "PerlaDev"

    static func load() -> [(SavedMac, Pairing)] {
        migrateSinglePairing()
        guard let data = UserDefaults.standard.data(forKey: macsKey),
              let macs = try? JSONDecoder().decode([SavedMac].self, from: data) else { return [] }
        return macs.compactMap { mac in
            readToken(account: mac.id).map { (mac, Pairing(host: mac.host, port: mac.port, token: $0)) }
        }
    }

    static func save(_ macs: [SavedMac]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(macs), forKey: macsKey)
    }

    static func saveToken(_ token: String, for id: String) {
        deleteToken(account: id)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(token.utf8),
        ]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func deleteToken(for id: String) { deleteToken(account: id) }

    /// Version 1 stored one Mac under fixed keys; turn it into the first saved Mac.
    private static func migrateSinglePairing() {
        let defaults = UserDefaults.standard
        guard defaults.data(forKey: macsKey) == nil, let host = defaults.string(forKey: "pairing.host"),
              let token = readToken(account: "agent-token") else { return }
        let port = defaults.integer(forKey: "pairing.port")
        let mac = SavedMac(id: UUID().uuidString, host: host,
                           port: port > 0 ? UInt16(port) : PDProtocol.defaultPort, name: nil)
        saveToken(token, for: mac.id)
        save([mac])
        // Keep the project and screen you had open.
        for key in ["currentProject", "navigation"] {
            if let value = defaults.object(forKey: key) { defaults.set(value, forKey: "\(key).\(mac.id)") }
            defaults.removeObject(forKey: key)
        }
        defaults.set(mac.id, forKey: "selectedMac")
        defaults.removeObject(forKey: "pairing.host")
        defaults.removeObject(forKey: "pairing.port")
        deleteToken(account: "agent-token")
    }

    private static func readToken(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func deleteToken(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
