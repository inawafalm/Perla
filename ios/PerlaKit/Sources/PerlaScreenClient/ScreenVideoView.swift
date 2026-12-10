#if os(iOS)
import SwiftUI
import AVFoundation
import UIKit
import GameController

/// Hosts the AVSampleBufferDisplayLayer plus ALL input capture: aspect-fit
/// letterbox, pinch zoom / two-finger viewport pan, tap/long-press/drag
/// pointer mapping, trackpad hover + indirect clicks, and keyboard (soft via
/// UIKeyInput, hardware via pressesBegan HID passthrough).
struct ScreenVideoView: UIViewRepresentable {
    let controller: ScreenStreamController
    let videoSize: CGSize
    @Binding var keyboardVisible: Bool
    @Binding var fillScreen: Bool
    var trackpadMode = false
    /// The Mac Deck's pointer, drawn over the stream while the Deck is out.
    var deckCursor: CGPoint?

    final class Coordinator {
        /// Last binding value we ACTED on. The binding only expresses user
        /// intent (toggle button); acting on every binding≠responder mismatch
        /// resigned the hardware-keyboard auto-focus before the async binding
        /// correction landed.
        var lastKeyboardVisible: Bool?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ScreenRenderUIView {
        let view = ScreenRenderUIView()
        context.coordinator.lastKeyboardVisible = keyboardVisible
        // sampleBufferRenderer is the canonical enqueue target on iOS 17+;
        // hand it over once — the layer owns it for its lifetime.
        controller.attachRenderer(view.displayLayer.sampleBufferRenderer)
        view.onScroll = { [weak controller] delta in
            controller?.sendScroll(delta)
        }
        view.onInput = { [weak controller] event in
            controller?.sendMerged(event)
        }
        view.onKeyboardDismissed = {
            DispatchQueue.main.async { keyboardVisible = false }
        }
        view.onKeyboardShown = {
            // Keeps the binding truthful when a hardware keyboard auto-focuses
            // the view (async: may fire inside a SwiftUI update pass).
            DispatchQueue.main.async { keyboardVisible = true }
        }
        view.onFillModeEnded = {
            DispatchQueue.main.async { fillScreen = false }
        }
        controller.onZoom = { [weak view] scale, ended in
            view?.zoomAtCursor(by: scale, ended: ended)
        }
        return view
    }

    func updateUIView(_ view: ScreenRenderUIView, context: Context) {
        view.remoteSize = videoSize
        view.inputEnabled = !controller.inputUnavailable && controller.state == .streaming
        view.setFillMode(fillScreen)
        view.trackpadMode = trackpadMode
        view.deckCursor = deckCursor
        // Act only when the BINDING changed (user toggled) — never on a
        // binding/responder mismatch, which races the auto-focus.
        if context.coordinator.lastKeyboardVisible != keyboardVisible {
            context.coordinator.lastKeyboardVisible = keyboardVisible
            if keyboardVisible {
                view.focusKeyboard()
            } else if view.isFirstResponder {
                view.resignFirstResponder()
            }
        }
    }
}

final class ScreenRenderUIView: UIView, UIKeyInput {
    let displayLayer = AVSampleBufferDisplayLayer()
    /// Zoom/pan transform target; the display layer lives inside it.
    private let contentView = UIView()
    /// All gesture→coordinate math lives in the pure viewport model.
    private(set) var viewport = ScreenViewport()

    /// Remote scroll deltas in remote points (already zoom-compensated).
    var onScroll: ((CGSize) -> Void)?
    /// User pinched out of fill mode — the viewer syncs its toggle state.
    var onFillModeEnded: (() -> Void)?

    /// Aspect-fill ("video-game fullscreen"): zoom so the letterbox
    /// disappears; edges crop, two-finger pan reaches them. Pinching exits.
    private(set) var fillMode = false

    func setFillMode(_ on: Bool) {
        guard fillMode != on else { return }
        fillMode = on
        if on {
            viewport.setZoom(viewport.fillZoom, anchor: CGPoint(x: bounds.midX, y: bounds.midY))
        } else {
            viewport.reset()
        }
        applyViewportTransform()
    }
    /// Pointer/keyboard events WITHOUT modifier merging — the controller
    /// merges the key-bar's armed/locked modifiers on top.
    var onInput: ((PerlaLink.ScreenInputEvent) -> Void)?
    var onKeyboardDismissed: (() -> Void)?
    var onKeyboardShown: (() -> Void)?
    /// false = view-only (no Accessibility on the Mac): capture nothing.
    var inputEnabled = false {
        didSet {
            // A Magic Keyboard user never taps the soft-keyboard button, so
            // keys would have no first responder to reach — grab focus as
            // soon as input goes live. iPadOS suppresses the on-screen
            // keyboard while hardware is attached, so touch users see nothing.
            if inputEnabled, !oldValue { autoFocusForHardwareKeyboard() }
            // Nothing may reach a torn-down stream: a parked move would fire
            // into a dead connection and keep the display link spinning.
            if !inputEnabled, oldValue { discardPendingMove() }
        }
    }

    /// Remote display pixels — drives the letterboxed fit.
    var remoteSize: CGSize = .zero {
        didSet {
            guard remoteSize != oldValue else { return }
            viewport.setRemoteSize(remoteSize)
            setNeedsLayout()
        }
    }

    // Viewport gestures
    private var scrollRemainder = CGSize.zero


    // Pointer tracking
    private var trackedTouch: UITouch?
    private var trackedIsPointer = false
    private var pointerButton = 0
    private var touchStartPoint = CGPoint.zero
    private var dragging = false
    private var longPressArmed = false
    private var longPressWork: DispatchWorkItem?
    private var lastTapTime: TimeInterval = 0
    private var lastTapPoint = CGPoint.zero
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    // Pointer-move coalescing (see queueMove).
    private var pendingMove: CGPoint?
    private var lastMoveSent: TimeInterval = 0
    private var moveLink: CADisplayLink?

    // Hardware keys forwarded via pressesBegan (so keyUp stays symmetric).
    private var forwardedHIDKeys = Set<Int>()

    private static let tapSlop: CGFloat = 8
    private static let longPressSeconds: TimeInterval = 0.45
    private static let doubleTapSeconds: TimeInterval = 0.3

    /// One pointer move per display refresh at most: a hover or drag callback
    /// can fire far above the refresh rate, and every extra move is a small
    /// JSON frame sharing the video socket's uplink with the input stream that
    /// actually matters.
    private var moveInterval: TimeInterval {
        1.0 / TimeInterval(max(window?.screen.maximumFramesPerSecond ?? 60, 60))
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true
        // No shortcut strip under the stream when a keyboard is attached: every key goes to the Mac.
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []

        // anchorPoint .zero keeps translate∘scale affine-simple: with it,
        // position == frame.origin == .zero and the transform matches
        // ScreenViewport.contentTransform exactly.
        contentView.layer.anchorPoint = .zero
        contentView.isUserInteractionEnabled = false
        addSubview(contentView)

        // .resize, not .resizeAspect: WE own the fit via frame so the same
        // rect drives both rendering and the input coordinate math.
        displayLayer.videoGravity = .resize
        contentView.layer.addSublayer(displayLayer)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)

        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        // Trackpad/mouse scroll on iPadOS arrives as a 0-touch pan — same
        // trick as the terminal's TUI scroll path.
        twoFingerPan.allowedScrollTypesMask = .all
        addGestureRecognizer(twoFingerPan)

        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        addGestureRecognizer(twoFingerTap)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)

        // The NATIVE iPadOS pointer is the cursor: system-drawn, always
        // correct, zero latency. The Mac's own cursor is omitted from the
        // stream instead (hideCursor — honored only when input works).
        hardwareKeyboardObserver = NotificationCenter.default.addObserver(
            forName: .GCKeyboardDidConnect, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.autoFocusForHardwareKeyboard()
            }
        }

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.discardPendingMove()
            }
        }
    }

    deinit {
        if let hardwareKeyboardObserver {
            NotificationCenter.default.removeObserver(hardwareKeyboardObserver)
        }
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
    }

    private nonisolated(unsafe) var hardwareKeyboardObserver: NSObjectProtocol?
    private nonisolated(unsafe) var backgroundObserver: NSObjectProtocol?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { discardPendingMove() }
        autoFocusForHardwareKeyboard()
    }

    /// Once per view lifetime: stream restarts (quality changes) re-toggle
    /// inputEnabled, and re-firing this on each one popped the keyboard/key
    /// bar over and over.
    private var didAutoFocus = false

    private func autoFocusForHardwareKeyboard() {
        guard inputEnabled, window != nil, !isFirstResponder, !didAutoFocus,
              GCKeyboard.coalesced != nil
        else { return }
        didAutoFocus = true
        focusKeyboard()
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { onKeyboardShown?() }
        return result
    }


    required init?(coder: NSCoder) { fatalError("unused") }

    // MARK: - Trackpad mode

    /// Drag anywhere to move a pointer, tap to click at it, hold then drag to
    /// drag, two-finger tap to right-click: like a laptop trackpad. Precise for
    /// small targets that a fingertip covers.
    var trackpadMode = false {
        didSet {
            guard trackpadMode != oldValue else { return }
            cursorView.isHidden = !showsCursor
            positionCursor()
        }
    }

    /// Set by the Mac Deck's trackpad; wins over the on-screen trackpad.
    var deckCursor: CGPoint? {
        didSet {
            guard deckCursor != oldValue else { return }
            cursorView.isHidden = !showsCursor
            positionCursor()
            keepCursorInView()
        }
    }

    private var showsCursor: Bool { trackpadMode || deckCursor != nil }

    /// Pointer position, normalized to the remote screen.
    private var cursor = CGPoint(x: 0.5, y: 0.5)
    private var trackpadLast = CGPoint.zero
    private lazy var cursorView: UIImageView = {
        let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let view = UIImageView(image: UIImage(systemName: "cursorarrow", withConfiguration: config))
        view.tintColor = .white
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.9
        view.layer.shadowRadius = 2
        view.layer.shadowOffset = .zero
        view.isUserInteractionEnabled = false
        view.isHidden = true
        addSubview(view)
        return view
    }()

    /// Where the pointer is on this view, zoom and pan applied.
    private var cursorPoint: CGPoint {
        let fitted = viewport.fittedRect
        let cursor = deckCursor ?? self.cursor
        return CGPoint(x: fitted.minX + cursor.x * fitted.width, y: fitted.minY + cursor.y * fitted.height)
            .applying(viewport.contentTransform)
    }

    private func positionCursor() {
        guard showsCursor else { return }
        let point = cursorPoint
        // The arrow's tip sits at the top-left of the symbol.
        cursorView.sizeToFit()
        cursorView.frame.origin = CGPoint(x: point.x - 3.5, y: point.y - 2)
        bringSubviewToFront(cursorView)
    }

    private func trackpadBegan(_ touch: UITouch, touches: Set<UITouch>, event: UIEvent?) {
        guard inputEnabled, trackedTouch == nil, touches.count == 1, allTouchCount(event) == 1 else {
            cancelPointerTracking()
            return
        }
        trackedTouch = touch
        trackedIsPointer = false
        touchStartPoint = touch.location(in: self)
        trackpadLast = touchStartPoint
        dragging = false
        longPressArmed = false
        haptic.prepare()
        // Hold still, then move: drag with the button down.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.trackedTouch != nil, !self.dragging else { return }
            self.longPressArmed = true
            self.haptic.impactOccurred()
            self.emitInput(self.pointerEvent(kind: "down", at: self.cursor, clicks: 1))
        }
        longPressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPressSeconds, execute: work)
    }

    private func trackpadMoved(to point: CGPoint) {
        let fitted = viewport.fittedRect
        guard fitted.width > 0, fitted.height > 0 else { return }
        if !dragging, hypot(point.x - touchStartPoint.x, point.y - touchStartPoint.y) > Self.tapSlop {
            dragging = true
            if !longPressArmed { longPressWork?.cancel() }
        }
        guard dragging else { return }
        let dx = point.x - trackpadLast.x, dy = point.y - trackpadLast.y
        trackpadLast = point
        // Faster finger, farther pointer, like macOS acceleration.
        let speed = hypot(dx, dy)
        let gain = (speed > 12 ? 2.2 : speed > 4 ? 1.5 : 1.0) / viewport.zoom
        cursor.x = min(max(cursor.x + dx * gain / fitted.width, 0), 1)
        cursor.y = min(max(cursor.y + dy * gain / fitted.height, 0), 1)
        positionCursor()
        keepCursorInView()
        queueMove(cursor)
    }

    private func trackpadEnded(at point: CGPoint) {
        if longPressArmed {
            emitInput(pointerEvent(kind: "up", at: cursor, clicks: 1))
            return
        }
        guard !dragging else { return }
        let now = CACurrentMediaTime()
        let isDouble = now - lastTapTime < Self.doubleTapSeconds
        lastTapTime = now
        emitInput(pointerEvent(kind: "click", at: cursor, clicks: isDouble ? 2 : 1))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        defer { positionCursor() }
        guard bounds.width > 0, bounds.height > 0 else { return }
        viewport.resize(to: bounds.size)
        if fillMode {
            // Fill factor changes with the view's aspect — recompute on
            // every resize (rotation, Stage Manager).
            viewport.setZoom(viewport.fillZoom, anchor: CGPoint(x: bounds.midX, y: bounds.midY))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentView.layer.position = .zero
        contentView.layer.bounds = CGRect(origin: .zero, size: bounds.size)
        displayLayer.frame = viewport.fittedRect
        contentView.layer.setAffineTransform(viewport.contentTransform)
        CATransaction.commit()
    }

    private func applyViewportTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentView.layer.setAffineTransform(viewport.contentTransform)
        CATransaction.commit()
        positionCursor()
    }

    /// Zoomed in, the view pans along when the pointer nears an edge, so
    /// moving it reaches the whole screen.
    private func keepCursorInView() {
        guard showsCursor, viewport.zoom > 1 else { return }
        let point = cursorPoint
        let margin: CGFloat = 40
        func push(_ value: CGFloat, _ span: CGFloat) -> CGFloat {
            value < margin ? margin - value : value > span - margin ? span - margin - value : 0
        }
        let delta = CGPoint(x: push(point.x, bounds.width), y: push(point.y, bounds.height))
        guard delta != .zero else { return }
        viewport.panBy(delta)
        applyViewportTransform()
    }

    /// Pinch on the Deck trackpad: zoom about the pointer.
    func zoomAtCursor(by scale: CGFloat, ended: Bool) {
        if fillMode {
            fillMode = false
            onFillModeEnded?()
        }
        if ended {
            if viewport.zoom < 1.05 {
                viewport.reset()
                applyViewportTransform()
            }
            return
        }
        viewport.setZoom(viewport.zoom * scale, anchor: cursorPoint)
        applyViewportTransform()
    }

    // MARK: - Viewport gestures

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            cancelPointerTracking()
            // Pinching takes manual control — leave fill mode, keep the
            // current zoom as the starting point.
            if fillMode {
                fillMode = false
                onFillModeEnded?()
            }
        case .changed:
            viewport.setZoom(viewport.zoom * gesture.scale, anchor: gesture.location(in: self))
            gesture.scale = 1
            applyViewportTransform()
        case .ended, .cancelled:
            // Snap back to exactly 1 near the bottom so pan re-centers.
            if viewport.zoom < 1.05 {
                viewport.reset()
                applyViewportTransform()
            }
        default:
            break
        }
    }

    @objc private func handleTwoFingerPan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { cancelPointerTracking() }
        guard gesture.state == .changed else {
            if gesture.state == .ended || gesture.state == .cancelled {
                scrollRemainder = .zero
            }
            return
        }
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)

        // Trackpad scroll reports 0 touches → ALWAYS remote scroll (even
        // zoomed — viewport panning is a touch gesture). Two real fingers:
        // zoomed = local viewport pan, unzoomed = remote scroll.
        let isTrackpadScroll = gesture.numberOfTouches == 0
        if !isTrackpadScroll, viewport.zoom > 1 {
            viewport.panBy(CGPoint(x: translation.x, y: translation.y))
            applyViewportTransform()
            return
        }

        // Fractional-remainder accumulation (the terminal's pan idiom) so
        // slow scrolls don't round to zero.
        let delta = viewport.remoteScrollDelta(forViewDelta: CGSize(width: translation.x, height: translation.y))
        scrollRemainder.width += delta.width
        scrollRemainder.height += delta.height
        let whole = CGSize(
            width: scrollRemainder.width.rounded(.towardZero),
            height: scrollRemainder.height.rounded(.towardZero)
        )
        guard abs(whole.width) >= 1 || abs(whole.height) >= 1 else { return }
        scrollRemainder.width -= whole.width
        scrollRemainder.height -= whole.height
        // A scroll carries no coordinates — the Mac applies it wherever the
        // cursor currently is, so the pending move has to land first.
        flushPendingMove()
        onScroll?(whole)
    }

    /// Two-finger tap = right click (trackpad convention — faster than
    /// long-press when both hands are on the glass).
    @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        guard inputEnabled,
              let n = trackpadMode ? cursor : viewport.normalizedPoint(for: gesture.location(in: self))
        else { return }
        emitInput(pointerEvent(kind: "click", at: n, button: 1, clicks: 1))
    }

    /// Real hover for trackpad/mouse users — the Mac shows tooltips, dock
    /// magnification, etc. The iPadOS system pointer is the visible cursor.
    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard inputEnabled, gesture.state == .changed,
              let n = viewport.normalizedPoint(for: gesture.location(in: self))
        else { return }
        queueMove(n)
    }

    // MARK: - Pointer (touch + indirect)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if trackpadMode, let touch = touches.first, touch.type != .indirectPointer {
            trackpadBegan(touch, touches: touches, event: event)
            return
        }
        guard inputEnabled, trackedTouch == nil, touches.count == 1,
              let touch = touches.first
        else {
            cancelPointerTracking()
            return
        }
        // A second finger landing means a viewport gesture — stop tracking.
        if self.allTouchCount(event) > 1 {
            cancelPointerTracking()
            return
        }

        trackedTouch = touch
        touchStartPoint = touch.location(in: self)
        dragging = false
        longPressArmed = false

        if touch.type == .indirectPointer {
            // Trackpad/mouse: a real button press — down NOW, true relative
            // behavior comes free from the pointer itself.
            trackedIsPointer = true
            pointerButton = (event?.buttonMask.contains(.secondary) ?? false) ? 1 : 0
            if let n = viewport.normalizedPoint(for: touchStartPoint) {
                emitInput(pointerEvent(kind: "down", at: n, button: pointerButton, clicks: 1))
            }
        } else {
            // Finger: defer — tap vs drag vs long-press resolves later.
            trackedIsPointer = false
            haptic.prepare()
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.dragging, self.trackedTouch != nil else { return }
                self.longPressArmed = true
                self.haptic.impactOccurred()
            }
            longPressWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPressSeconds, execute: work)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard inputEnabled, let touch = trackedTouch, touches.contains(touch) else { return }
        let point = touch.location(in: self)
        if trackpadMode, !trackedIsPointer {
            trackpadMoved(to: point)
            return
        }

        if trackedIsPointer {
            sendCoalescedMove(at: point)
            return
        }

        let distance = hypot(point.x - touchStartPoint.x, point.y - touchStartPoint.y)
        if !dragging, distance > Self.tapSlop {
            dragging = true
            longPressWork?.cancel()
            longPressArmed = false
            // Drag anchors at the ORIGINAL touch point — the thing being
            // dragged is what the finger first landed on.
            emitInput(pointerEvent(kind: "down", at: viewport.clampedNormalizedPoint(for: touchStartPoint), clicks: 1))
        }
        if dragging {
            sendCoalescedMove(at: point)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        longPressWork?.cancel()
        let point = touch.location(in: self)
        defer { resetPointerState() }
        guard inputEnabled else { return }
        if trackpadMode, !trackedIsPointer {
            trackpadEnded(at: point)
            return
        }

        if trackedIsPointer {
            emitInput(pointerEvent(kind: "up", at: viewport.clampedNormalizedPoint(for: point), button: pointerButton, clicks: 1))
            return
        }
        if dragging {
            emitInput(pointerEvent(kind: "up", at: viewport.clampedNormalizedPoint(for: point), clicks: 1))
            return
        }
        if longPressArmed {
            // Stationary long-press released without moving = right click.
            if let n = viewport.normalizedPoint(for: point) {
                emitInput(pointerEvent(kind: "click", at: n, button: 1, clicks: 1))
            }
            return
        }
        // Tap. Letterbox taps are rejected (nil), matching the plan.
        guard let n = viewport.normalizedPoint(for: point) else { return }
        let now = CACurrentMediaTime()
        let isDouble = now - lastTapTime < Self.doubleTapSeconds
            && hypot(point.x - lastTapPoint.x, point.y - lastTapPoint.y) < 20
        lastTapTime = now
        lastTapPoint = point
        // macOS double-click = click(1) then click(2) — the first tap's
        // click(1) is already on the wire, exactly as a real mouse does it.
        emitInput(pointerEvent(kind: "click", at: n, clicks: isDouble ? 2 : 1))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        cancelPointerTracking()
    }

    // MARK: - Pointer-move coalescing

    /// Latest-wins: an intermediate position is worthless the moment a newer
    /// one exists. A move goes out immediately when the last one is already a
    /// refresh old (the common, latency-critical case); otherwise it parks in
    /// `pendingMove` and the display link delivers it on the next tick. The
    /// link exists ONLY while a move is parked — the tick that finds the slot
    /// empty invalidates it — so this is a while-moving display link, never a
    /// standing timer.
    private func queueMove(_ n: CGPoint) {
        pendingMove = n
        if CACurrentMediaTime() - lastMoveSent >= moveInterval { flushPendingMove() }
        if pendingMove != nil { startMoveLink() }
    }

    /// The trailing flush. Without it the coalescer can swallow the LAST move
    /// of a gesture and leave the Mac cursor short of where the finger
    /// stopped — and `scroll` carries no coordinates, so it would then land on
    /// whatever is under the stale position.
    private func flushPendingMove() {
        guard let n = pendingMove else { return }
        pendingMove = nil
        lastMoveSent = CACurrentMediaTime()
        onInput?(pointerEvent(kind: "move", at: n))
    }

    private func startMoveLink() {
        guard moveLink == nil, window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(moveTick))
        // ProMotion opts out of high-rate ticks unless asked; a pointer being
        // dragged is exactly what the fast cadence is for.
        let hz = Float(max(window?.screen.maximumFramesPerSecond ?? 60, 60))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: hz, preferred: hz)
        link.add(to: .main, forMode: .common)
        moveLink = link
    }

    @objc private func moveTick() {
        guard pendingMove != nil else {
            stopMoveLink()
            return
        }
        flushPendingMove()
    }

    /// CADisplayLink retains its target, so the link MUST be torn down on
    /// window loss and backgrounding — otherwise it keeps this view (and the
    /// whole render tree behind it) alive after the viewer is gone.
    private func stopMoveLink() {
        moveLink?.invalidate()
        moveLink = nil
    }

    private func discardPendingMove() {
        pendingMove = nil
        stopMoveLink()
    }

    /// Every non-move event flushes first: click/down/up/scroll/key must never
    /// overtake the moves that positioned the cursor for them.
    private func emitInput(_ event: PerlaLink.ScreenInputEvent) {
        flushPendingMove()
        onInput?(event)
    }

    private func sendCoalescedMove(at point: CGPoint) {
        queueMove(viewport.clampedNormalizedPoint(for: point))
    }

    private func cancelPointerTracking() {
        longPressWork?.cancel()
        if trackpadMode, longPressArmed, trackedTouch != nil {
            emitInput(pointerEvent(kind: "up", at: cursor, clicks: 1))
            resetPointerState()
            return
        }
        if !trackpadMode && dragging || (trackedIsPointer && trackedTouch != nil) {
            // Never leave a phantom button held down on the Mac.
            emitInput(pointerEvent(kind: "up", at: viewport.clampedNormalizedPoint(for: touchStartPoint),
                                   button: trackedIsPointer ? pointerButton : 0, clicks: 1))
        }
        resetPointerState()
    }

    private func resetPointerState() {
        trackedTouch = nil
        trackedIsPointer = false
        pointerButton = 0
        dragging = false
        longPressArmed = false
        longPressWork = nil
    }

    private func allTouchCount(_ event: UIEvent?) -> Int {
        event?.allTouches?.count ?? 1
    }

    private func pointerEvent(kind: String, at n: CGPoint, button: Int = 0, clicks: Int? = nil) -> PerlaLink.ScreenInputEvent {
        PerlaLink.ScreenInputEvent(
            kind: kind,
            x: Double(n.x), y: Double(n.y),
            dx: nil, dy: nil,
            button: button, clicks: clicks,
            mods: nil, key: nil, text: nil
        )
    }

    // MARK: - Keyboard

    override var canBecomeFirstResponder: Bool { inputEnabled }

    /// The iPad quirk from the terminal: one becomeFirstResponder often isn't
    /// enough — retry once after 0.2 s.
    func focusKeyboard() {
        becomeFirstResponder()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.isFirstResponder else { return }
            self.becomeFirstResponder()
        }
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { onKeyboardDismissed?() }
        return result
    }

    // UIKeyInput — the soft keyboard path (and hardware character keys,
    // which arrive here IME-correct instead of via pressesBegan).
    var hasText: Bool { true }
    // The Mac does its own correcting: no suggestions, capitals or smart quotes here.
    var autocorrectionType: UITextAutocorrectionType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no

    func insertText(_ text: String) {
        guard inputEnabled else { return }
        switch text {
        case "\n", "\r":
            sendKeyTap(hid: 40)  // HID Return
        case "\t":
            sendKeyTap(hid: 43)  // HID Tab
        default:
            emitInput(PerlaLink.ScreenInputEvent(
                kind: "text", x: nil, y: nil, dx: nil, dy: nil,
                button: nil, clicks: nil, mods: nil, key: nil, text: text
            ))
        }
    }

    func deleteBackward() {
        guard inputEnabled else { return }
        sendKeyTap(hid: 42)  // HID Backspace
    }

    private func sendKeyTap(hid: Int) {
        emitInput(keyEvent(kind: "keyDown", hid: hid, mods: 0))
        emitInput(keyEvent(kind: "keyUp", hid: hid, mods: 0))
    }

    // Hardware keyboard. Character keys WITHOUT cmd/ctrl go through
    // insertText (IME-correct, no double-typing); everything else — arrows,
    // esc, F-row, nav, and any key with ⌘/⌃ held (shortcuts never reach
    // insertText) — is forwarded as HID keyDown/keyUp.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        if inputEnabled {
            for press in presses {
                guard let key = press.key, shouldForward(key) else { continue }
                let hid = key.keyCode.rawValue
                forwardedHIDKeys.insert(hid)
                emitInput(keyEvent(kind: "keyDown", hid: hid, mods: Self.modBits(key.modifierFlags)))
                handled = true
            }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key, forwardedHIDKeys.remove(key.keyCode.rawValue) != nil else { continue }
            emitInput(keyEvent(kind: "keyUp", hid: key.keyCode.rawValue, mods: Self.modBits(key.modifierFlags)))
            handled = true
        }
        if !handled { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        pressesEnded(presses, with: event)
    }

    /// Non-character keys forwarded as HID: esc, F-row, nav cluster, arrows,
    /// bare modifiers. Explicit set — arrows/esc report NON-empty character
    /// strings (private-use codepoints), so "characters.isEmpty" wrongly
    /// classified them as text and they never reached the Mac. Tab/return
    /// stay on the insertText path (which maps them to HID) so they aren't
    /// double-sent.
    private static let forwardedHIDs: Set<Int> = {
        var s: Set<Int> = [41]        // esc
        s.formUnion(58...69)          // F1–F12
        s.formUnion(74...82)          // home/pgup/del/end/pgdn + arrows
        s.formUnion(224...231)        // bare modifier presses
        return s
    }()

    private func shouldForward(_ key: UIKey) -> Bool {
        let mods = key.modifierFlags
        if mods.contains(.command) || mods.contains(.control) { return true }
        return Self.forwardedHIDs.contains(key.keyCode.rawValue)
    }

    private func keyEvent(kind: String, hid: Int, mods: Int) -> PerlaLink.ScreenInputEvent {
        PerlaLink.ScreenInputEvent(
            kind: kind, x: nil, y: nil, dx: nil, dy: nil,
            button: nil, clicks: nil, mods: mods, key: hid, text: nil
        )
    }

    private static func modBits(_ flags: UIKeyModifierFlags) -> Int {
        var bits = 0
        if flags.contains(.shift) { bits |= 1 }
        if flags.contains(.control) { bits |= 2 }
        if flags.contains(.alternate) { bits |= 4 }
        if flags.contains(.command) { bits |= 8 }
        return bits
    }
}
#endif
