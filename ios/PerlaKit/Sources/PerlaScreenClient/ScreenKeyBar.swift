#if os(iOS)
import SwiftUI

/// Soft-key bar for the screen viewer, modeled on TerminalKeyBar: latched
/// modifier toggles (tap = armed one-shot, tap again = locked, again = off)
/// plus the keys a Mac needs that the soft keyboard lacks. Mounted via
/// .safeAreaInset — NEVER inputAccessoryView (kills the soft keyboard;
/// documented terminal bug).
struct ScreenKeyBar: View {
    let controller: ScreenStreamController

    enum ModifierState { case off, armed, locked }

    private struct Mod: Identifiable {
        let id: Int      // wire bitmask bit
        let symbol: String
    }

    private let mods: [Mod] = [
        Mod(id: 8, symbol: "⌘"),
        Mod(id: 4, symbol: "⌥"),
        Mod(id: 2, symbol: "⌃"),
        Mod(id: 1, symbol: "⇧"),
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(mods) { mod in
                    modKey(mod)
                }
                divider
                key("esc") { controller.sendKeyTap(hid: 41) }
                key("tab") { controller.sendKeyTap(hid: 43) }
                divider
                key("←") { controller.sendKeyTap(hid: 80) }
                key("↓") { controller.sendKeyTap(hid: 81) }
                key("↑") { controller.sendKeyTap(hid: 82) }
                key("→") { controller.sendKeyTap(hid: 79) }
                divider
                ForEach(1...12, id: \.self) { n in
                    key("F\(n)") { controller.sendKeyTap(hid: 57 + n) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.ultraThinMaterial)
    }

    private func modKey(_ mod: Mod) -> some View {
        let state = controller.modifierState(mod.id)
        return Button {
            controller.cycleModifier(mod.id)
        } label: {
            Text(mod.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(state == .off ? PerlaTheme.textSecondary : Color.black)
                .frame(width: 44, height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(background(for: state))
                )
                .overlay {
                    // Locked gets an underline so armed vs locked reads at a glance.
                    if state == .locked {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.black.opacity(0.5), lineWidth: 2)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private func background(for state: ModifierState) -> Color {
        switch state {
        case .off: Color.white.opacity(0.08)
        case .armed: PerlaTheme.accent.opacity(0.75)
        case .locked: PerlaTheme.accent
        }
    }

    private func key(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(PerlaTheme.textSecondary)
                .frame(minWidth: 40)
                .frame(height: 36)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
            .frame(width: 1, height: 24)
    }
}
#endif
