import PerlaKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// What's being written to each terminal, kept while the panel is closed.
@MainActor
@Observable
final class HerdrDrafts {
    static let shared = HerdrDrafts()

    struct Attachment: Identifiable {
        var name = "Photo"
        let id = UUID()
        var thumbnail: UIImage?
        /// Where it landed on the Mac, once it has.
        var path: String?
    }

    struct Draft {
        var text = ""
        var attachments: [Attachment] = []

        var message: String {
            attachments.compactMap(\.path).reduce(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                $0.contains($1) ? $0 : HerdrDrafts.joined($0, $1)
            }
        }

        var ready: Bool { !attachments.contains { $0.path == nil } && !message.isEmpty }
    }

    private var drafts: [String: Draft] = [:]

    static func key(_ store: HerdrStore, _ address: String) -> String { "terminal/\(store.clientID)/\(address)" }

    subscript(key: String) -> Draft {
        get { drafts[key] ?? Draft(text: UserDefaults.standard.string(forKey: "perla.draft." + key) ?? "") }
        set {
            let preference = "perla.draft." + key
            if self[key].text != newValue.text {
                if newValue.text.isEmpty { UserDefaults.standard.removeObject(forKey: preference) }
                else { UserDefaults.standard.set(newValue.text, forKey: preference) }
            }
            drafts[key] = newValue.text.isEmpty && newValue.attachments.isEmpty ? nil : newValue
        }
    }
    func forget(macID: String) {
        let prefixes = ["terminal/" + macID + "/", "bot/" + macID + ":"]
        drafts = drafts.filter { entry in !prefixes.contains(where: entry.key.hasPrefix) }
        let defaults = UserDefaults.standard
        let preferences = prefixes.flatMap { ["perla.draft." + $0, "perla.reading." + $0] }
        for key in defaults.dictionaryRepresentation().keys where preferences.contains(where: key.hasPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    func add(_ data: Data, name: String, thumbnail: UIImage?, to store: HerdrStore, address: String, insertPath: Bool) async throws {
        let key = Self.key(store, address)
        let attachment = Attachment(name: name, thumbnail: thumbnail)
        self[key].attachments.append(attachment)
        do {
            let path = try await store.put(data, name: name, beside: address)
            guard let index = self[key].attachments.firstIndex(where: { $0.id == attachment.id }) else { return }
            self[key].attachments[index].path = path
            if insertPath { self[key].text = Self.joined(self[key].text, path) + " " }
        } catch {
            self[key].attachments.removeAll { $0.id == attachment.id }
            throw error
        }
    }

    func addPhoto(_ data: Data, to store: HerdrStore, address: String, insertPath: Bool) async throws {
        guard let image = UIImage(data: data), let (bytes, name) = Self.prepared(image, original: data) else {
            throw HerdrError("That photo couldn’t be read.")
        }
        try await add(bytes, name: name, thumbnail: image.preparingThumbnail(of: CGSize(width: 128, height: 128)),
                      to: store, address: address, insertPath: insertPath)
    }

    func remove(_ attachment: Attachment, from key: String) {
        self[key].attachments.removeAll { $0.id == attachment.id }
        guard let path = attachment.path else { return }
        self[key].text = self[key].text.replacingOccurrences(of: path + " ", with: "").replacingOccurrences(of: path, with: "")
    }

    /// PNG and JPEG go as they are; anything else (HEIC from the camera) becomes a JPEG, smaller
    /// until it's under the engine's 8 MB.
    static func prepared(_ image: UIImage, original: Data) -> (Data, String)? {
        let stamp = UUID().uuidString
        let limit = 8_000_000
        if original.count <= limit, original.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return (original, "photo-\(stamp).png") }
        if original.count <= limit, original.starts(with: [0xFF, 0xD8, 0xFF]) { return (original, "photo-\(stamp).jpg") }
        var candidate = image
        for _ in 0..<6 {
            if let jpeg = candidate.jpegData(compressionQuality: 0.85), jpeg.count <= limit { return (jpeg, "photo-\(stamp).jpg") }
            let size = CGSize(width: candidate.size.width * 0.7, height: candidate.size.height * 0.7)
            candidate = UIGraphicsImageRenderer(size: size).image { _ in candidate.draw(in: CGRect(origin: .zero, size: size)) }
        }
        return nil
    }

    nonisolated static func joined(_ text: String, _ addition: String) -> String {
        guard !text.isEmpty, !addition.isEmpty else { return text + addition }
        return text.last?.isWhitespace == true || addition.first?.isWhitespace == true ? text + addition : text + " " + addition
    }
}

/// Herdr's compose: write, paste text or a screenshot, attach photos, or dictate. It goes to the
/// agent as one paste, then Enter. Photos are copied to the Mac and their path is typed in.
struct HerdrComposePanel: View {
    let store: HerdrStore
    let address: String
    let onSent: () -> Void

    @State private var dictation = HerdrDictation()
    @State private var spokenAfter = ""
    @State private var picked: [PhotosPickerItem] = []
    @State private var uploads = 0
    @State private var isSending = false
    @State private var problem: String?
    @FocusState private var isFocused: Bool

    private var drafts: HerdrDrafts { .shared }
    private var key: String { HerdrDrafts.key(store, address) }

    private var text: Binding<String> {
        Binding(get: { drafts[key].text }, set: { drafts[key].text = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !drafts[key].attachments.isEmpty { photos }
            TextField("Message", text: text, axis: .vertical)
                .lineLimit(1...8)
                .font(.body)
                .foregroundStyle(HerdrColor.foreground)
                .focused($isFocused)
                .accessibilityIdentifier("compose-text")
                .returnSends(text) { if canSend { Task { await send() } } }
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(HerdrColor.blocked)
            }
            controls
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .onAppear { isFocused = true }
        .onDisappear { dictation.cancel() }
        .onChange(of: dictation.transcript) { _, spoken in
            guard dictation.isActive || !spoken.isEmpty else { return }
            text.wrappedValue = HerdrDrafts.joined(spokenAfter, spoken)
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            for item in items {
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self) else {
                        problem = "That photo couldn't be read."
                        return
                    }
                    await upload(data)
                }
            }
        }
    }

    private var photos: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(drafts[key].attachments) { photo in
                    ZStack {
                        if let thumbnail = photo.thumbnail {
                            Image(uiImage: thumbnail).resizable().scaledToFill()
                        } else {
                            (HerdrColor.raised)
                        }
                        if photo.path == nil { ProgressView().tint(HerdrColor.foreground) }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) {
                        Button("Remove Photo", systemImage: "xmark.circle.fill") { remove(photo) }
                            .labelStyle(.iconOnly)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.6))
                            .font(.title3)
                            .padding(2)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(photo.path.map { "Photo, \(($0 as NSString).lastPathComponent)" } ?? "Photo, uploading")
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var recordingTint: Color { HerdrColor.working }
    private var controlTint: Color { HerdrColor.raised }

    private var controls: some View {
        HStack(spacing: 12) {
            PasteButton(supportedContentTypes: [.image, .plainText]) { providers in paste(providers) }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .tint(controlTint)
                .accessibilityIdentifier("compose-paste")

            PhotosPicker(selection: $picked, maxSelectionCount: 6, matching: .images) {
                Image(systemName: "paperclip")
                    .font(.title3)
                    .foregroundStyle(HerdrColor.muted)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Attach Photos")
            .accessibilityIdentifier("compose-attach")

            dictationStatus
            Spacer(minLength: 0)

            Button {
                Task { await toggleDictation() }
            } label: {
                Image(systemName: dictation.isActive ? "stop.fill" : "mic.fill")
                    .font(.body.weight(.semibold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(dictation.isActive ? recordingTint : controlTint)
            .accessibilityLabel(dictation.isActive ? "Stop Dictation" : "Dictate")
            .accessibilityIdentifier("compose-dictate")

            Button {
                Task { await send() }
            } label: {
                Group {
                    if isSending { ProgressView().tint(.white) } else { Image(systemName: "return").font(.body.weight(.bold)) }
                }
                .frame(width: 26, height: 26)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(HerdrColor.done)
            .disabled(!canSend)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("compose-send")
        }
    }

    @ViewBuilder
    private var dictationStatus: some View {
        switch dictation.state {
        case .preparing:
            Text("Getting ready…").font(.subheadline).foregroundStyle(HerdrColor.muted)
        case .listening:
            Text("Listening…").font(.subheadline.weight(.medium)).foregroundStyle(HerdrColor.working)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(HerdrColor.blocked).lineLimit(2)
        case .idle:
            EmptyView()
        }
    }

    private var canSend: Bool {
        !isSending && uploads == 0 && drafts[key].ready
    }

    // MARK: Actions

    private func toggleDictation() async {
        if dictation.isActive {
            await dictation.stop()
        } else {
            spokenAfter = text.wrappedValue
            await dictation.start()
        }
    }

    private func send() async {
        if dictation.isActive { await dictation.stop() }
        let message = drafts[key].message
        guard !message.isEmpty, !isSending else { return }
        isSending = true
        problem = nil
        defer { isSending = false }
        do {
            // Typing into a question only when the agent is asking one.
            try await store.compose(message, to: address, force: store.terminals[address]?.status == .blocked)
            drafts[key] = HerdrDrafts.Draft()
            onSent()
        } catch {
            problem = error.localizedDescription
        }
    }

    private func paste(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = provider.loadDataRepresentation(for: .image) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in await upload(data) }
                }
            } else {
                _ = provider.loadObject(ofClass: String.self) { string, _ in
                    guard let string else { return }
                    Task { @MainActor in insert(string) }
                }
            }
        }
    }

    private func insert(_ addition: String) {
        text.wrappedValue = HerdrDrafts.joined(text.wrappedValue, addition)
    }

    /// Copies a photo to the Mac beside the terminal and types its path.
    private func upload(_ data: Data) async {
        uploads += 1
        defer { uploads -= 1 }
        do { try await drafts.addPhoto(data, to: store, address: address, insertPath: true); problem = nil }
        catch { problem = error.localizedDescription }
    }

    private func remove(_ photo: HerdrDrafts.Attachment) { drafts.remove(photo, from: key) }

}

/// Attachment actions belong to the current draft. Opening this menu never creates another editor.
struct ChatAttachmentsMenu: View {
    let store: HerdrStore
    let address: String
    @Binding var pending: Int
    @Binding var problem: String?
    @State private var photosOpen = false
    @State private var filesOpen = false
    @State private var picked: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button("Add photos", systemImage: "photo.on.rectangle") { photosOpen = true }
            Button("Choose file", systemImage: "folder") { filesOpen = true }
            Button("Paste", systemImage: "doc.on.clipboard") {
                let clipboard = UIPasteboard.general
                if let data = clipboard.image?.pngData() {
                    load { try await HerdrDrafts.shared.addPhoto(data, to: store, address: address, insertPath: false) }
                } else if let string = clipboard.string {
                    let key = HerdrDrafts.key(store, address)
                    HerdrDrafts.shared[key].text = HerdrDrafts.joined(HerdrDrafts.shared[key].text, string)
                } else { problem = "The clipboard has no text or image to paste." }
            }
        } label: {
            Label("Add attachment", systemImage: "plus")
                .labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(.rect)
        }
        .photosPicker(isPresented: $photosOpen, selection: $picked, maxSelectionCount: 6, matching: .images)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            for item in items {
                load {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw HerdrError("That photo couldn’t be read.") }
                    try await HerdrDrafts.shared.addPhoto(data, to: store, address: address, insertPath: false)
                }
            }
        }
        .fileImporter(isPresented: $filesOpen, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            load {
                let data = try await Task.detached {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: 8_000_001) ?? Data()
                    guard data.count <= 8_000_000 else { throw HerdrError("Choose a file smaller than 8 MB.") }
                    return data
                }.value
                try await HerdrDrafts.shared.add(data, name: url.lastPathComponent, thumbnail: nil, to: store, address: address, insertPath: false)
            }
        }
    }

    private func load(_ operation: @escaping @MainActor () async throws -> Void) {
        pending += 1
        problem = nil
        Task {
            defer { pending -= 1 }
            do { try await operation() } catch { problem = error.localizedDescription }
        }
    }
}
