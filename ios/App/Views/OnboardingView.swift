import PerlaKit
import SwiftUI

struct OnboardingView: View {
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    /// Shown as a sheet to pair another Mac.
    var isAddingMac = false
    @State private var host = ""
    @State private var port = String(PDProtocol.defaultPort)
    @State private var code = ""
    @State private var isPairing = false
    @State private var error: String?
    @FocusState private var focused: Field?

    private enum Field { case host, code }

    private static let agentCommand = "swift run perladev-agent"

    private var digits: String { code.filter(\.isNumber) }
    private var canPair: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && digits.count == 6 && !isPairing
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "laptopcomputer.and.iphone")
                            .font(.largeTitle)
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(isAddingMac ? "Add a Mac" : "Connect your Mac")
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text("Terminals, Claude Code, Git and your screen, wherever you are. Everything runs on your Mac over Tailscale.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                }

                Section {
                    LabeledContent {
                        Button("Copy command", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = Self.agentCommand
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    } label: {
                        Text(Self.agentCommand)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("1. Run the agent on your Mac")
                } footer: {
                    Text("It prints your Mac's name and a 6-digit code. Already running in the background? Use `perladev-agent pair`.")
                }

                Section {
                    LabeledContent("Mac") {
                        TextField("name.ts.net or 100.x.y.z", text: $host)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($focused, equals: .host)
                            .submitLabel(.next)
                            .onSubmit { focused = .code }
                            .accessibilityLabel("Mac")
                    }
                    LabeledContent("Code") {
                        TextField("000 000", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .font(.body.monospaced())
                            .multilineTextAlignment(.trailing)
                            .focused($focused, equals: .code)
                            .onChange(of: code) { _, new in
                                if new.filter(\.isNumber).count > 6 { code = String(new.filter(\.isNumber).prefix(6)) }
                            }
                            .accessibilityLabel("Code")
                    }
                    DisclosureGroup("Port") {
                        TextField("7878", text: $port)
                            .keyboardType(.numberPad)
                            .accessibilityLabel("Port")
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.danger)
                    }
                } header: {
                    Text("2. Enter the Mac and code it shows")
                } footer: {
                    Label("Or scan the QR code it prints with the Camera app.", systemImage: "qrcode.viewfinder")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                Button {
                    Task { await pair() }
                } label: {
                    HStack {
                        if isPairing { ProgressView().controlSize(.small) }
                        Text(isPairing ? "Connecting…" : "Connect")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canPair)
                .padding()
            }
            .toolbar {
                if isAddingMac {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
        }
    }

    private func pair() async {
        focused = nil
        isPairing = true
        error = nil
        defer { isPairing = false }
        let host = host.trimmingCharacters(in: .whitespaces)
        let port = UInt16(port) ?? PDProtocol.defaultPort
        do {
            let token = try await AgentConnection.redeem(code: digits, host: host, port: port)
            fleet.add(Pairing(host: host, port: port, token: token))
        } catch {
            self.error = error.localizedDescription
        }
    }
}
