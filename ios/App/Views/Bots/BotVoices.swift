import PerlaKit
import SwiftUI

// Voices for bots. A voice comes from a provider you have an API key for; the key is typed here and
// kept on the Mac, which is what talks to the provider. Each bot then gets a voice of its own.

/// The voice providers a Mac knows: which have a key, and the way to give one.
struct VoiceProvidersView: View {
    let mac: AppModel

    var body: some View {
        List {
            Section {
                ForEach(mac.bots.providers) { provider in
                    NavigationLink {
                        VoiceProviderForm(mac: mac, id: provider.id)
                    } label: {
                        LabeledContent(provider.name) {
                            Text(provider.hasKey ? provider.keyHint ?? "Key Saved" : "No Key")
                                .foregroundStyle(provider.hasKey ? .secondary : .tertiary)
                        }
                    }
                    .accessibilityIdentifier("voice-provider")
                }
            } footer: {
                Text("A key is kept on \(mac.displayName) and never shown again. \(mac.displayName) asks the provider to say a bot's message the first time you listen to it, which the provider charges you for.")
            }
        }
        .overlay { if mac.bots.providers.isEmpty { ProgressView() } }
        .navigationTitle("Voices")
        .navigationBarTitleDisplayMode(.inline)
        .task { await mac.bots.refreshProviders() }
    }
}

/// One provider: its API key, and where it is and which model it uses when those aren't the usual.
private struct VoiceProviderForm: View {
    let mac: AppModel
    let id: String
    @Environment(\.dismiss) private var dismiss

    @State private var key = ""
    @State private var address = ""
    @State private var model = ""
    @State private var loaded = false
    @State private var isBusy = false
    @State private var problem: String?
    /// The provider's speech models: its own list for your key, or before there's a key the ones Perla
    /// knows of. Nil until asked, or when the Mac couldn't be.
    @State private var models: [VoiceInfo]?

    private var provider: VoiceProvider? { mac.bots.providers.first { $0.id == id } }

    var body: some View {
        Form {
            if let provider {
                Section {
                    SecureField(provider.hasKey ? "Saved \(provider.keyHint ?? "")" : "API Key", text: $key)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("voice-key")
                } header: {
                    Text("API Key")
                } footer: {
                    Text(provider.hasKey ? "Type a new key to replace the saved one." : "From your account with \(provider.name).")
                }
                Section {
                    if provider.id == "xai" {
                        LabeledContent("Model", value: "Grok Text to Speech")
                    } else if let models, !models.isEmpty {
                        // The newest first; with a key, what the provider itself lists that day.
                        Picker("Model", selection: $model) {
                            if let usual = models.first(where: { $0.id == provider.defaultModel }) {
                                Text("\(usual.name) (the usual)").tag("")
                            } else {
                                Text(provider.defaultModel.isEmpty ? "None Chosen" : provider.defaultModel).tag("")
                            }
                            ForEach(models.filter { $0.id != provider.defaultModel }) { item in
                                VStack(alignment: .leading) {
                                    Text(item.name)
                                    if let detail = item.detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                                }
                                .tag(item.id)
                            }
                            if !model.isEmpty, !models.contains(where: { $0.id == model }) { Text(model).tag(model) }
                        }
                        .pickerStyle(.navigationLink)
                        .accessibilityIdentifier("voice-model")
                    } else {
                        TextField(provider.defaultModel.isEmpty ? "Its Name" : provider.defaultModel, text: $model)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                } header: {
                    Text("Model")
                } footer: {
                    Text([provider.needsBaseURL ? "The name of the service's speech model." : nil,
                          provider.hasKey && provider.listsVoices && provider.id != "xai" ? "These are the models \(provider.name) lists for your key today." : nil,
                          provider.note].compactMap { $0 }.joined(separator: " "))
                }
                Section {
                    TextField(provider.needsBaseURL ? "https://example.com/v1" : "The Usual Address", text: $address)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text(provider.needsBaseURL ? "Where It Is" : "Address")
                } footer: {
                    Text(provider.needsBaseURL
                         ? "The address of a service that answers OpenAI's speech API. A voice is then chosen by typing its id."
                         : "Leave this empty unless you reach \(provider.name) through an address of your own.")
                }
                if provider.hasKey {
                    Section {
                        Button("Remove Key", role: .destructive) { save(key: "") }
                    }
                }
            }
        }
        .navigationTitle(provider?.name ?? "Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(key: key.isEmpty ? nil : key) }
                    .disabled(isBusy || (key.isEmpty && provider?.hasKey != true))
                    .accessibilityIdentifier("voice-save")
            }
        }
        .alert("Couldn't Save That", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
        .task {
            guard !loaded, let provider else { return }
            loaded = true
            address = provider.baseURL ?? ""
            model = provider.model ?? ""
        }
        // Again once there's a key: then they're the provider's own list.
        .task(id: provider?.hasKey) {
            models = try? await mac.bots.speechModels(of: id)
        }
    }

    private func save(key: String?) {
        isBusy = true
        Task {
            do {
                let hadKey = provider?.hasKey == true
                try await mac.bots.setProvider(id, key: key, baseURL: address, model: model)
                self.key = ""
                // A first key stays here, so its models can be chosen next.
                if hadKey || key == "" || provider?.id == "xai" { dismiss() }
            } catch {
                problem = error.localizedDescription
            }
            isBusy = false
        }
    }
}

/// Choosing a bot's voice: the phone's own, or one from a provider that has a key. Each can be heard first.
struct BotVoicePicker: View {
    let mac: AppModel
    let botID: String

    @State private var voices: [String: [VoiceInfo]] = [:]
    @State private var problems: [String: String] = [:]
    @State private var typed = ""
    /// The voice whose sample is being fetched.
    @State private var sampling: String?
    @State private var problem: String?

    private var bot: Bot? { mac.bots.bot(botID) }
    private var ready: [VoiceProvider] { mac.bots.providers.filter { $0.hasKey } }

    var body: some View {
        List {
            Section {
                row(title: "This iPhone's Voice", detail: "Read by the phone, in the language of the message", choice: nil)
            }
            ForEach(ready) { provider in
                Section(provider.name) {
                    if !provider.listsVoices {
                        HStack {
                            TextField("Voice ID", text: $typed)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Button("Use") { choose(BotVoiceChoice(provider: provider.id, id: typed, name: typed)) }
                                .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        if let voice = bot?.voice, voice.provider == provider.id {
                            row(title: voice.name, detail: nil, choice: voice)
                        }
                    } else if let list = voices[provider.id] {
                        ForEach(list) { voice in
                            row(title: voice.name, detail: voice.detail, choice: BotVoiceChoice(provider: provider.id, id: voice.id, name: voice.name))
                        }
                    } else if let problem = problems[provider.id] {
                        Text(problem).font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
            }
            Section {
                NavigationLink("Voice Providers") { VoiceProvidersView(mac: mac) }
            } footer: {
                Text(ready.isEmpty ? "Add a key for ElevenLabs, OpenAI, xAI or another provider to choose from its voices."
                                   : "Listening to a voice here asks its provider for a few words, as hearing a message does.")
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn't Do That", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
        // Again when a key is added from here.
        .task(id: ready.map(\.id)) {
            await mac.bots.refreshProviders()
            for provider in ready where provider.listsVoices && voices[provider.id] == nil {
                do {
                    voices[provider.id] = try await mac.bots.voices(of: provider.id)
                    problems[provider.id] = nil
                } catch {
                    problems[provider.id] = error.localizedDescription
                }
            }
        }
        .onDisappear { BotVoice.shared.stop() }
    }

    /// A voice: tap to choose it, and the button at its end to hear it.
    private func row(title: String, detail: String?, choice: BotVoiceChoice?) -> some View {
        let chosen = bot?.voice == choice
        let key = choice.map { "\($0.provider):\($0.id)" }
        return HStack {
            Button { choose(choice) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(.primary)
                        if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if chosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            if let choice {
                Button("Listen", systemImage: sampling == key ? "ellipsis" : "play.circle") { listen(choice) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 36)
                    .disabled(sampling != nil)
            }
        }
    }

    private func choose(_ choice: BotVoiceChoice?) {
        Task {
            do { try await mac.bots.setVoice(botID, choice) } catch { problem = error.localizedDescription }
        }
    }

    private func listen(_ choice: BotVoiceChoice) {
        sampling = "\(choice.provider):\(choice.id)"
        Task {
            do {
                let audio = try await mac.bots.sample(choice, saying: "Hi, I'm \(bot?.name ?? "your bot"). This is how I sound.")
                try BotVoice.shared.play(audio)
            } catch {
                problem = error.localizedDescription
            }
            sampling = nil
        }
    }
}
