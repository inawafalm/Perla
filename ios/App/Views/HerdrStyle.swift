import PerlaKit
import SwiftUI

// What Herdr mode looks like, shared by every Herdr screen: Herdr's dark theme, the colored
// space badges, status marks, and the small map of a tab's panes. Modeled on Herdr's own app.

/// Herdr's own dark theme, so the phone and the Mac look like one app.
enum HerdrColor {
    static let chrome = SwiftUI.Color(hex: 0x101114)
    static let canvas = SwiftUI.Color(hex: 0x131518)
    static let terminal = SwiftUI.Color(hex: 0x17191D)
    static let raised = SwiftUI.Color(hex: 0x2C2E31)
    static let selected = SwiftUI.Color.white.opacity(0.09)
    static let border = SwiftUI.Color.white.opacity(0.094)
    static let foreground = SwiftUI.Color(hex: 0xEEEEEF)
    static let terminalText = SwiftUI.Color(hex: 0xD2D4D9)
    static let muted = SwiftUI.Color(hex: 0x98999B)
    static let dim = SwiftUI.Color(hex: 0x696A6D)
    static let accent = SwiftUI.Color(hex: 0x96B2D7)
    static let working = SwiftUI.Color(hex: 0xE5C07B)
    static let blocked = SwiftUI.Color(hex: 0xF0705F)
    static let done = SwiftUI.Color(hex: 0x76A8FF)
}

extension SwiftUI.Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension HerdrStatus {
    var color: SwiftUI.Color {
        switch self {
        case .blocked, .error: HerdrColor.blocked
        case .working: HerdrColor.working
        case .done: HerdrColor.done
        case .idle: HerdrColor.dim
        }
    }

    var label: String {
        switch self {
        case .blocked: "Needs you"
        case .error: "Error"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }
}

struct HerdrStatusIcon: View {
    let status: HerdrStatus?

    var body: some View {
        if status == .working {
            ProgressView().controlSize(.mini).tint(HerdrColor.working).accessibilityLabel("Working")
        } else if let status {
            Circle().fill(status.color).frame(width: 7, height: 7).accessibilityLabel(status.label)
        }
    }
}


/// A space's colored letter, the same color for the same name everywhere.
struct SpaceBadge: View {
    let name: String
    var size: CGFloat = 34

    static let palette: [UInt32] = [0x2BB3A3, 0xE8875B, 0x5B8DEF, 0xB07CE8, 0xE0B341, 0xE36A8A, 0x5FB86A, 0x7A8BA6]

    var body: some View {
        let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        let color = SwiftUI.Color(hex: Self.palette[Int(hash % UInt32(Self.palette.count))])
        RoundedRectangle(cornerRadius: size * 0.26)
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// The orange "Needs you" pill.
struct NeedsYouPill: View {
    var body: some View {
        Text("Needs you")
            .font(.caption.weight(.semibold))
            .foregroundStyle(HerdrColor.working)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(HerdrColor.working.opacity(0.16), in: .rect(cornerRadius: 6))
    }
}

/// The blue dot on an agent that finished since anyone looked.
struct UnreadDot: View {
    var body: some View {
        Circle().fill(HerdrColor.done).frame(width: 8, height: 8).accessibilityLabel("Unread")
    }
}

/// The status mark at the end of an agent row: pill, unread dot, spinner, or nothing.
struct AgentMark: View {
    let terminal: HerdrTerminal

    var body: some View {
        switch terminal.attention {
        case .needsYou: NeedsYouPill()
        case .done: UnreadDot()
        case .working: ProgressView().controlSize(.small).tint(HerdrColor.done).accessibilityLabel("Working")
        case .idle: EmptyView()
        }
    }
}

/// A tab's panes as a small map, like Herdr draws them in lists and in a terminal's header.
struct TabMapView: View {
    let node: HerdrNode
    /// A pane to highlight, such as the one on screen.
    var highlighted: String?
    /// Panes whose agents need you get a dot.
    var needsYou: Set<String> = []
    var spacing: CGFloat = 2
    var cornerRadius: CGFloat = 2

    var body: some View {
        content(node)
            .accessibilityElement()
            .accessibilityLabel("\(node.terminals.count) pane\(node.terminals.count == 1 ? "" : "s")")
    }

    private func content(_ node: HerdrNode) -> AnyView {
        switch node {
        case .terminal(_, let address):
            return AnyView(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(address == highlighted ? HerdrColor.accent : HerdrColor.muted.opacity(0.45))
                    .overlay(alignment: .topTrailing) {
                        if needsYou.contains(address) {
                            Circle().fill(HerdrColor.working).frame(width: 4, height: 4).padding(1.5)
                        }
                    })
        case .row(_, let children):
            return AnyView(HStack(spacing: spacing) { ForEach(children, id: \.self) { content($0) } })
        case .column(_, let children):
            return AnyView(VStack(spacing: spacing) { ForEach(children, id: \.self) { content($0) } })
        case .other:
            return AnyView(RoundedRectangle(cornerRadius: cornerRadius).fill(HerdrColor.raised))
        }
    }
}

extension Date {
    /// "now", "4m", "2h", "3d", as Herdr's lists show it.
    var herdrAge: String {
        let seconds = max(0, -timeIntervalSinceNow)
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86400: return "\(Int(seconds / 3600))h"
        default: return "\(Int(seconds / 86400))d"
        }
    }
}
