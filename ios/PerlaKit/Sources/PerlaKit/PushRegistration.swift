import Foundation

/// Where a phone can be reached with pushes, as it tells each Mac it's paired with.
/// Tokens are hex. A phone sends the whole thing each time; the Mac keeps the latest.
public struct PushRegistration: Codable, Hashable, Sendable {
    /// A random id the phone keeps, so one phone's tokens replace its own and nobody else's.
    public var device: String
    /// "Sam's iPhone", for the Mac's logs.
    public var name: String
    /// The phone's own id for this Mac, sent back in pushes so a tap opens the right Mac's terminal.
    public var macID: String
    public var environment: APNs.Environment
    /// Notifications.
    public var alertToken: String?
    /// Starts the "Perla agents" Live Activity from the Mac.
    public var activityStartToken: String?
    /// Updates the Live Activity for this Mac that's running now, if any.
    public var activityToken: String?
    /// Reloads the agents widget.
    public var widgetToken: String?

    public init(device: String, name: String, macID: String, environment: APNs.Environment,
                alertToken: String? = nil, activityStartToken: String? = nil, activityToken: String? = nil,
                widgetToken: String? = nil) {
        self.device = device
        self.name = name
        self.macID = macID
        self.environment = environment
        self.alertToken = alertToken
        self.activityStartToken = activityStartToken
        self.activityToken = activityToken
        self.widgetToken = widgetToken
    }
}

extension Data {
    /// A push token as APNs wants it in the URL.
    public var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
