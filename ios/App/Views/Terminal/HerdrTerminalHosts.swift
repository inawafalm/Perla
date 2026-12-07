import PerlaKit
import SwiftTerm
import SwiftUI
import UIKit

/// Holds a terminal view. Scrolls sideways when a terminal being watched is wider than the
/// screen can draw readably.
final class HerdrTerminalCanvas: UIScrollView {
    var onResize: (() -> Void)?
    private var lastSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        showsVerticalScrollIndicator = false
        indicatorStyle = .white
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        // Two fingers are the terminal's, for the text size.
        panGestureRecognizer.maximumNumberOfTouches = 1
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Scrolling lays out too; only a new size matters.
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        onResize?()
    }
}

/// A terminal on screen, live and typeable.
struct HerdrTerminalHost: UIViewRepresentable {
    let surface: HerdrSurface
    @Environment(\.colorSchemeContrast) private var contrast

    final class Coordinator {
        var surface: HerdrSurface?
        var colored = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HerdrTerminalCanvas {
        let canvas = HerdrTerminalCanvas()
        canvas.backgroundColor = UIColor(HerdrColor.terminal)
        context.coordinator.surface = surface
        canvas.onResize = { [weak canvas, surface] in
            guard let canvas else { return }
            surface.show(in: canvas)
        }
        applyColors(context: context)
        return canvas
    }

    func updateUIView(_ canvas: HerdrTerminalCanvas, context: Context) {
        applyColors(context: context)
    }

    /// Herdr's terminal colors, whatever the phone's appearance. Setting them redraws, so only once.
    private func applyColors(context: Context) {
        guard !context.coordinator.colored else { return }
        context.coordinator.colored = true
        HerdrTerminalHost.color(surface.view, contrast: contrast)
    }

    /// Herdr's terminal palette on SwiftTerm's view.
    static func color(_ view: TerminalView, contrast: ColorSchemeContrast) {
        view.nativeForegroundColor = UIColor(HerdrColor.terminalText)
        view.nativeBackgroundColor = UIColor(HerdrColor.terminal)
        view.caretColor = UIColor(HerdrColor.foreground)
        view.minimumContrastRatio = contrast == .increased ? 7 : 4.5
    }

    static func dismantleUIView(_ canvas: HerdrTerminalCanvas, coordinator: Coordinator) {
        coordinator.surface?.hide(from: canvas)
    }
}

/// A small live copy of a terminal: watches only.
struct HerdrMirrorHost: UIViewRepresentable {
    let mirror: HerdrMirror

    final class Coordinator {
        var mirror: HerdrMirror?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HerdrTerminalCanvas {
        let canvas = HerdrTerminalCanvas()
        canvas.backgroundColor = UIColor(HerdrColor.terminal)
        canvas.isScrollEnabled = false
        canvas.isUserInteractionEnabled = false
        context.coordinator.mirror = mirror
        canvas.onResize = { [weak canvas, mirror] in
            guard let canvas else { return }
            mirror.show(in: canvas)
        }
        HerdrTerminalHost.color(mirror.view, contrast: .standard)
        return canvas
    }

    func updateUIView(_ canvas: HerdrTerminalCanvas, context: Context) {}

    static func dismantleUIView(_ canvas: HerdrTerminalCanvas, coordinator: Coordinator) {
        coordinator.mirror?.hide(from: canvas)
    }
}
