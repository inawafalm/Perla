import PerlaScreenClient
import SwiftUI

/// Your Mac's screen, streamed (HEVC over the agent's screen port) with touch,
/// pointer and keyboard control. Launcher first, then the viewer.
struct ScreenContent: View {
    @Environment(AppModel.self) private var model
    /// Closes this screen in whichever stack opened it: Modern's own, or the Mac's.
    @Environment(\.dismiss) private var dismiss
    /// Opened from the window list: stream straight into this window.
    var window: UInt32?
    @State private var isStreaming = false
    /// Modern goes straight to the screen, and back leaves it.
    @AppStorage("perla.modernSessions") private var modern = true

    var body: some View {
        Group {
            if isStreaming || window != nil || modern, let pairing = model.pairing {
                RemoteScreenView(name: model.hello?.hostname ?? "your Mac", host: pairing.host,
                                 port: pairing.port + 1, token: pairing.token, window: window,
                                 loadWindows: { try await model.windowChoices() }, modernChrome: modern,
                                 onEnableControl: { Task { _ = try? await model.connection.request(.permissionSettings(id: "accessibility")) } }) {
                    if window != nil || modern { dismiss() } else { isStreaming = false }
                }
                // The whole screen is the Mac's.
                .toolbarVisibility(modern ? .hidden : .automatic, for: .tabBar)
                .modifier(GrokFullScreen(active: true))
            } else {
                launcher
            }
        }
    }

    private var canStream: Bool { model.pairing != nil && model.state == .connected }

    private var launcher: some View {
        List {
            Section {
                Button("Start Streaming", systemImage: "play.fill") { isStreaming = true }
                    .disabled(!canStream)
                OpenInWindowButton(target: .init(kind: .screen, macID: model.macID), title: "Stream in New Window")
                    .disabled(!canStream)
            } header: {
                Text("See and control \(model.hello?.hostname ?? "your Mac")")
                    .textCase(nil)
            } footer: {
                Text("Tap to click, drag to move, use the keyboard bar for shortcuts.")
            }

            OpenWindowsSection()

            Section {
                permission("Allow **Screen Recording** for perladev-agent", icon: "rectangle.dashed.badge.record")
                permission("Allow **Accessibility** to control the mouse and keyboard", icon: "cursorarrow.click")
            } header: {
                Text("First time on this Mac")
            } footer: {
                Text("System Settings → Privacy & Security. macOS asks the first time you stream.")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("Screen")
    }

    private func permission(_ text: LocalizedStringKey, icon: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: icon).foregroundStyle(.secondary)
        }
    }
}
