import ActivityKit
import Foundation
import PerlaKit
import WidgetKit

/// Keeps the widgets' snapshot and the Claude Live Activity in step with the fleet.
@MainActor
final class WidgetBridge {
    static let shared = WidgetBridge()

    private var pending: Task<Void, Never>?
    private var lastSnapshot: Data?
    private var activity = Activity<ClaudeActivityAttributes>.activities.first

    /// Coalesces bursts of changes into one update a second later.
    func setNeedsUpdate() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.update(Fleet.shared)
        }
    }

    private func update(_ fleet: Fleet) {
        var snapshot = WidgetSnapshot()
        snapshot.macs = fleet.macs.map { mac in
            WidgetSnapshot.Mac(id: mac.macID, name: mac.displayName, connected: mac.state == .connected,
                               cpu: mac.status?.cpuFraction, memory: mac.status?.memoryFraction,
                               battery: mac.status?.battery, charging: mac.status?.charging)
        }
        snapshot.sessions = fleet.macs.flatMap { mac in
            mac.claudeSessions.map {
                WidgetSnapshot.Session(id: $0.name, mac: mac.displayName,
                                       project: URL(fileURLWithPath: $0.project).lastPathComponent,
                                       state: $0.state.rawValue)
            }
        }
        snapshot.approvals = fleet.allApprovals.count
        let data = try? JSONEncoder().encode(snapshot)
        if data != lastSnapshot {
            lastSnapshot = data
            snapshot.updated = .now
            snapshot.save()
            WidgetCenter.shared.reloadAllTimelines()
        }
        updateActivity(fleet)
    }

    // MARK: Live Activity

    private func updateActivity(_ fleet: Fleet) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let next = activityState(fleet)
        guard let next else {
            if let activity {
                self.activity = nil
                Task { await activity.end(nil, dismissalPolicy: .default) }
            }
            return
        }
        if let activity {
            var state = next
            // Keep the timer running from when this stretch of work began.
            state.started = activity.content.state.started
            guard state != activity.content.state else { return }
            Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
        } else {
            activity = try? Activity.request(attributes: ClaudeActivityAttributes(),
                                             content: ActivityContent(state: next, staleDate: nil))
        }
    }

    /// The most urgent thing: the oldest approval, else a working session.
    private func activityState(_ fleet: Fleet) -> ClaudeActivityAttributes.ContentState? {
        let pending = fleet.allApprovals.count
        if let first = fleet.allApprovals.first {
            let session = first.mac.claudeSessions.first { $0.name == first.approval.session }
            return .init(state: "waitingApproval",
                         project: session.map { URL(fileURLWithPath: $0.project).lastPathComponent } ?? "Claude",
                         mac: first.mac.displayName, approvalID: first.approval.id, macID: first.mac.macID,
                         tool: first.approval.toolName, summary: first.approval.summary, pending: pending, started: .now)
        }
        for mac in fleet.macs {
            if let session = mac.claudeSessions.first(where: { $0.state == .working }) {
                return .init(state: "working", project: URL(fileURLWithPath: session.project).lastPathComponent,
                             mac: mac.displayName, approvalID: nil, macID: mac.macID, tool: nil, summary: nil,
                             pending: 0, started: .now)
            }
        }
        return nil
    }
}

/// Answers an approval from a notification or the Live Activity.
enum ApprovalResolver {
    @MainActor
    static func resolve(macID: String, approvalID: String, allow: Bool) async {
        guard let mac = Fleet.shared.macs.first(where: { $0.macID == macID }) else { return }
        if mac.state != .connected { await mac.connect() }
        let decision: ApprovalDecision = allow ? .allow : .deny(reason: "Denied from iPhone")
        if let approval = mac.approvals.first(where: { $0.id == approvalID }) {
            await mac.resolve(approval, decision)
        } else {
            await mac.perform(.approvalResolve(id: approvalID, decision: decision))
        }
    }
}
