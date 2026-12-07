import Foundation
import Observation
import PerlaKit

/// Watches Herdr's engine on this Mac, the same way the phone does, and tells phones about their
/// agents while Perla is closed: a notification when one needs you or finishes, the "Perla agents"
/// Live Activity, and the agents widget.
@MainActor
final class PushWatch {
    let store: HerdrStore
    private let sender: PushSender
    private let devices: PushDevices
    private let foreground: ForegroundPhones

    /// How long a change has to last before it's worth a notification.
    static let settle: Duration = .seconds(3)
    /// With nothing working or waiting this long, the Live Activity ends.
    static let idleEnd: TimeInterval = 10 * 60
    /// Widget pushes have a small daily budget.
    static let widgetInterval: TimeInterval = 5 * 60

    /// Every bot's terminal as it is now, whenever one changes. Called on the main actor.
    var botsChanged: (([String: BotTerminal]) -> Void)?
    /// An agent that isn't a bot needs someone or finished: a line about it, its address, the folder it works in, and the terminals it was started by.
    var agentAlerted: ((_ line: String, _ address: String, _ folder: String, _ ancestors: [String]) -> Void)?
    private var botTerminals: [String: BotTerminal] = [:]

    private var marks: [String: AgentMark]?
    private var generation = -1
    private(set) var board = AgentBoard()
    private var checking = false
    private var activityPending: (urgent: Bool, task: Task<Void, Never>)?
    private var endTask: Task<Void, Never>?
    private var widgetTask: Task<Void, Never>?
    private var lastWidgetPush = Date.distantPast
    /// When the Mac last started a Live Activity on each phone, so a phone that never answers with its token isn't asked again and again.
    private var started: [String: Date] = [:]

    init(hc: String, sender: PushSender, devices: PushDevices, foreground: ForegroundPhones) {
        store = HerdrStore { ProcessTransport(hc: hc, environment: Shell.environment) }
        self.sender = sender
        self.devices = devices
        self.foreground = foreground
        store.home = NSHomeDirectory()
        // Spaces without a name are called after where their first shell is now.
        store.lookUpFolders = { pids in
            var found: [Int: String] = [:]
            for (pid, folder) in Processes.folders(pids.map(Int32.init)) { if let pid = Int(pid) { found[pid] = folder } }
            return found
        }
    }

    func start() {
        store.connect()
        watch()
        // Says once, at start, if pushes can't go out.
        _ = sender.isConfigured
    }

    /// A phone said where to push. A Live Activity started while nothing is going on still ends in time.
    func devicesChanged() {
        if !board.isActive, endTask == nil, devices.all.contains(where: { $0.activityToken != nil }) {
            endTask = Task {
                try? await Task.sleep(for: .seconds(Self.idleEnd))
                guard !Task.isCancelled else { return }
                endActivities()
            }
        }
    }

    /// The board while the engine is connected, for the widget.
    var currentBoard: AgentBoard? { store.isConnected ? board : nil }

    /// The same with more of the agents listed, for a widget with room for a list.
    var currentRoster: AgentBoard? {
        store.isConnected ? AgentBoard(terminals: store.terminals, layout: store.layout, limit: AgentBoard.rosterLimit) : nil
    }

    private func watch() {
        withObservationTracking {
            _ = store.terminals
            _ = store.layout
            _ = store.state
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.changed()
                    self?.watch()
                }
            }
        }
    }

    /// Bursts of events become one look, a moment later.
    private func changed() {
        guard !checking else { return }
        checking = true
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            checking = false
            check()
        }
    }

    private func check() {
        guard store.isConnected else { return }
        var bots: [String: BotTerminal] = [:]
        for terminal in store.terminals.values where terminal.isLive {
            if let bot = terminal.bot { bots[bot] = BotTerminal(address: terminal.address, status: terminal.status, turn: terminal.turn) }
        }
        if bots != botTerminals {
            botTerminals = bots
            botsChanged?(bots)
        }
        let now = AgentAlerts.marks(store.terminals)
        // A new connection, including the first, only sets where things stand.
        if store.generation != generation || marks == nil {
            generation = store.generation
            marks = now
        } else if let before = marks {
            marks = now
            for alert in AgentAlerts.changes(from: before, to: now) { settle(alert) }
        }
        let next = AgentBoard(terminals: store.terminals, layout: store.layout)
        guard next != board else { return }
        // Worth lighting the screen: something new needs you or finished.
        let urgent = next.needsYou > board.needsYou || next.done > board.done
        let countsChanged = (next.needsYou, next.working, next.done) != (board.needsYou, board.working, board.done)
        board = next
        boardChanged(urgent: urgent, countsChanged: countsChanged)
    }

    // MARK: Notifications

    private func settle(_ alert: AgentAlert) {
        // A phone with Perla in front when it happened already showed its banner.
        let inFront = Set(devices.all.map(\.device).filter(foreground.contains))
        Task {
            try? await Task.sleep(for: Self.settle)
            guard let terminal = store.terminals[alert.address], AgentAlerts.holds(alert, for: terminal) else { return }
            let text = AgentAlerts.text(for: alert, terminal: terminal, layout: store.layout)
            tellBots(alert, terminal, text)
            for device in devices.all {
                guard let token = device.alertToken, !inFront.contains(device.device), !foreground.contains(device.device) else { continue }
                let payload = APNs.alert(title: text.title, body: text.body, thread: alert.address,
                                         timeSensitive: alert.kind == .needsYou,
                                         info: ["mac": device.macID, "terminal": alert.address])
                send(APNs.Push(type: .alert, deviceToken: token, environment: device.environment, payload: payload,
                               priority: 10, collapseID: alert.address, expiration: Date().addingTimeInterval(3600)),
                     to: device, what: "\(alert.kind.rawValue) alert")
            }
        }
    }

    /// Bots that watch hear what a phone would: an agent of yours needs someone or finished. A helper
    /// counts only when it's stuck, as on the board, and a bot's own trouble is yours to look at.
    private func tellBots(_ alert: AgentAlert, _ terminal: HerdrTerminal, _ text: (title: String, body: String?)) {
        guard terminal.bot == nil else { return }
        var ancestors: [String] = []
        var parent = terminal.parent
        while let address = parent, !ancestors.contains(address) {
            ancestors.append(address)
            parent = store.terminals[address]?.parent
        }
        if let first = ancestors.first, store.terminals[first]?.isLive == true, alert.kind != .needsYou { return }
        let asked = text.body.map { ": \($0)" } ?? ""
        agentAlerted?("\(text.title)\(asked) (terminal \(alert.address), in \(terminal.folder); read it with: hc read \(alert.address) --lines 80)", alert.address, terminal.folder, ancestors)
    }

    // MARK: Live Activity and widget

    private func boardChanged(urgent: Bool, countsChanged: Bool) {
        if board.isActive {
            endTask?.cancel()
            endTask = nil
        } else if endTask == nil {
            endTask = Task {
                try? await Task.sleep(for: .seconds(Self.idleEnd))
                guard !Task.isCancelled else { return }
                endActivities()
            }
        }
        scheduleActivityUpdate(urgent: urgent)
        if countsChanged { scheduleWidgetPush() }
    }

    /// At most one update every two seconds, carrying the latest board.
    private func scheduleActivityUpdate(urgent: Bool) {
        if let pending = activityPending {
            activityPending = (pending.urgent || urgent, pending.task)
            return
        }
        let task = Task {
            try? await Task.sleep(for: .seconds(2))
            let urgent = activityPending?.urgent ?? false
            activityPending = nil
            sendActivities(urgent: urgent)
        }
        activityPending = (urgent, task)
    }

    private func sendActivities(urgent: Bool) {
        let now = Date()
        for device in devices.all {
            if let token = device.activityToken {
                guard let payload = try? APNs.activity(.update, state: board, timestamp: now, relevance: relevance) else { continue }
                // Priority 5 doesn't count against the activity's budget; save 10 for news.
                send(APNs.Push(type: .liveactivity, deviceToken: token, environment: device.environment, payload: payload,
                               priority: urgent ? 10 : 5), to: device, what: "Live Activity update")
            } else if board.isActive, let token = device.activityStartToken, !foreground.contains(device.device),
                      now.timeIntervalSince(started[device.device] ?? .distantPast) > 30 * 60 {
                started[device.device] = now
                guard let payload = try? APNs.activity(
                    .start, state: board, timestamp: now, relevance: relevance,
                    attributesType: "AgentsActivityAttributes",
                    attributes: ["macID": device.macID, "macName": SystemInfo.hostname],
                    alert: ("Perla", summary)) else { continue }
                send(APNs.Push(type: .liveactivity, deviceToken: token, environment: device.environment, payload: payload,
                               priority: 10), to: device, what: "Live Activity start")
            }
        }
    }

    /// Nothing has worked or waited for a while: take the activity away.
    private func endActivities() {
        let now = Date()
        for device in devices.all {
            guard let token = device.activityToken,
                  let payload = try? APNs.activity(.end, state: board, timestamp: now, dismissalDate: now) else { continue }
            send(APNs.Push(type: .liveactivity, deviceToken: token, environment: device.environment, payload: payload,
                           priority: 10), to: device, what: "Live Activity end")
            devices.update(device: device.device) { $0.activityToken = nil }
            started[device.device] = nil
        }
    }

    private func scheduleWidgetPush() {
        guard widgetTask == nil else { return }
        let wait = max(0, Self.widgetInterval - Date().timeIntervalSince(lastWidgetPush))
        widgetTask = Task {
            try? await Task.sleep(for: .seconds(wait))
            widgetTask = nil
            lastWidgetPush = Date()
            for device in devices.all {
                guard let token = device.widgetToken, !foreground.contains(device.device) else { continue }
                send(APNs.Push(type: .widgets, deviceToken: token, environment: device.environment, payload: APNs.widgetsChanged()),
                     to: device, what: "widget reload")
            }
        }
    }

    /// Ranks this activity among others on the phone: waiting agents first.
    private var relevance: Double { board.needsYou > 0 ? 100 : board.working > 0 ? 50 : 10 }

    /// "1 needs you · 2 working"
    private var summary: String {
        [board.needsYou > 0 ? "\(board.needsYou) need\(board.needsYou == 1 ? "s" : "") you" : nil,
         board.working > 0 ? "\(board.working) working" : nil,
         board.done > 0 ? "\(board.done) done" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private func send(_ push: APNs.Push, to device: PushRegistration, what: String) {
        let sender = sender, devices = devices
        Task.detached {
            switch await sender.send(push) {
            case .sent: break
            case .badToken:
                log("push: \(device.name) no longer takes \(what)s; forgetting that token")
                devices.drop(token: push.deviceToken)
            case .badProviderToken: log("push: Apple refused the APNs key for a \(what). Check the key ID and team ID.")
            case .failed(let reason): if reason != "no APNs key" { log("push: \(what) to \(device.name) failed: \(reason)") }
            }
        }
    }
}
