import PerlaKit
import SwiftUI

// Herdr mode itself lives in Views/Herdr: the inbox, spaces, jump search, banner and sidebar.

/// A one-line count of a Mac's terminals, for the Macs list.
struct HerdrSummary: View {
    let link: HerdrLink

    private var text: String {
        guard let store = link.store else { return "Checking terminals…" }
        switch store.state {
        case .connecting: return "Connecting to terminals…"
        case .failed: return "Can't reach terminals"
        case .connected: return store.summary
        }
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.secondary)
            .lineLimit(2)
    }
}
