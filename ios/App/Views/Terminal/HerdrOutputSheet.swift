import PerlaKit
import SwiftUI

/// What a terminal has printed, as plain text to select from or share: the screen and its history,
/// from the Mac, which has all of it, even for a full-screen program. What this screen shows, if
/// the Mac can't be asked.
struct HerdrOutputSheet: View {
    let store: HerdrStore
    let address: String
    let onScreen: () -> String
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?

    /// About as much as anyone scrolls back through on a phone.
    static let lines = 2_000

    var body: some View {
        NavigationStack {
            Group {
                if let text {
                    ScrollView {
                        Text(text)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .defaultScrollAnchor(.bottom)
                    .accessibilityIdentifier("output-text")
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(store.terminals[address]?.displayName ?? "Output")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("output-done")
                }
                if let text {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: text)
                            .accessibilityIdentifier("output-share")
                    }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard text == nil else { return }
        if let read = try? await store.read(address, lines: Self.lines), !read.isEmpty {
            text = read
        } else {
            text = onScreen()
        }
    }
}
