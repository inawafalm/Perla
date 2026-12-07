import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct PerlaDevWidgets: WidgetBundle {
    var body: some Widget {
        MacWidget()
        ClaudeWidget()
        ClaudeLiveActivity()
        AgentsWidget()
        AgentsLiveActivity()
    }
}

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        var sample = WidgetSnapshot()
        sample.macs = [.init(id: "1", name: "MacBook Pro", connected: true, cpu: 0.32, memory: 0.58, battery: 84, charging: false)]
        sample.sessions = [.init(id: "1", mac: "MacBook Pro", project: "my-app", state: "working")]
        return SnapshotEntry(date: .now, snapshot: sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : SnapshotEntry(date: .now, snapshot: .load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        // The app reloads the timeline whenever something changes.
        completion(Timeline(entries: [SnapshotEntry(date: .now, snapshot: .load())], policy: .never))
    }
}

// MARK: - Mac

struct MacWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "mac", provider: SnapshotProvider()) { entry in
            MacWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(URL(string: "perladev://open/mac"))
        }
        .configurationDisplayName("Mac")
        .description("CPU, memory and battery of your Mac.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct MacWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        let macs = entry.snapshot.macs
        switch family {
        case .accessoryCircular:
            if let mac = macs.first {
                Gauge(value: mac.cpu ?? 0) {
                    Image(systemName: "cpu")
                } currentValueLabel: {
                    Text("\(Int((mac.cpu ?? 0) * 100))")
                }
                .gaugeStyle(.accessoryCircular)
            }
        case .accessoryRectangular:
            if let mac = macs.first {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mac.name).font(.headline).lineLimit(1)
                    Text("CPU \(percent(mac.cpu)) · MEM \(percent(mac.memory))")
                    if let battery = mac.battery { Text("Battery \(battery)%") }
                }
            }
        case .systemMedium:
            HStack(spacing: 12) {
                ForEach(macs.prefix(2)) { mac in MacColumn(mac: mac) }
            }
        default:
            if let mac = macs.first {
                MacColumn(mac: mac)
            } else {
                Text("No Mac paired").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct MacColumn: View {
    let mac: WidgetSnapshot.Mac

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "circle.fill")
                    .imageScale(.small)
                    .foregroundStyle(mac.connected ? Color.green : Color.secondary)
                Text(mac.name).font(.caption.weight(.semibold)).lineLimit(1)
            }
            Spacer(minLength: 0)
            meter("CPU", mac.cpu)
            meter("Memory", mac.memory)
            if let battery = mac.battery {
                meter(mac.charging == true ? "Charging" : "Battery", Double(battery) / 100)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func meter(_ title: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(percent(value)).monospacedDigit()
            }
            .font(.caption2)
            ProgressView(value: min(max(value ?? 0, 0), 1))
        }
    }
}

private func percent(_ value: Double?) -> String {
    value.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
}

// MARK: - Claude

struct ClaudeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "claude", provider: SnapshotProvider()) { entry in
            ClaudeWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(URL(string: entry.snapshot.approvals > 0 ? "perladev://open/inbox" : "perladev://open/home"))
        }
        .configurationDisplayName("Claude")
        .description("Claude sessions and approvals waiting for you.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct ClaudeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        let snapshot = entry.snapshot
        let working = snapshot.sessions.filter { $0.state == "working" }.count
        switch family {
        case .accessoryInline:
            Text(snapshot.approvals > 0 ? "Claude needs you (\(snapshot.approvals))"
                 : working > 0 ? "Claude working (\(working))" : "Claude idle")
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: snapshot.approvals > 0 ? "hand.raised.fill" : "sparkles")
                    Text("\(snapshot.approvals > 0 ? snapshot.approvals : working)").font(.headline)
                }
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label("Claude", systemImage: "sparkles").font(.headline)
                if snapshot.approvals > 0 { Text("\(snapshot.approvals) waiting for you") }
                ForEach(snapshot.sessions.prefix(2)) { Text("\($0.project): \(label($0.state))").lineLimit(1) }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "sparkles").foregroundStyle(.tint)
                    Text("Claude").font(.caption.weight(.semibold))
                    Spacer()
                    if snapshot.approvals > 0 {
                        Label("\(snapshot.approvals)", systemImage: "hand.raised.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                if snapshot.sessions.isEmpty {
                    Spacer()
                    Text("No sessions").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(snapshot.sessions.prefix(family == .systemMedium ? 4 : 3)) { session in
                    HStack(spacing: 6) {
                        Image(systemName: "circle.fill")
                            .imageScale(.small)
                            .foregroundStyle(color(session.state))
                        Text(session.project).font(.caption).lineLimit(1)
                        Spacer(minLength: 0)
                        if family == .systemMedium {
                            Text(label(session.state)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func label(_ state: String) -> String {
        switch state {
        case "working": "Working"
        case "waitingApproval": "Needs you"
        case "starting": "Starting"
        default: "Ready"
        }
    }

    private func color(_ state: String) -> Color {
        switch state {
        case "working": .accentColor
        case "waitingApproval": .orange
        default: .secondary
        }
    }
}

// MARK: - Live Activity

struct ClaudeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ClaudeActivityAttributes.self) { context in
            LockScreenActivity(state: context.state)
                .padding()
        } dynamicIsland: { context in
            let state = context.state
            let waiting = state.state == "waitingApproval"
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(state.project, systemImage: waiting ? "hand.raised.fill" : "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(waiting ? Color.orange : Color.accentColor)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(state.started, style: .timer)
                        .font(.caption.monospacedDigit())
                        .frame(width: 56)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if waiting {
                        ApprovalRow(state: state)
                    } else {
                        Text("Claude is working on \(state.mac)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: waiting ? "hand.raised.fill" : "sparkles")
                    .foregroundStyle(waiting ? Color.orange : Color.accentColor)
            } compactTrailing: {
                if waiting {
                    Text("\(state.pending)").foregroundStyle(.orange)
                } else {
                    Text(state.started, style: .timer)
                        .monospacedDigit()
                        .frame(width: 40)
                }
            } minimal: {
                Image(systemName: waiting ? "hand.raised.fill" : "sparkles")
                    .foregroundStyle(waiting ? Color.orange : Color.accentColor)
            }
            .widgetURL(URL(string: waiting ? "perladev://open/inbox" : "perladev://open/home"))
        }
    }
}

private struct LockScreenActivity: View {
    let state: ClaudeActivityAttributes.ContentState

    var body: some View {
        let waiting = state.state == "waitingApproval"
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: waiting ? "hand.raised.fill" : "sparkles")
                    .foregroundStyle(waiting ? Color.orange : Color.accentColor)
                Text(waiting ? "Claude needs you · \(state.project)" : "Claude working · \(state.project)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                Text(state.started, style: .timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
            if waiting {
                ApprovalRow(state: state)
            } else {
                Text(state.mac).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ApprovalRow: View {
    let state: ClaudeActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let tool = state.tool {
                Text("\(tool): \(state.summary ?? "")")
                    .font(.caption)
                    .lineLimit(2)
            }
            if let macID = state.macID, let approvalID = state.approvalID {
                HStack {
                    Button(intent: ResolveApprovalIntent(macID: macID, approvalID: approvalID, allow: false)) {
                        Label("Deny", systemImage: "xmark").frame(maxWidth: .infinity)
                    }
                    .tint(Color.secondary)
                    Button(intent: ResolveApprovalIntent(macID: macID, approvalID: approvalID, allow: true)) {
                        Label("Allow", systemImage: "checkmark").frame(maxWidth: .infinity)
                    }
                    .tint(Color.accentColor)
                }
                .font(.caption.weight(.semibold))
            }
        }
    }
}
