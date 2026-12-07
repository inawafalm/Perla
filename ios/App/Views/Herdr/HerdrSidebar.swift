import PerlaKit
import SwiftUI

// Big screens: the home list (HerdrHome.swift) as a sidebar beside the terminal, as in the Mac's
// window: search, the spaces, the agents with waiting ones' choices, then Settings, Add Mac and the
// Mac's own screens.

struct HerdrSplitView: View {
    @Environment(HerdrNavigator.self) private var nav

    var body: some View {
        @Bindable var nav = nav
        NavigationSplitView(columnVisibility: $nav.columns) {
            HerdrHomeScreen()
                .environment(\.herdrInSidebar, true)
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 340)
        } detail: {
            HerdrDetail()
        }
        .navigationSplitViewStyle(.balanced)
        // A phone on its side is still compact; with this much width it gets the sidebar anyway.
        .environment(\.horizontalSizeClass, .regular)
    }
}

private struct HerdrDetail: View {
    @Environment(HerdrNavigator.self) private var nav

    var body: some View {
        @Bindable var nav = nav
        switch nav.selection {
        case .mac?:
            HerdrMacContent()
        case let place?:
            NavigationStack(path: $nav.detailPath) {
                HerdrDestination(place: place).herdrDestinations()
            }
            .id(place)
        case nil:
            ContentUnavailableView("No Terminal Open", systemImage: "terminal", description: Text("Choose one in the sidebar."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(HerdrColor.canvas.ignoresSafeArea())
        }
    }
}
