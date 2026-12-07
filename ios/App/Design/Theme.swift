import SwiftUI
import UIKit

/// The status colors. Everything else uses the system's own styles.
enum Theme {
    static let accent = Color.accentColor
    /// Text and icons on a solid accent fill.
    static let onAccent = Color.white

    static let success = Color.green
    /// Only for things that need you.
    static let warning = Color.orange
    static let danger = Color.red
    static let info = Color.blue
    static let neutral = Color.secondary

    static let ink = Color.primary
    static let secondary = Color.secondary

    static let terminalBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x13 / 255, green: 0x19 / 255, blue: 0x16 / 255, alpha: 1)
            : UIColor(red: 0xF4 / 255, green: 0xF5 / 255, blue: 0xEF / 255, alpha: 1)
    })

}

// MARK: - Status

enum StatusTone {
    case success, warning, danger, info, neutral, accent

    var color: Color {
        switch self {
        case .success: Theme.success
        case .warning: Theme.warning
        case .danger: Theme.danger
        case .info: Theme.info
        case .neutral: Theme.secondary
        case .accent: Theme.accent
        }
    }
}

struct StatusDot: View {
    let tone: StatusTone
    var pulsing = false
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: 8, height: 8)
            .overlay {
                if pulsing {
                    Circle()
                        .stroke(tone.color.opacity(0.5), lineWidth: 2)
                        .scaleEffect(pulse ? 2.2 : 1)
                        .opacity(pulse ? 0 : 1)
                }
            }
            .onAppear {
                guard pulsing else { return }
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true }
            }
            .accessibilityHidden(true)
    }
}
