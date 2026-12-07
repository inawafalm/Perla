#if DEBUG
import ActivityKit
import PerlaKit
import SwiftUI
import WidgetKit

// For checking the agents widget and Live Activity by eye:
// `simctl launch … -agentsGallery lock|widgets|standby|standbyfull|standbynight|activity`.
// The views are the real ones, in frames the size the system gives them.

struct AgentsGallery: View {
    let page: String
    private let board = AgentBoard.sample
    /// Nothing waiting: a working agent leads.
    private let busy = AgentBoard(working: 2, done: 1, agents: Array(AgentBoard.sample.agents.dropFirst()))
    private var overview: AgentsOverview { AgentsOverview([MacBoard(id: "sample", name: "MacBook Pro", board: board, updated: .now)]) }

    var body: some View {
        switch page {
        case "standbyfull": sideways(standByActivity(board))
        case "standbynight": sideways(night(standByActivity(board).background(.black)))
        default: pages
        }
    }

    private var pages: some View {
        ScrollView {
            VStack(spacing: 22) {
                switch page {
                case "widgets": widgets
                case "standby": standBy
                default: lockScreen
                }
            }
            .padding(.vertical, 60)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.32), Color(red: 0.05, green: 0.06, blue: 0.1)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .task {
            // A real one too, for the Dynamic Island once the app is in the background.
            guard page == "activity" else { return }
            for activity in Activity<AgentsActivityAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
            _ = try? Activity.request(attributes: AgentsActivityAttributes(macID: "sample", macName: "MacBook Pro"),
                                      content: ActivityContent(state: board, staleDate: nil))
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7)).frame(maxWidth: .infinity)
    }

    /// StandBy at night draws everything in one dim red.
    private func night(_ view: some View) -> some View {
        view.grayscale(1).colorMultiply(Color(red: 1, green: 0.25, blue: 0.2)).brightness(-0.1)
    }

    /// StandBy at its real size on a phone held upright: turn the screenshot a quarter back.
    private func sideways(_ view: some View) -> some View {
        view.rotationEffect(.degrees(90))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .ignoresSafeArea()
            .statusBarHidden()
    }

    private func activityCard(_ board: AgentBoard) -> some View {
        AgentsActivityView(macName: "MacBook Pro", macID: "sample", board: board, fullscreen: false)
            .background(AgentTint.canvas.opacity(0.94))
            .clipShape(.rect(cornerRadius: 24))
            .frame(width: 370)
    }

    @ViewBuilder private var lockScreen: some View {
        caption("Dynamic Island, compact")
        HStack {
            AgentsIsland.Symbol(board: board).padding(.leading, 14)
            Spacer()
            AgentsIsland.Counts(board: board).padding(.trailing, 14)
        }
        .frame(width: 250, height: 37)
        .background(.black, in: .capsule)
        .environment(\.colorScheme, .dark)
        caption("Dynamic Island, expanded")
        VStack(spacing: 6) {
            HStack {
                AgentsIsland.Leading(board: board).padding(.leading, 4)
                Spacer()
                AgentsIsland.Trailing(board: board).padding(.trailing, 4)
            }
            AgentsIsland.Bottom(board: board, macID: "sample")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 371)
        .background(.black, in: .rect(cornerRadius: 44))
        .environment(\.colorScheme, .dark)
        caption("Lock Screen")
        activityCard(board)
        caption("Lock Screen, nothing waiting")
        activityCard(busy)
        caption("Lock Screen, nothing going on")
        activityCard(AgentBoard())
    }

    private func widget(_ family: WidgetFamily, width: CGFloat, height: CGFloat) -> some View {
        AgentsWidgetView(overview: overview, family: family)
            .padding(16)
            .frame(width: width, height: height)
            .background(AgentsBackground())
            .clipShape(.rect(cornerRadius: 22))
    }

    @ViewBuilder private var widgets: some View {
        caption("Small and medium")
        widget(.systemSmall, width: 170, height: 170)
        widget(.systemMedium, width: 364, height: 170)
        caption("Lock Screen accessories")
        HStack(spacing: 14) {
            AgentsWidgetView(overview: overview, family: .accessoryRectangular).frame(width: 172, height: 76)
            AgentsWidgetView(overview: overview, family: .accessoryCircular).frame(width: 76, height: 76)
        }
        .foregroundStyle(.white)
        caption("StandBy at night (red tint)")
        HStack(spacing: 14) {
            night(AgentsWidgetView(overview: overview, family: .systemSmall).padding(16).frame(width: 170, height: 170).background(.black))
            night(widget(.systemSmall, width: 170, height: 170))
        }
    }

    private func standByActivity(_ board: AgentBoard) -> some View {
        AgentsActivityView(macName: "MacBook Pro", macID: "sample", board: board, fullscreen: true)
            .frame(width: 852, height: 393)
            .background(AgentTint.canvas)
    }

    @ViewBuilder private var standBy: some View {
        caption("StandBy, full screen (scaled to fit)")
        standByActivity(board).scaleEffect(0.44).frame(width: 375, height: 173)
        caption("StandBy, nothing waiting")
        standByActivity(busy).scaleEffect(0.44).frame(width: 375, height: 173)
        caption("StandBy, nothing going on")
        standByActivity(AgentBoard()).scaleEffect(0.44).frame(width: 375, height: 173)
        caption("StandBy at night")
        night(standByActivity(board).background(.black)).scaleEffect(0.44).frame(width: 375, height: 173)
    }
}
#endif
