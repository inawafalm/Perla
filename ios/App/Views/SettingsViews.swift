import PerlaKit
import SwiftUI

struct SettingsView: View {
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @AppStorage("perla.modernSessions") private var modern = true
    @AppStorage(HerdrFit.key) private var fitsTerminals = true

    var body: some View {
        @Bindable var fleet = fleet
        NavigationStack {
            Form {
                Section("Appearance") { SessionModePicker(modern: $modern) }
                Section {
                    ForEach(fleet.macs, id: \.macID) { mac in
                        NavigationLink {
                            MacSettingsView().environment(mac)
                        } label: {
                            LabeledContent {
                                if mac === fleet.current { Text("Current") }
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mac.displayName)
                                        Text(mac.pairing?.host ?? "")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: "laptopcomputer")
                                        .foregroundStyle(mac.connectionTone.color)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityValue(mac.connectionText)
                        }
                    }
                    Button("Add Mac", systemImage: "plus") {
                        dismiss()
                        fleet.showsAddMac = true
                    }
                } header: {
                    Text("Macs")
                } footer: {
                    Text("Every paired Mac stays connected, so approvals from any of them show up in Needs You.")
                }
                // Bots' voices come from providers, whose keys each Mac keeps.
                let voiced = fleet.macs.filter(\.bots.hasVoices)
                if !voiced.isEmpty {
                    Section {
                        ForEach(voiced, id: \.macID) { mac in
                            NavigationLink(voiced.count > 1 ? "Voices on \(mac.displayName)" : "Voices") {
                                VoiceProvidersView(mac: mac)
                            }
                            .accessibilityIdentifier("voices")
                        }
                    } header: {
                        Text("Bots")
                    } footer: {
                        Text("Add your API key for ElevenLabs, OpenAI, xAI or another provider, then choose a voice on each bot's page.")
                    }
                }
                Section {
                    Toggle("Fit Terminals to This Screen", isOn: $fitsTerminals)
                } header: {
                    Text("Terminals")
                } footer: {
                    Text("A terminal you open is laid out for this screen right away. The Mac shows it at this size until you click it there. When off, it stays at the Mac's size until you type.")
                }
                if fleet.macs.count > 1 {
                    Section {
                        Picker("Default Mac", selection: $fleet.defaultMacID) {
                            Text("Last Opened").tag(String?.none)
                            ForEach(fleet.macs, id: \.macID) { mac in
                                Text(mac.displayName).tag(String?.some(mac.macID))
                            }
                        }
                    } header: {
                        Text("Siri & Shortcuts")
                    } footer: {
                        Text("“Lock my Mac” and other commands that don't name a Mac go to this one. Say a Mac's name, such as “Lock \(fleet.macs.last?.displayName ?? "Studio")”, to reach another.")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct MacSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var confirmRemove = false
    @State private var showTailscaleHelp = false

    var body: some View {
        Form {
            Section("Name") {
                TextField(model.hello?.hostname ?? "Mac name", text: $name)
                    .onSubmit { fleet.rename(model, to: name) }
            }
            Section("Connection") {
                LabeledContent("Status", value: model.connectionText)
                if model.needsTailscaleHelp {
                    Button("Tailscale connection help", systemImage: "network") { showTailscaleHelp = true }
                }
                LabeledContent("Hostname", value: model.hello?.hostname ?? "—")
                LabeledContent("Address", value: model.pairing?.host ?? "—")
                LabeledContent("Port", value: model.pairing.map { String($0.port) } ?? "—")
                LabeledContent("Agent", value: model.hello?.agentVersion ?? "—")
            }
            MacPermissionsSection(model: model)
            Section {
                if model !== fleet.current {
                    Button("Switch to This Mac", systemImage: "arrow.right.circle") { fleet.select(model) }
                }
                Button("Reconnect", systemImage: "arrow.clockwise") {
                    Task { await model.connect() }
                }
                Button("Remove This Mac", systemImage: "xmark.circle", role: .destructive) {
                    confirmRemove = true
                }
            }
        }
        .sheet(isPresented: $showTailscaleHelp) { TailscaleHelpSheet(mac: model) }
        .navigationTitle(model.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = model.customName ?? "" }
        .onDisappear { fleet.rename(model, to: name) }
        .confirmationDialog("Remove \(model.displayName)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                fleet.remove(model)
                dismiss()
            }
        } message: {
            Text("You'll need a new pairing code to reconnect. Nothing on the Mac is changed.")
        }
    }
}

/// The Mac's privacy permissions Perla depends on: which are on, and, for one that's off, System
/// Settings opened on the Mac at the right place, to turn it on through the screen or at the Mac.
struct MacPermissionsSection: View {
    let model: AppModel
    @State private var permissions: [MacPermission]?
    @State private var problem: String?

    var body: some View {
        Section {
            if let permissions {
                ForEach(permissions) { permission in
                    row(permission)
                }
            } else if model.state != .connected {
                Text("Connect to this Mac to see them.").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Permissions on This Mac")
        } footer: {
            Text("Turned on in System Settings › Privacy & Security on the Mac, for Perla.")
        }
        // Checked again every few seconds while shown, so one turned on at the Mac shows here.
        .task(id: model.state == .connected) {
            while !Task.isCancelled {
                if case .permissions(let list)? = await model.quietly(.permissions) { permissions = list }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func row(_ permission: MacPermission) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label {
                    Text(permission.name)
                } icon: {
                    Image(systemName: permission.granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(permission.granted ? .green : .orange)
                }
                Spacer()
                Text(permission.granted ? "On" : "Off").foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Text(permission.why).font(.footnote).foregroundStyle(.secondary)
            if !permission.granted {
                Button("Open on Mac", systemImage: "macbook.and.iphone") {
                    Task { await open(permission) }
                }
                .font(.footnote)
                .accessibilityHint("Opens System Settings on the Mac where \(permission.name) is turned on.")
            }
        }
    }

    private func open(_ permission: MacPermission) async {
        problem = nil
        do {
            _ = try await model.connection.request(.permissionSettings(id: permission.id))
        } catch {
            problem = "Couldn't open it on the Mac: \(error.localizedDescription). Perla on the Mac may need updating."
        }
    }
}
