import Foundation
import CoreGraphics
import Carbon.HIToolbox

/// Synthesizes CGEvents from iPad ScreenInputEvents. Runs on .main (input
/// arrives on the connection's main-queue receive loop; posting is µs).
///
/// Coordinates: normalized 0–1 → the captured area (CGDisplayBounds, or the
/// adapted window's frame), which is in
/// GLOBAL POINTS with top-left origin — the same space CGEvent mouse
/// locations use, so Retina scale is irrelevant and multi-display offsets
/// come free.
///
/// Posting silently no-ops when Accessibility isn't granted — the permission
/// chip on the host UI and ScreenStarted.inputUnavailable are the signals.
@MainActor
final class ScreenInputInjector {
    /// What the stream shows, in global points: the display or an adapted window.
    private let bounds: () -> CGRect
    /// Button currently held (drag synthesis): 0 left, 1 right.
    private var buttonDown: Int?
    private var lastPosition: CGPoint

    init(bounds: @escaping () -> CGRect) {
        self.bounds = bounds
        let b = bounds()
        lastPosition = CGPoint(x: b.midX, y: b.midY)
    }

    func handle(_ event: PerlaLink.ScreenInputEvent) {
        switch event.kind {
        case "move":
            guard let p = position(event) else { return }
            postMouse(moveTo: p, mods: event.mods)
        case "down":
            guard let p = position(event) else { return }
            let button = event.button ?? 0
            buttonDown = button
            postButton(down: true, button: button, at: p, clicks: event.clicks ?? 1, mods: event.mods)
        case "up":
            let p = position(event) ?? lastPosition
            let button = event.button ?? buttonDown ?? 0
            buttonDown = nil
            postButton(down: false, button: button, at: p, clicks: event.clicks ?? 1, mods: event.mods)
        case "click":
            guard let p = position(event) else { return }
            let button = event.button ?? 0
            let clicks = event.clicks ?? 1
            postButton(down: true, button: button, at: p, clicks: clicks, mods: event.mods)
            postButton(down: false, button: button, at: p, clicks: clicks, mods: event.mods)
        case "scroll":
            postScroll(dx: event.dx ?? 0, dy: event.dy ?? 0, mods: event.mods)
        case "keyDown", "keyUp":
            guard let hid = event.key, let keyCode = Self.hidToKeyCode[hid] else { return }
            postKey(down: event.kind == "keyDown", keyCode: keyCode, mods: event.mods)
        case "text":
            guard let text = event.text, !text.isEmpty else { return }
            postText(text)
        default:
            break
        }
    }

    // MARK: - Mouse

    private func position(_ event: PerlaLink.ScreenInputEvent) -> CGPoint? {
        guard let x = event.x, let y = event.y else { return nil }
        let b = bounds()
        let p = CGPoint(
            x: b.origin.x + min(max(x, 0), 1) * b.width,
            y: b.origin.y + min(max(y, 0), 1) * b.height
        )
        lastPosition = p
        return p
    }

    private func postMouse(moveTo p: CGPoint, mods: Int?) {
        let type: CGEventType = switch buttonDown {
        case 0: .leftMouseDragged
        case 1: .rightMouseDragged
        case .some: .otherMouseDragged
        case nil: .mouseMoved
        }
        let button: CGMouseButton = buttonDown == 1 ? .right : buttonDown.map { $0 >= 2 ? .center : .left } ?? .left
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.flags = Self.flags(mods)
        e.post(tap: .cghidEventTap)
    }

    private func postButton(down: Bool, button: Int, at p: CGPoint, clicks: Int, mods: Int?) {
        let (type, cgButton): (CGEventType, CGMouseButton) = switch (button, down) {
        case (1, true): (.rightMouseDown, .right)
        case (1, false): (.rightMouseUp, .right)
        case (2..., true): (.otherMouseDown, .center)
        case (2..., false): (.otherMouseUp, .center)
        case (_, true): (.leftMouseDown, .left)
        case (_, false): (.leftMouseUp, .left)
        }
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: cgButton) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(max(clicks, 1)))
        e.flags = Self.flags(mods)
        e.post(tap: .cghidEventTap)
    }

    private func postScroll(dx: Double, dy: Double, mods: Int?) {
        // Pixel units = precise scrolling (what modern trackpads send).
        guard let e = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(dy.rounded()),
            wheel2: Int32(dx.rounded()),
            wheel3: 0
        ) else { return }
        e.flags = Self.flags(mods)
        e.post(tap: .cghidEventTap)
    }

    // MARK: - Keyboard

    private func postKey(down: Bool, keyCode: CGKeyCode, mods: Int?) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down) else { return }
        e.flags = Self.flags(mods)
        e.post(tap: .cghidEventTap)
    }

    /// IME-safe unicode insertion: no layout mapping, works for any text the
    /// soft keyboard produces. Secure input fields (password prompts) reject
    /// synthetic text — known macOS limitation, surfaced in the iPad UI copy.
    private func postText(_ text: String) {
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            var end = min(i + 20, units.count)
            // Never split a surrogate pair across events.
            if end < units.count, (0xD800...0xDBFF).contains(units[end - 1]) {
                end += 1
            }
            var chunk = Array(units[i..<end])
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
            else { return }
            down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            i = end
        }
    }

    private static func flags(_ mods: Int?) -> CGEventFlags {
        guard let mods, mods != 0 else { return [] }
        var flags: CGEventFlags = []
        if mods & 1 != 0 { flags.insert(.maskShift) }
        if mods & 2 != 0 { flags.insert(.maskControl) }
        if mods & 4 != 0 { flags.insert(.maskAlternate) }
        if mods & 8 != 0 { flags.insert(.maskCommand) }
        return flags
    }

    /// USB HID keyboard usage (page 0x07 — what UIKeyboardHIDUsage rawValues
    /// are) → Mac virtual key code. Both sides speak HID so the iPad ships no
    /// layout logic; text goes through postText instead of this table.
    private static let hidToKeyCode: [Int: CGKeyCode] = [
        // Letters (HID 4–29 = a–z)
        4: CGKeyCode(kVK_ANSI_A), 5: CGKeyCode(kVK_ANSI_B), 6: CGKeyCode(kVK_ANSI_C),
        7: CGKeyCode(kVK_ANSI_D), 8: CGKeyCode(kVK_ANSI_E), 9: CGKeyCode(kVK_ANSI_F),
        10: CGKeyCode(kVK_ANSI_G), 11: CGKeyCode(kVK_ANSI_H), 12: CGKeyCode(kVK_ANSI_I),
        13: CGKeyCode(kVK_ANSI_J), 14: CGKeyCode(kVK_ANSI_K), 15: CGKeyCode(kVK_ANSI_L),
        16: CGKeyCode(kVK_ANSI_M), 17: CGKeyCode(kVK_ANSI_N), 18: CGKeyCode(kVK_ANSI_O),
        19: CGKeyCode(kVK_ANSI_P), 20: CGKeyCode(kVK_ANSI_Q), 21: CGKeyCode(kVK_ANSI_R),
        22: CGKeyCode(kVK_ANSI_S), 23: CGKeyCode(kVK_ANSI_T), 24: CGKeyCode(kVK_ANSI_U),
        25: CGKeyCode(kVK_ANSI_V), 26: CGKeyCode(kVK_ANSI_W), 27: CGKeyCode(kVK_ANSI_X),
        28: CGKeyCode(kVK_ANSI_Y), 29: CGKeyCode(kVK_ANSI_Z),
        // Digits (HID 30–39 = 1–0)
        30: CGKeyCode(kVK_ANSI_1), 31: CGKeyCode(kVK_ANSI_2), 32: CGKeyCode(kVK_ANSI_3),
        33: CGKeyCode(kVK_ANSI_4), 34: CGKeyCode(kVK_ANSI_5), 35: CGKeyCode(kVK_ANSI_6),
        36: CGKeyCode(kVK_ANSI_7), 37: CGKeyCode(kVK_ANSI_8), 38: CGKeyCode(kVK_ANSI_9),
        39: CGKeyCode(kVK_ANSI_0),
        // Controls + symbols
        40: CGKeyCode(kVK_Return), 41: CGKeyCode(kVK_Escape), 42: CGKeyCode(kVK_Delete),
        43: CGKeyCode(kVK_Tab), 44: CGKeyCode(kVK_Space),
        45: CGKeyCode(kVK_ANSI_Minus), 46: CGKeyCode(kVK_ANSI_Equal),
        47: CGKeyCode(kVK_ANSI_LeftBracket), 48: CGKeyCode(kVK_ANSI_RightBracket),
        49: CGKeyCode(kVK_ANSI_Backslash), 51: CGKeyCode(kVK_ANSI_Semicolon),
        52: CGKeyCode(kVK_ANSI_Quote), 53: CGKeyCode(kVK_ANSI_Grave),
        54: CGKeyCode(kVK_ANSI_Comma), 55: CGKeyCode(kVK_ANSI_Period),
        56: CGKeyCode(kVK_ANSI_Slash), 57: CGKeyCode(kVK_CapsLock),
        // Function row (HID 58–69 = F1–F12)
        58: CGKeyCode(kVK_F1), 59: CGKeyCode(kVK_F2), 60: CGKeyCode(kVK_F3),
        61: CGKeyCode(kVK_F4), 62: CGKeyCode(kVK_F5), 63: CGKeyCode(kVK_F6),
        64: CGKeyCode(kVK_F7), 65: CGKeyCode(kVK_F8), 66: CGKeyCode(kVK_F9),
        67: CGKeyCode(kVK_F10), 68: CGKeyCode(kVK_F11), 69: CGKeyCode(kVK_F12),
        // Navigation
        74: CGKeyCode(kVK_Home), 75: CGKeyCode(kVK_PageUp),
        76: CGKeyCode(kVK_ForwardDelete), 77: CGKeyCode(kVK_End),
        78: CGKeyCode(kVK_PageDown),
        79: CGKeyCode(kVK_RightArrow), 80: CGKeyCode(kVK_LeftArrow),
        81: CGKeyCode(kVK_DownArrow), 82: CGKeyCode(kVK_UpArrow),
        // Modifiers as keys (HID 224–231) — sent when hardware modifiers are
        // pressed alone; harmless to forward.
        224: CGKeyCode(kVK_Control), 225: CGKeyCode(kVK_Shift),
        226: CGKeyCode(kVK_Option), 227: CGKeyCode(kVK_Command),
        228: CGKeyCode(kVK_RightControl), 229: CGKeyCode(kVK_RightShift),
        230: CGKeyCode(kVK_RightOption), 231: CGKeyCode(kVK_RightCommand),
    ]
}

