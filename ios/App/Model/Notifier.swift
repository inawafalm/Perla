import BackgroundTasks
import PerlaKit
import UIKit
import UserNotifications

/// Local notifications for things happening on your Macs: Claude asking for
/// approval (with Allow / Deny right in the notification), Claude finishing,
/// and commands run with "notify when done".
///
/// They come from the live connection, so they arrive while the app is open or
/// recently backgrounded, plus a periodic background check. Instant alerts with
/// the app fully closed would need a push server.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    weak var fleet: Fleet?

    private static let approvalCategory = "approval"
    private static let allowAction = "allow"
    private static let denyAction = "deny"
    static let refreshTask = "com.example.perla.refresh"

    private var isForeground = true
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    func start(fleet: Fleet) {
        #if DEBUG
        // The screenshot gallery shouldn't be covered by the permission prompt.
        if UserDefaults.standard.string(forKey: "agentsGallery") != nil { return }
        #endif
        self.fleet = fleet
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let allow = UNNotificationAction(identifier: Self.allowAction, title: "Allow", options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: Self.denyAction, title: "Deny", options: [.destructive])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.approvalCategory, actions: [allow, deny], intentIdentifiers: []),
        ])
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge]) }
    }

    // MARK: Posting

    /// Approvals already announced, so reconnecting doesn't repeat them.
    private var announced = Set(UserDefaults.standard.stringArray(forKey: "announcedApprovals") ?? [])

    func approvalRequested(_ approval: Approval, on mac: AppModel) {
        guard announced.insert(approval.id).inserted else { return }
        UserDefaults.standard.set(Array(announced.suffix(200)), forKey: "announcedApprovals")
        let content = UNMutableNotificationContent()
        let project = mac.claudeSessions.first { $0.name == approval.session }
            .map { URL(fileURLWithPath: $0.project).lastPathComponent }
        content.title = "Claude needs you" + (project.map { " · \($0)" } ?? "")
        content.subtitle = approval.toolName
        content.body = approval.summary
        content.sound = .default
        content.categoryIdentifier = Self.approvalCategory
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = approval.session
        content.userInfo = ["mac": mac.macID, "approval": approval.id, "session": approval.session]
        post(id: approval.id, content)
    }

    /// Approvals answered elsewhere (the Mac, another screen) shouldn't linger.
    func approvalsResolved(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    func claudeFinished(_ session: ClaudeSession, on mac: AppModel) {
        let content = UNMutableNotificationContent()
        content.title = "Claude finished"
        content.body = "\(URL(fileURLWithPath: session.project).lastPathComponent) is ready for you."
        content.sound = .default
        content.threadIdentifier = session.name
        content.userInfo = ["mac": mac.macID, "session": session.name]
        post(id: "done-\(session.name)-\(Date.now.timeIntervalSince1970)", content)
    }

    func message(title: String, body: String, from mac: AppModel) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["mac": mac.macID]
        post(id: UUID().uuidString, content)
    }

    /// A bot said something and its chat isn't on screen. Away from the app, the Mac's own push says it when it can.
    func botSaid(_ message: BotMessage, name: String, on mac: AppModel) {
        guard isForeground || PushRegistrar.shared.canPush[mac.macID] != true else { return }
        let content = UNMutableNotificationContent()
        content.title = name
        content.body = message.summary
        content.sound = .default
        content.threadIdentifier = "bot-\(message.bot)"
        content.userInfo = ["mac": mac.macID, "bot": message.bot]
        post(id: message.id, content)
    }

    /// A bot is calling while Perla isn't in front. The call screen is up when you open the app; away
    /// from it, the Mac's own push says who's calling when it can.
    func botCalling(_ ring: Ring, on mac: AppModel) {
        guard !isForeground, PushRegistrar.shared.canPush[mac.macID] != true else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(ring.name) is calling"
        content.body = ring.text
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = "bot-\(ring.bot)"
        content.userInfo = ["mac": mac.macID, "bot": ring.bot]
        post(id: "ring-\(ring.bot)", content)
    }

    private func post(id: String, _ content: UNMutableNotificationContent) {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: Delegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        // In the app, the banner and badges already show approvals; still show
        // command results, which may come from a screen you're not on.
        let isApproval = notification.request.content.categoryIdentifier == Self.approvalCategory
        // An agent's push that crossed with the app opening: Herdr's own banner says it.
        let isAgent = notification.request.content.userInfo["terminal"] != nil
        return isApproval || isAgent ? [.list] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        await MainActor.run {
            // A bot's message: open its chat.
            if let bot = info["bot"] as? String {
                return Fleet.shared.openBot(macID: info["mac"] as? String, bot: bot)
            }
            // From the Mac's agent: open that terminal.
            if let address = info["terminal"] as? String {
                return Fleet.shared.openHerdr(macID: info["mac"] as? String, address: address)
            }
            guard let fleet, let macID = info["mac"] as? String,
                  let mac = fleet.macs.first(where: { $0.macID == macID }) else { return }
            if let approvalID = info["approval"] as? String, action == Self.allowAction || action == Self.denyAction {
                Task { await ApprovalResolver.resolve(macID: macID, approvalID: approvalID, allow: action == Self.allowAction) }
                return
            }
            fleet.select(mac)
            if let session = info["session"] as? String { mac.openClaude(session) }
        }
    }

    // MARK: Background

    func appDidEnterBackground() {
        isForeground = false
        // Keep the sockets a little longer so a quick approval still reaches you.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Perla connections") { [weak self] in
            self?.endBackgroundTask()
        }
        scheduleRefresh()
    }

    func appWillEnterForeground() {
        isForeground = true
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// iOS wakes the app now and then: reconnect briefly so new approvals notify.
    func backgroundRefresh() async {
        scheduleRefresh()
        guard let fleet else { return }
        await withTaskGroup(of: Void.self) { group in
            for mac in fleet.macs {
                group.addTask { @MainActor in
                    if mac.state != .connected { await mac.connect() }
                    await mac.refreshClaude()
                    // Approvals arrive as an event right after connecting.
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }
}
