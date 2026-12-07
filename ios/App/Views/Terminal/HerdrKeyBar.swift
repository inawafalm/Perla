import GameController
import SwiftUI

/// Whether a hardware keyboard is attached (an iPad's Magic Keyboard, a Bluetooth one).
@MainActor
@Observable
final class HardwareKeyboard {
    static let shared = HardwareKeyboard()
    private(set) var isConnected = GCKeyboard.coalesced != nil
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        observers = [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isConnected = GCKeyboard.coalesced != nil }
            }
        }
    }
}

/// Herdr's floating key bar: the keys a phone keyboard doesn't have, in a capsule, over four pages.
/// The first has what answering an agent takes (Up, Down, Return, Esc) without opening the keyboard.
/// Every key goes through the terminal as if typed; arrows repeat while held.
struct HerdrKeyBar: View {
    let surface: HerdrSurface
    @State private var page: Int? = 0

    private static let symbolPages: [[String]] = [["\\", "-", "_", "`", "$", "<", ">"], ["{", "}", "[", "]", "&", "*"]]
    private static var pageCount: Int { symbolPages.count + 2 }

    var body: some View {
        VStack(spacing: 2) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    keys
                        .containerRelativeFrame(.horizontal)
                        .id(0)
                    moreKeys
                        .containerRelativeFrame(.horizontal)
                        .id(1)
                    ForEach(Array(Self.symbolPages.enumerated()), id: \.offset) { index, symbols in
                        HStack(spacing: 0) {
                            ForEach(symbols, id: \.self) { symbol in
                                key(symbol, id: "key-\(symbol)") { surface.press(Array(symbol.utf8)) }
                            }
                        }
                        .containerRelativeFrame(.horizontal)
                        .id(index + 2)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $page)
            .frame(height: 34)

            HStack(spacing: 5) {
                ForEach(0..<Self.pageCount, id: \.self) { index in
                    Circle()
                        .fill(index == (page ?? 0) ? HerdrColor.foreground : HerdrColor.dim)
                        .frame(width: 4, height: 4)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Page \((page ?? 0) + 1) of \(Self.pageCount)")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
    }

    private var keys: some View {
        HStack(spacing: 0) {
            key("esc", id: "key-esc") { surface.press([0x1B]) }
            latch("ctrl", id: "key-ctrl", isOn: surface.isControlLatched) { surface.isControlLatched.toggle() }
            key("tab", id: "key-tab") { surface.press([0x09]) }
            arrow(.up)
            arrow(.down)
            symbolKey("return", id: "key-return", label: "Return") { surface.press([0x0D]) }
            key("^C", id: "key-interrupt", label: "Control C") { surface.press([0x03]) }
        }
    }

    private var moreKeys: some View {
        HStack(spacing: 0) {
            latch("alt", id: "key-alt", isOn: surface.isAltLatched) { surface.isAltLatched.toggle() }
            key("⇧tab", id: "key-shift-tab", label: "Shift Tab") { surface.press([0x1B, 0x5B, 0x5A]) }
            arrow(.left)
            arrow(.right)
            key("~", id: "key-~") { surface.press(Array("~".utf8)) }
            key("/", id: "key-/") { surface.press(Array("/".utf8)) }
            key("|", id: "key-|") { surface.press(Array("|".utf8)) }
        }
    }

    /// An arrow key, pressed again and again while held.
    private func arrow(_ arrow: HerdrSurface.Arrow) -> some View {
        let (symbol, name): (String, String) = switch arrow {
        case .up: ("arrow.up", "Up")
        case .down: ("arrow.down", "Down")
        case .left: ("arrow.left", "Left")
        case .right: ("arrow.right", "Right")
        }
        return symbolKey(symbol, id: "key-\(name.lowercased())", label: name) { surface.press(arrow) }
            .buttonRepeatBehavior(.enabled)
    }

    private func symbolKey(_ symbol: String, id: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(HerdrColor.foreground)
                .frame(maxWidth: .infinity, minHeight: 34)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func key(_ title: String, id: String, label: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.monospaced())
                .foregroundStyle(HerdrColor.foreground)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 34)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? title)
        .accessibilityIdentifier(id)
    }

    /// A sticky modifier: on for the next key, then off by itself.
    private func latch(_ title: String, id: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.monospaced())
                .foregroundStyle(isOn ? HerdrColor.chrome : HerdrColor.foreground)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(isOn ? HerdrColor.accent : .clear, in: .capsule)
                .frame(minHeight: 34)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityLabel(title == "ctrl" ? "Control" : "Option")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

extension View {
    /// On a hardware keyboard, Return sends and Shift-Return (or Option-Return) starts a new line,
    /// as in Messages. The on-screen keyboard's Return still starts a new line.
    ///
    /// Two ways in, because a multi-line text field takes Return itself: the key press when SwiftUI
    /// sees it, else the new line it typed, which is taken back out.
    func returnSends(_ text: Binding<String>, _ send: @escaping () -> Void) -> some View {
        onKeyPress(.return, phases: .down) { press in
            guard GCKeyboard.coalesced != nil, !press.modifiers.contains(.shift), !press.modifiers.contains(.option) else { return .ignored }
            send()
            return .handled
        }
        .onChange(of: text.wrappedValue) { old, new in
            guard HardwareReturn.typedNewLine(old: old, new: new), HardwareReturn.sends else { return }
            text.wrappedValue = old
            send()
        }
    }
}

enum HardwareReturn {
    /// Return on an attached keyboard with neither Shift nor Option held.
    @MainActor static var sends: Bool {
        guard let keys = GCKeyboard.coalesced?.keyboardInput else { return false }
        let held: [GCKeyCode] = [.leftShift, .rightShift, .leftAlt, .rightAlt]
        return !held.contains { keys.button(forKeyCode: $0)?.isPressed == true }
    }

    /// Whether `new` is `old` with one new line typed into it.
    nonisolated static func typedNewLine(old: String, new: String) -> Bool {
        guard new.count == old.count + 1 else { return false }
        let a = Array(old), b = Array(new)
        let at = a.indices.first { a[$0] != b[$0] } ?? a.count
        return b[at] == "\n" && Array(b[..<at] + b[(at + 1)...]) == a
    }
}

