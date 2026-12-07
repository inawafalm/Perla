import ActivityKit
import PerlaKit
import UIKit
import WidgetKit

/// Tells each paired Mac where to push to this phone (notifications, the Live Activity, the widget)
/// and whether Perla is in front, so the Mac stays quiet while the phone shows its own banner.
@MainActor
final class PushRegistrar {
    static let shared = PushRegistrar()

    /// This phone's id on every Mac. Random, and kept.
    let device: String = {
        if let id = UserDefaults.standard.string(forKey: "pushDevice") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "pushDevice")
        return id
    }()

    /// Macs that said they can push (they have an APNs key), by Mac id.
    private(set) var canPush: [String: Bool] = [:]

    private var alertToken: String?
    private var startToken: String?
    /// Each Mac's Live Activity, and the token that updates it.
    private var activityTokens: [String: (activity: String, token: String)] = [:]
    private var widgetToken: String?
    private var sent: [String: PushRegistration] = [:]
    private var watched = Set<String>()
    private var isForeground = false
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        UIApplication.shared.registerForRemoteNotifications()
        Task {
            for await token in Activity<AgentsActivityAttributes>.pushToStartTokenUpdates {
                startToken = token.hexString
                registerAll()
            }
        }
        // Includes ones a Mac started by push; iOS wakes the app to hear their tokens.
        Task {
            for await activity in Activity<AgentsActivityAttributes>.activityUpdates { watch(activity) }
        }
        for activity in Activity<AgentsActivityAttributes>.activities { watch(activity) }
        Task { await refreshWidgetToken() }
    }

    func alertTokenChanged(_ token: String) {
        alertToken = token
        registerAll()
    }

    /// The widget's token: the widget writes it to the app group; WidgetKit also says.
    func refreshWidgetToken() async {
        let token = await WidgetCenter.shared.currentPushInfo?.token.hexString ?? WidgetPushToken.current
        guard token != widgetToken else { return }
        widgetToken = token
        registerAll()
    }

    private func watch(_ activity: Activity<AgentsActivityAttributes>) {
        guard watched.insert(activity.id).inserted else { return }
        let macID = activity.attributes.macID, id = activity.id
        Task {
            for await token in activity.pushTokenUpdates {
                activityTokens[macID] = (id, token.hexString)
                register(Fleet.shared.mac(macID))
            }
        }
        Task {
            for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                if activityTokens[macID]?.activity == id {
                    activityTokens[macID] = nil
                    register(Fleet.shared.mac(macID))
                }
                break
            }
        }
    }

    // MARK: Telling the Macs

    /// A new connection: the Mac may have restarted, so say it all again.
    func connected(_ mac: AppModel) {
        sent[mac.macID] = nil
        mac.connection.notify(.appState(device: device, foreground: isForeground))
        register(mac)
    }

    func setForeground(_ foreground: Bool) {
        isForeground = foreground
        for mac in Fleet.shared.macs where mac.state == .connected {
            mac.connection.notify(.appState(device: device, foreground: foreground))
        }
        if foreground { Task { await refreshWidgetToken() } }
    }

    /// Before removing a Mac: it stops pushing to this phone.
    func forget(_ mac: AppModel) async {
        sent[mac.macID] = nil
        canPush[mac.macID] = nil
        guard mac.state == .connected else { return }
        _ = try? await mac.connection.request(.pushUnregister(device: device), timeout: 3)
    }

    private func registerAll() {
        for mac in Fleet.shared.macs { register(mac) }
    }

    private func register(_ mac: AppModel?) {
        guard let mac, mac.state == .connected else { return }
        let registration = PushRegistration(
            device: device, name: UIDevice.current.name, macID: mac.macID, environment: Self.environment,
            alertToken: alertToken, activityStartToken: startToken, activityToken: activityTokens[mac.macID]?.token,
            widgetToken: widgetToken)
        guard sent[mac.macID] != registration,
              alertToken != nil || startToken != nil || registration.activityToken != nil || widgetToken != nil else { return }
        sent[mac.macID] = registration
        Task {
            do {
                let answer = try await mac.connection.request(.pushRegister(registration), timeout: 10)
                if case .text(let state) = answer { canPush[mac.macID] = state == "on" }
                AgentsLive.shared.setNeedsUpdate()
            } catch {
                // An older agent doesn't know the request; try again on the next connection.
                if sent[mac.macID] == registration { sent[mac.macID] = nil }
            }
        }
    }

    /// Which push server this build's tokens belong to. A build signed for development
    /// (Xcode, the simulator) gets sandbox tokens; TestFlight and the App Store production ones.
    static let environment: APNs.Environment = {
        #if targetEnvironment(simulator)
        return .sandbox
        #else
        // App Store builds have no profile; ad hoc and development ones say which in it.
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return .production }
        let text = String(decoding: data, as: UTF8.self)
        guard let key = text.range(of: "<key>aps-environment</key>") else { return .production }
        return text[key.upperBound...].prefix(80).contains("development") ? .sandbox : .production
        #endif
    }()
}

/// Hears the device's push token, and sets up what has to be ready before launching finishes,
/// such as the notification delegate a tap on a notification goes to.
final class PerlaAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Notifier.shared.start(fleet: Fleet.shared)
        PushRegistrar.shared.start()
        AgentsLive.shared.start(fleet: Fleet.shared)
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRegistrar.shared.alertTokenChanged(deviceToken.hexString)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // No push capability in this build: the Mac can't reach the phone while it's closed. The rest still works.
    }
}
