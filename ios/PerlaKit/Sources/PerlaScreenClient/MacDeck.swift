#if os(iOS)
import SwiftUI
import UIKit

/// The lower half of a laptop-folded iPhone Duo (or of the screen, by
/// choice): a trackpad, Touch-Bar style shortcuts for the Mac's frontmost
/// app, and the modifier/arrow key row. The Mac's screen sits above it.
struct MacDeck: View {
    let controller: ScreenStreamController
    @Binding var keyboardVisible: Bool

    var body: some View {
        VStack(spacing: 0) {
            ShortcutStrip(controller: controller, keyboardVisible: $keyboardVisible)
            TrackpadSurface(controller: controller)
                .overlay(alignment: .bottom) {
                    Text("Drag to move · tap to click · hold, then drag · two fingers to scroll or right-click")
                        .font(.caption2)
                        .foregroundStyle(PerlaTheme.textTertiary)
                        .padding(.bottom, 8)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            ScreenKeyBar(controller: controller)
        }
        .background(Color(white: 0.08))
    }
}

// MARK: - Touch Bar

/// Shortcuts for whichever app is in front on the Mac, then the everyday ones.
private struct ShortcutStrip: View {
    let controller: ScreenStreamController
    @Binding var keyboardVisible: Bool

    private var app: String? { controller.hostStats?.frontApp }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    keyboardVisible.toggle()
                } label: {
                    Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
                        .chip(highlighted: keyboardVisible)
                }
                .accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")

                if let name = controller.hostStats?.frontAppName {
                    Text(name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PerlaTheme.textTertiary)
                        .padding(.leading, 4)
                }
                ForEach(DeckShortcut.forApp(app) + DeckShortcut.everyday) { shortcut in
                    Button {
                        controller.sendShortcut(hid: shortcut.hid, mods: shortcut.mods)
                    } label: {
                        Label {
                            Text(shortcut.title)
                        } icon: {
                            Image(systemName: shortcut.icon)
                        }
                        .labelStyle(.titleAndIcon)
                        .chip(highlighted: false)
                    }
                    .accessibilityHint(shortcut.keys)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    func chip(highlighted: Bool) -> some View {
        font(.subheadline.weight(.medium))
            .foregroundStyle(highlighted ? Color.black : PerlaTheme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(highlighted ? PerlaTheme.accent : Color.white.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct DeckShortcut: Identifiable {
    let title: String
    let icon: String
    /// UIKeyboardHIDUsage.
    let hid: Int
    /// 1 shift, 2 control, 4 option, 8 command.
    let mods: Int
    var id: String { "\(title)-\(hid)-\(mods)" }

    /// "⇧⌘K" for VoiceOver.
    var keys: String {
        (mods & 2 != 0 ? "⌃" : "") + (mods & 4 != 0 ? "⌥" : "") + (mods & 1 != 0 ? "⇧" : "") + (mods & 8 != 0 ? "⌘" : "")
    }

    private static let cmd = 8, shift = 1, ctrl = 2, opt = 4

    static let everyday: [DeckShortcut] = [
        .init(title: "Spotlight", icon: "magnifyingglass", hid: 44, mods: cmd),
        .init(title: "Switch App", icon: "rectangle.on.rectangle", hid: 43, mods: cmd),
        .init(title: "Mission Control", icon: "rectangle.3.group", hid: 82, mods: ctrl),
        .init(title: "Copy", icon: "doc.on.doc", hid: 6, mods: cmd),
        .init(title: "Paste", icon: "doc.on.clipboard", hid: 25, mods: cmd),
        .init(title: "Undo", icon: "arrow.uturn.backward", hid: 29, mods: cmd),
        .init(title: "Save", icon: "square.and.arrow.down", hid: 22, mods: cmd),
        .init(title: "Close", icon: "xmark.square", hid: 26, mods: cmd),
    ]

    static func forApp(_ bundleID: String?) -> [DeckShortcut] {
        switch bundleID {
        case "com.apple.dt.Xcode":
            [.init(title: "Run", icon: "play.fill", hid: 21, mods: cmd),
             .init(title: "Stop", icon: "stop.fill", hid: 55, mods: cmd),
             .init(title: "Build", icon: "hammer.fill", hid: 5, mods: cmd),
             .init(title: "Test", icon: "checkmark.diamond", hid: 24, mods: cmd),
             .init(title: "Clean", icon: "trash", hid: 14, mods: cmd | shift),
             .init(title: "Open Quickly", icon: "magnifyingglass.circle", hid: 18, mods: cmd | shift)]
        case "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
             "net.kovidgoyal.kitty", "com.github.wez.wezterm":
            [.init(title: "Interrupt", icon: "stop.circle", hid: 6, mods: ctrl),
             .init(title: "Clear", icon: "eraser", hid: 14, mods: cmd),
             .init(title: "New Tab", icon: "plus.square", hid: 23, mods: cmd),
             .init(title: "Previous", icon: "arrow.up", hid: 82, mods: 0),
             .init(title: "End of Input", icon: "eject", hid: 7, mods: ctrl)]
        case "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox",
             "com.brave.Browser", "com.microsoft.edgemac":
            [.init(title: "Back", icon: "chevron.left", hid: 47, mods: cmd),
             .init(title: "Forward", icon: "chevron.right", hid: 48, mods: cmd),
             .init(title: "Reload", icon: "arrow.clockwise", hid: 21, mods: cmd),
             .init(title: "Address", icon: "link", hid: 15, mods: cmd),
             .init(title: "New Tab", icon: "plus.square", hid: 23, mods: cmd),
             .init(title: "Dev Tools", icon: "hammer", hid: 12, mods: cmd | opt)]
        case "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed":
            [.init(title: "Commands", icon: "command", hid: 19, mods: cmd | shift),
             .init(title: "Open File", icon: "doc.text.magnifyingglass", hid: 19, mods: cmd),
             .init(title: "Terminal", icon: "terminal", hid: 53, mods: ctrl),
             .init(title: "Find in Files", icon: "text.magnifyingglass", hid: 9, mods: cmd | shift),
             .init(title: "Sidebar", icon: "sidebar.left", hid: 5, mods: cmd)]
        case "com.apple.finder":
            [.init(title: "New Window", icon: "macwindow.badge.plus", hid: 17, mods: cmd),
             .init(title: "Go to Folder", icon: "folder", hid: 10, mods: cmd | shift),
             .init(title: "Quick Look", icon: "eye", hid: 44, mods: 0),
             .init(title: "Trash", icon: "trash", hid: 42, mods: cmd)]
        default:
            []
        }
    }
}

// MARK: - Trackpad

/// A laptop trackpad for the Mac: one finger moves the pointer, tap clicks,
/// double tap double-clicks, hold then drag drags, two fingers scroll, and a
/// two-finger tap right-clicks.
private struct TrackpadSurface: UIViewRepresentable {
    let controller: ScreenStreamController

    func makeUIView(context: Context) -> TrackpadView {
        let view = TrackpadView()
        view.controller = controller
        return view
    }

    func updateUIView(_ view: TrackpadView, context: Context) {
        view.controller = controller
    }
}

private final class TrackpadView: UIView, UIGestureRecognizerDelegate {
    weak var controller: ScreenStreamController?
    private var dragging = false
    private var scrollRemainder = CGSize.zero
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 1, alpha: 0.06)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "Trackpad"
        accessibilityTraits = .allowsDirectInteraction

        let move = UIPanGestureRecognizer(target: self, action: #selector(handleMove(_:)))
        move.maximumNumberOfTouches = 1
        move.delegate = self
        addGestureRecognizer(move)

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.35
        hold.delegate = self
        addGestureRecognizer(hold)

        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        scroll.delegate = self
        addGestureRecognizer(scroll)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)

        let rightClick = UITapGestureRecognizer(target: self, action: #selector(handleRightClick))
        rightClick.numberOfTouchesRequired = 2
        addGestureRecognizer(rightClick)
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Moving and holding share one finger: the hold turns movement into a drag.
        // Two fingers start as a scroll and become a zoom once they spread.
        gestureRecognizer is UILongPressGestureRecognizer || other is UILongPressGestureRecognizer
            || gestureRecognizer is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer
    }

    /// Faster finger, farther pointer; a full swipe across the pad covers
    /// about the whole screen at medium speed.
    private func move(by delta: CGPoint) {
        let speed = hypot(delta.x, delta.y)
        let gain = speed > 14 ? 2.4 : speed > 5 ? 1.6 : 1.0
        let base = max(bounds.width, 1)
        controller?.moveCursor(dx: delta.x * gain / base, dy: delta.y * gain / (base * 0.62))
    }

    @objc private func handleMove(_ gesture: UIPanGestureRecognizer) {
        guard !dragging, gesture.state == .changed else { return }
        let delta = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        move(by: delta)
    }

    private var holdLast = CGPoint.zero

    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            dragging = true
            holdLast = point
            haptic.impactOccurred()
            controller?.pointerDown()
        case .changed:
            move(by: CGPoint(x: point.x - holdLast.x, y: point.y - holdLast.y))
            holdLast = point
        case .ended, .cancelled, .failed:
            if dragging { controller?.pointerUp() }
            dragging = false
        default:
            break
        }
    }

    /// Set while two fingers zoom, so the same fingers don't also scroll.
    private var zooming = false

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .changed:
            // A scroll also changes the distance a little; zoom on a clear spread.
            if !zooming, abs(gesture.scale - 1) < 0.08 { return }
            zooming = true
            controller?.zoom(by: gesture.scale)
            gesture.scale = 1
        case .ended, .cancelled, .failed:
            if zooming { controller?.zoom(by: 1, ended: true) }
            zooming = false
        default:
            break
        }
    }

    @objc private func handleScroll(_ gesture: UIPanGestureRecognizer) {
        guard !zooming else { return }
        guard gesture.state == .changed else {
            scrollRemainder = .zero
            return
        }
        let t = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        scrollRemainder.width += t.x * 1.5
        scrollRemainder.height += t.y * 1.5
        let whole = CGSize(width: scrollRemainder.width.rounded(.towardZero), height: scrollRemainder.height.rounded(.towardZero))
        guard whole.width != 0 || whole.height != 0 else { return }
        scrollRemainder.width -= whole.width
        scrollRemainder.height -= whole.height
        controller?.sendScroll(whole)
    }

    @objc private func handleTap() { controller?.click() }
    @objc private func handleDoubleTap() {
        controller?.click()
        controller?.click(clicks: 2)
    }
    @objc private func handleRightClick() { controller?.click(button: 1) }
}
#endif
