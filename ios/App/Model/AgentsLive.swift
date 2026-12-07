import ActivityKit
import Foundation
import PerlaKit
import UIKit
import WidgetKit

/// Keeps the agents widget and the "Perla agents" Live Activity in step with every Mac's agents
/// while the app runs. Once it's closed, each Mac's agent takes over by push.
@MainActor
final class AgentsLive {
    static let shared = AgentsLive()

    /// With nothing working or waiting this long, the Live Activity ends, as the Mac's agent does.
    static let idleEnd: TimeInterval = 10 * 60

    private weak var fleet: Fleet?
    private var pending: Task<Void, Never>?
    private var saved: [MacBoard] = AgentBoards.load()
    private var access: [WidgetMac] = []
    /// Macs whose agents just got busy, waiting for the app to be in front to start their activity.
    private var wantsActivity = Set<String>()
    private var wasActive: [String: Bool] = [:]
    private var idleSince: [String: Date] = [:]

    func start(fleet: Fleet) {
        guard self.fleet == nil else { return }
        self.fleet = fleet
        observe()
        setNeedsUpdate()
    }

    private func observe() {
        guard let fleet else { return }
        withObservationTracking {
            for mac in fleet.macs {
                _ = mac.displayName
                if let store = mac.herdr.store {
                    _ = store.terminals
                    _ = store.layout
                    _ = store.state
                }
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.setNeedsUpdate()
                self?.observe()
            }
        }
    }

    /// Bursts of changes become one update a second later.
    func setNeedsUpdate(after delay: Duration = .seconds(1)) {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            self?.pending = nil
            self?.update()
        }
    }

    private func update() {
        guard let fleet else { return }
        var boards: [MacBoard] = []
        for mac in fleet.macs {
            if let store = mac.herdr.store, store.isConnected {
                // More of the agents than a Live Activity carries: the larger widgets list them.
                boards.append(MacBoard(id: mac.macID, name: mac.displayName,
                                       board: AgentBoard(terminals: store.terminals, layout: store.layout, limit: AgentBoard.rosterLimit),
                                       updated: .now))
            } else if let old = saved.first(where: { $0.id == mac.macID }) {
                // Offline for now: keep what it last said.
                boards.append(old)
            }
        }
        if boards.map(\.id) != saved.map(\.id) || boards.map(\.board) != saved.map(\.board) || boards.map(\.name) != saved.map(\.name) {
            saved = boards
            AgentBoards.save(boards)
            WidgetCenter.shared.reloadTimelines(ofKind: "agents")
        }
        let macs = fleet.macs.compactMap { mac in
            mac.pairing.map { (WidgetMac(id: mac.macID, name: mac.displayName, host: $0.host, port: $0.port), $0.token) }
        }
        if macs.map(\.0) != access {
            access = macs.map(\.0)
            WidgetAccess.save(macs)
        }
        updateActivities(fleet, boards: boards.filter { board in fleet.mac(board.id)?.herdr.store?.isConnected == true })
    }

    // MARK: Live Activity

    private func updateActivities(_ fleet: Fleet, boards: [MacBoard]) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        var activities: [String: Activity<AgentsActivityAttributes>] = [:]
        for activity in Activity<AgentsActivityAttributes>.activities where activity.activityState == .active {
            // One per Mac; a second one, say the Mac's and the app's at once, goes.
            if activities[activity.attributes.macID] != nil {
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
            } else {
                activities[activity.attributes.macID] = activity
            }
        }
        let now = Date()
        var idle = false
        for mac in boards {
            // An activity's state has to stay small, for the Mac's pushes as much as for these.
            let board = mac.board.listing()
            // Busy again after a quiet stretch: worth an activity, once the app can start one.
            if board.isActive, wasActive[mac.id] != true { wantsActivity.insert(mac.id) }
            if !board.isActive { wantsActivity.remove(mac.id) }
            wasActive[mac.id] = board.isActive
            idleSince[mac.id] = board.isActive ? nil : idleSince[mac.id] ?? now

            if let activity = activities[mac.id] {
                wantsActivity.remove(mac.id)
                if let since = idleSince[mac.id], now.timeIntervalSince(since) >= Self.idleEnd {
                    Task { await activity.end(ActivityContent(state: board, staleDate: nil), dismissalPolicy: .immediate) }
                } else if activity.content.state != board {
                    Task { await activity.update(ActivityContent(state: board, staleDate: nil, relevanceScore: relevance(board))) }
                }
            } else if wantsActivity.contains(mac.id), PushRegistrar.shared.canPush[mac.id] == true,
                      UIApplication.shared.applicationState == .active {
                // Only with a Mac that can push: once the app is closed, nothing else would update it.
                // ActivityKit only starts one from the foreground.
                if (try? Activity.request(attributes: AgentsActivityAttributes(macID: mac.id, macName: mac.name),
                                          content: ActivityContent(state: board, staleDate: nil, relevanceScore: relevance(board)),
                                          pushType: .token)) != nil {
                    wantsActivity.remove(mac.id)
                }
            }
            if !board.isActive, activities[mac.id] != nil { idle = true }
        }
        // Look again later, to end an activity that stays quiet.
        if idle { setNeedsUpdate(after: .seconds(60)) }
    }

    private func relevance(_ board: AgentBoard) -> Double {
        board.needsYou > 0 ? 100 : board.working > 0 ? 50 : 10
    }
}
