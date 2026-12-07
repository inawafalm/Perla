import CryptoKit
import Foundation

/// Talking to Apple's push service directly, with a token-based (.p8) key: no server in between.
/// This builds the requests; the Mac's agent sends them.
public enum APNs {
    public static let appTopic = "com.example.perla"

    /// A debug build gets sandbox tokens, a TestFlight or App Store build production ones.
    public enum Environment: String, Codable, Sendable {
        case sandbox, production

        public var host: String {
            switch self {
            case .sandbox: "api.sandbox.push.apple.com"
            case .production: "api.push.apple.com"
            }
        }
    }

    public enum PushType: String, Sendable {
        case alert, liveactivity, widgets

        /// Live Activities and widgets have their own topics under the app's.
        public var topic: String {
            switch self {
            case .alert: APNs.appTopic
            case .liveactivity: APNs.appTopic + ".push-type.liveactivity"
            case .widgets: APNs.appTopic + ".push-type.widgets"
            }
        }
    }

    // MARK: Signing

    public struct Credentials: Sendable {
        public let keyID: String
        public let teamID: String
        let key: P256.Signing.PrivateKey

        /// - Parameter pem: the .p8 file from the Apple Developer site, as is.
        public init(pem: String, keyID: String, teamID: String) throws {
            key = try P256.Signing.PrivateKey(pemRepresentation: pem)
            self.keyID = keyID
            self.teamID = teamID
        }
    }

    /// The provider token: ES256 over `{"alg","kid"}.{"iss","iat"}`. Apple wants it renewed
    /// between 20 and 60 minutes, so callers keep one for about 50.
    public static func token(_ credentials: Credentials, issuedAt: Date) throws -> String {
        let header = try sortedJSON(["alg": "ES256", "kid": credentials.keyID])
        let claims = try sortedJSON(["iss": credentials.teamID, "iat": Int(issuedAt.timeIntervalSince1970)])
        let signed = base64URL(header) + "." + base64URL(claims)
        // JWT wants the raw 64-byte r‖s, not DER.
        let signature = try credentials.key.signature(for: Data(signed.utf8)).rawRepresentation
        return signed + "." + base64URL(signature)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: Requests

    /// One push, ready to go to one device token.
    public struct Push: Sendable {
        public var type: PushType
        public var deviceToken: String
        public var environment: Environment
        public var payload: Data
        /// 10 delivers now; 5 lets the phone pick a moment and doesn't count against a Live Activity's budget.
        public var priority: Int?
        /// Same id replaces an earlier one still on screen.
        public var collapseID: String?
        /// Give up after this; nil means try once.
        public var expiration: Date?

        public init(type: PushType, deviceToken: String, environment: Environment, payload: Data,
                    priority: Int? = nil, collapseID: String? = nil, expiration: Date? = nil) {
            self.type = type
            self.deviceToken = deviceToken
            self.environment = environment
            self.payload = payload
            self.priority = priority
            self.collapseID = collapseID
            self.expiration = expiration
        }

        public func request(token: String) -> URLRequest {
            var request = URLRequest(url: URL(string: "https://\(environment.host)/3/device/\(deviceToken)")!)
            request.httpMethod = "POST"
            request.httpBody = payload
            request.setValue("bearer \(token)", forHTTPHeaderField: "authorization")
            request.setValue(type.topic, forHTTPHeaderField: "apns-topic")
            request.setValue(type.rawValue, forHTTPHeaderField: "apns-push-type")
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            if let priority { request.setValue(String(priority), forHTTPHeaderField: "apns-priority") }
            if let collapseID { request.setValue(String(collapseID.prefix(64)), forHTTPHeaderField: "apns-collapse-id") }
            request.setValue(String(Int(expiration?.timeIntervalSince1970 ?? 0)), forHTTPHeaderField: "apns-expiration")
            return request
        }
    }

    /// What Apple said, in the terms that matter here.
    public enum Outcome: Equatable, Sendable {
        case sent
        /// The token is no good any more: forget it.
        case badToken
        /// The provider token was refused or is stale: make a new one.
        case badProviderToken
        case failed(String)

        public init(status: Int, body: Data) {
            let reason = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reason"] as? String ?? ""
            switch (status, reason) {
            case (200, _): self = .sent
            case (410, _), (400, "BadDeviceToken"), (400, "DeviceTokenNotForTopic"): self = .badToken
            case (403, "ExpiredProviderToken"), (403, "InvalidProviderToken"): self = .badProviderToken
            default: self = .failed(reason.isEmpty ? "HTTP \(status)" : "\(status) \(reason)")
            }
        }
    }

    // MARK: Payloads

    /// A notification you see. `info` rides along for the app, such as which terminal to open.
    public static func alert(title: String, body: String?, thread: String?, timeSensitive: Bool,
                             info: [String: String] = [:]) -> Data {
        var alert: [String: Any] = ["title": title]
        if let body, !body.isEmpty { alert["body"] = body }
        var aps: [String: Any] = ["alert": alert, "sound": "default"]
        if let thread { aps["thread-id"] = thread }
        if timeSensitive { aps["interruption-level"] = "time-sensitive" }
        var payload: [String: Any] = ["aps": aps]
        for (key, value) in info where key != "aps" { payload[key] = value }
        return (try? sortedJSON(payload)) ?? Data()
    }

    public enum ActivityEvent: String, Sendable {
        case start, update, end
    }

    /// A Live Activity push. `start` also needs the attributes' type name and values, and an alert.
    public static func activity<State: Encodable>(
        _ event: ActivityEvent, state: State, timestamp: Date, staleDate: Date? = nil, dismissalDate: Date? = nil,
        relevance: Double? = nil, attributesType: String? = nil, attributes: [String: String]? = nil,
        alert: (title: String, body: String)? = nil
    ) throws -> Data {
        // ActivityKit decodes the state with a default JSONDecoder, so encode it with a default JSONEncoder.
        let stateObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
        var aps: [String: Any] = [
            "timestamp": Int(timestamp.timeIntervalSince1970),
            "event": event.rawValue,
            "content-state": stateObject,
        ]
        if let staleDate { aps["stale-date"] = Int(staleDate.timeIntervalSince1970) }
        if let dismissalDate { aps["dismissal-date"] = Int(dismissalDate.timeIntervalSince1970) }
        if let relevance { aps["relevance-score"] = relevance }
        if event == .start {
            aps["attributes-type"] = attributesType
            aps["attributes"] = attributes ?? [:]
            // Asks iOS 18 and later for an update token for the new activity, which the app passes on.
            aps["input-push-token"] = 1
        }
        if let alert { aps["alert"] = ["title": alert.title, "body": alert.body] }
        return try sortedJSON(["aps": aps])
    }

    /// Tells a widget its content changed, so iOS reloads its timeline.
    public static func widgetsChanged() -> Data {
        (try? sortedJSON(["aps": ["content-changed": true]])) ?? Data()
    }

    static func sortedJSON(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
