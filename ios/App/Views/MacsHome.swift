import PerlaKit
import SwiftUI

/// The Mac part: every paired Mac, whether it's reachable, and what's running on it. Opening one shows its own screens.
struct MacsHomeView: View {
    @Environment(Fleet.self) private var fleet
    @Environment(HerdrNavigator.self) private var nav
    @State private var showSettings = false

    var body: some View {
        List {
            if !fleet.allApprovals.isEmpty {
                Section("Needs You") { AllApprovalsList() }
            }
            Section {
                ForEach(fleet.macs, id: \.macID) { mac in
                    Button { fleet.select(mac) } label: {
                        HStack {
                            MacRow(mac: mac)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mac-row")
                }
            }
        }
        .refreshable { for mac in fleet.macs { mac.herdr.resume() } }
        .navigationTitle("Macs")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Mac", systemImage: "plus") { fleet.showsAddMac = true }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Settings", systemImage: "gearshape") { showSettings = true }
            }
        }
        .sheet(isPresented: $showSettings) {
            if let mac = fleet.current { SettingsView().environment(mac) }
        }
        .task {
            // Keeps each Mac's CPU and memory current.
            while !Task.isCancelled {
                for mac in fleet.macs where mac.state == .connected { await mac.refreshStatus() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

/// One Mac at a glance.
struct MacRow: View {
    let mac: AppModel

    private var meters: String? {
        guard mac.state == .connected, let status = mac.status else { return nil }
        var parts = ["CPU \(Int((status.cpuFraction * 100).rounded()))%",
                     "Memory \(Int((status.memoryFraction * 100).rounded()))%"]
        if let battery = status.battery { parts.append("Battery \(battery)%") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(mac.displayName)
                if mac.state == .connected {
                    HerdrSummary(link: mac.herdr)
                } else {
                    Text(mac.connectionText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let meters {
                    Text(meters)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } icon: {
            Image(systemName: "laptopcomputer")
                .foregroundStyle(mac.connectionTone.color)
        }
        .accessibilityHint("Opens this Mac")
    }
}
