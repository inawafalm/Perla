import Foundation
import CoreGraphics
import CoreMedia

/// Owns the single live screen-streaming session, mirroring SessionBroker's
/// shape: the broker (not the connection) owns the pipeline; a disconnect
/// detaches; only an explicit stop or a capture failure tears down.
@MainActor
final class ScreenBroker {
    static let shared = ScreenBroker()

    private(set) var current: ScreenSession? {
        didSet { DisplayPower.streaming = current != nil }
    }
    /// UI hook (status card), same pattern as SessionBroker.onChange.
    var onChange: (() -> Void)?

    private init() {}

    /// Starts capture + encode for one display. An existing session is
    /// stopped first ("replaced" — the caller tells the old viewer).
    func start(_ request: PerlaLink.ScreenStart, viewerAddress: String) async throws -> ScreenSession {
        guard ScreenPermissions.screenRecordingStatus() == .granted else {
            throw ScreenError.permissionMissing
        }
        if let old = current {
            current = nil
            await old.teardown()
        }

        let displays = await DisplayPower.readyDisplays()
        // The asked-for display, or, when it went away (lid closed since the
        // phone looked), whatever is lit now.
        let display = displays.first { $0.id == CGDirectDisplayID(request.displayID) }
            ?? displays.first { $0.isMain } ?? displays.first
        guard let display else { throw ScreenError.displayNotFound }

        let mode: ScreenAdaptation.Mode = request.mode == "performance" ? .performance : .interactive
        // Local cursor rendering only makes sense when input actually works;
        // a view-only watcher still needs to SEE the Mac's cursor.
        let hideCursor = (request.hideCursor ?? false)
            && ScreenPermissions.accessibilityStatus() == .granted
        let session = ScreenSession(
            viewerAddress: viewerAddress,
            display: display,
            mode: mode,
            hideCursor: hideCursor,
            maxFPS: request.maxFPS,
            maxBitrateMbps: request.maxBitrateMbps,
            maxLongEdge: request.maxLongEdge
        )
        session.onEnded = { [weak self] reason in
            session.notifyViewerStopped?(reason)
            Task { @MainActor in
                guard let self, self.current === session else { return }
                self.current = nil
                await session.teardown()
                self.onChange?()
            }
        }
        try await session.start()
        current = session
        onChange?()
        return session
    }

    func stop(reason: String) {
        guard let session = current else { return }
        current = nil
        Task {
            await session.teardown()
            onChange?()
        }
        _ = reason
    }
}

/// One capture→encode pipeline. nonisolated: touched from the capture queue,
/// VideoToolbox's output thread, the connection's receive path, and the main
/// actor — all mutable state behind `lock`.
nonisolated final class ScreenSession: @unchecked Sendable {
    /// Who asked for this capture. It outlives their connection by the grace window.
    let viewerAddress: String
    /// Seconds since 1970.
    let startedAt = Date().timeIntervalSince1970
    let display: PerlaLink.ScreenDisplayInfo
    let hideCursor: Bool
    private(set) var fps: Int
    private(set) var bitrateMbps: Int

    private let lock = NSLock()
    private let streamer = ScreenStreamer()
    private let encoder = ScreenEncoder()
    /// The Mac's sound, while the viewer wants it (`setAudio`).
    private let audioEncoder = ScreenAudioEncoder()
    private var audioOn = false
    private let adaptation: ScreenAdaptation
    private var appliedKnobs: ScreenAdaptation.Knobs
    /// Opt-in frame-QP clamp on the starved rungs (`Knobs.maxQP`). Read ONCE
    /// per session — never per frame — and OFF by default: the clamp is proven
    /// safe on this encoder config but its real-hardware cost (VT drops frames
    /// to honor it, and bitrate overshoots meanwhile) still needs a live soak.
    ///   defaults write dev.perla.link.mac perla.screen.maxqp -bool YES
    private let maxQPEnabled: Bool
    // Cumulative shed counters for the stats HUD (client derives rates).
    private var preEncodeSkips = 0
    private var postEncodeDrops = 0
    /// First capture PTS after attach — the skip path's ladder clock must
    /// share the same origin as the send path's (header PTS ≈ this base).
    private var captureBasePTS: Double?
    /// Newest capture-relative PTS. The ladder's clock is frame PTS, and an
    /// RTT report arrives with no PTS of its own, so it borrows this one.
    private var lastRelPTS: Double = 0
    /// `lastRelPTS` as of the previous RTT report — if it hasn't moved, no
    /// frames flowed in between and an idle desktop must not step the ladder.
    private var lastRTTReportPTS: Double = 0
    private let rttDetector = RTTCongestionDetector()
    /// Receives complete wire frames (videoConfig + videoFrame), invoked on
    /// VideoToolbox's output thread. Exactly one sink — attach steals.
    private var sink: ((Data) -> Void)?
    /// True while a viewer is attached OR within the detach grace window.
    private var encoding = false
    private var graceWork: DispatchWorkItem?

    /// M4 hook: the send gate flips this to shed load before encode cost.
    var shouldDropFrame: (() -> Bool)?
    /// Capture died (display unplug, SCK error) or grace expired.
    /// reason ∈ ScreenStopped vocabulary. Set by the broker.
    var onEnded: ((String) -> Void)?
    /// Set by the viewer's connection at attach; the broker calls it so the
    /// iPad learns WHY the stream ended (captureFailed vs clientStop…).
    /// Cleared on detach — a gone connection needs no notification.
    var notifyViewerStopped: ((String) -> Void)?

    init(
        viewerAddress: String,
        display: PerlaLink.ScreenDisplayInfo,
        mode: ScreenAdaptation.Mode,
        hideCursor: Bool,
        maxFPS: Int?,
        maxBitrateMbps: Int?,
        maxLongEdge: Int? = nil
    ) {
        self.viewerAddress = viewerAddress
        self.display = display
        captureDisplayID = display.id
        self.hideCursor = hideCursor
        self.maxQPEnabled = UserDefaults.standard.bool(forKey: "perla.screen.maxqp")
        self.adaptation = ScreenAdaptation(
            mode: mode,
            nativeFPS: display.refreshHz,
            nativeLongEdgePixels: max(display.pixelWidth, display.pixelHeight),
            maxFPSOverride: maxFPS,
            maxBitrateOverride: maxBitrateMbps,
            maxLongEdgeOverride: maxLongEdge
        )
        let start = adaptation.knobs
        self.appliedKnobs = start
        self.fps = start.fps
        self.bitrateMbps = start.bitrateMbps
    }

    func start() async throws {
        adaptation.onChange = { [weak self] knobs in
            self?.applyKnobs(knobs)
        }
        encoder.onVideoConfig = { [weak self] config in
            guard let self else { return }
            if let data = try? PerlaLink.encodeJSON(.videoConfig, config) {
                self.currentSink()?(data)
            }
        }
        encoder.onEncodedFrame = { [weak self] payload, _ in
            guard let self else { return }
            self.currentSink()?(PerlaLink.encode(type: .videoFrame, payload: payload))
        }
        streamer.onFrame = { [weak self] sampleBuffer in
            guard let self else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            self.lock.lock()
            if self.captureBasePTS == nil { self.captureBasePTS = pts }
            let relSeconds = pts - (self.captureBasePTS ?? pts)
            self.lastRelPTS = relSeconds
            let active = self.encoding && self.sink != nil
            self.lock.unlock()
            guard active else { return }  // grace window: capture on, encode off
            // Congested → skip BEFORE encode. Deliberately NO keyframe
            // arming here: a frame the encoder never saw doesn't break the
            // delta chain — the next encoded frame still references the last
            // ENCODED one. (Arming IDRs on pre-encode skips caused an IDR
            // storm.) But sustained skipping IS a congestion signal — it must
            // drive the ladder DOWN, or a saturated link stays saturated and
            // the viewer sees a slideshow at full bitrate forever.
            if self.shouldDropFrame?() == true {
                self.lock.lock()
                self.preEncodeSkips += 1
                self.lock.unlock()
                self.adaptation.noteCongestion(ptsSeconds: relSeconds)
                return
            }
            self.encoder.encode(sampleBuffer)
        }
        streamer.onStopped = { [weak self] _ in
            self?.onEnded?("captureFailed")
        }
        audioEncoder?.onPacket = { [weak self] packet in
            self?.currentSink()?(PerlaLink.encode(type: .audioFrame, payload: packet))
        }
        streamer.onAudio = { [weak self] sampleBuffer in
            guard let self else { return }
            self.lock.lock()
            let active = self.encoding && self.sink != nil && self.audioOn
            self.lock.unlock()
            guard active else { return }
            self.audioEncoder?.append(sampleBuffer)
        }

        let start = adaptation.knobs
        try await streamer.start(displayID: display.id, fps: start.fps,
                                 scale: start.scale, showsCursor: !hideCursor)
        // Dimensions track the first real frame too (rebuild-on-change path),
        // but preparing at the advertised size skips one rebuild.
        try encoder.prepare(width: streamer.pixelWidth, height: streamer.pixelHeight,
                            fps: start.fps, bitrateMbps: start.bitrateMbps,
                            maxQP: maxQPEnabled ? start.maxQP : nil)
    }

    /// New viewer. Replays the current videoConfig (if any) before frames so
    /// a reattach inside the grace window can decode immediately.
    func attach(sink newSink: @escaping (Data) -> Void) {
        lock.lock()
        graceWork?.cancel()
        graceWork = nil
        sink = newSink
        encoding = true
        lastRTTReportPTS = lastRelPTS
        lock.unlock()
        // A new viewer is a new path: the old baseline says nothing about it.
        rttDetector.reset()

        if let config = encoder.videoConfig,
           let data = try? PerlaLink.encodeJSON(.videoConfig, config) {
            newSink(data)
        }
        // SCK delivers nothing on a static desktop — replay the retained
        // frame (limiter-bypassed IDR) so the viewer paints immediately
        // instead of waiting for the Mac's screen to change on its own.
        encoder.forceKeyframeNow()
        streamer.replayLastFrame()
    }

    /// Viewer connection died. Capture keeps running for a 5 s grace window
    /// (a Tailscale path-migration blip should not pay the ~300 ms
    /// SCStream+VT re-init); encode is skipped, so cost during grace is ~0.
    func detach() {
        lock.lock()
        sink = nil
        encoding = false
        notifyViewerStopped = nil
        graceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onEnded?("hostStopped")
        }
        graceWork = work
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: work)
    }

    /// Client sent an explicit screenStop: no grace, teardown follows now.
    func detachForStop() {
        lock.lock()
        sink = nil
        encoding = false
        notifyViewerStopped = nil
        graceWork?.cancel()
        graceWork = nil
        lock.unlock()
    }

    func requestKeyframe() {
        encoder.requestKeyframe()
        // Static desktop: the request is pointless without a frame to encode.
        streamer.replayLastFrame()
    }

    /// The Mac's sound to the viewer, or not.
    func setAudio(_ on: Bool) {
        lock.lock()
        let changed = audioOn != on
        audioOn = on
        lock.unlock()
        guard changed else { return }
        if !on { audioEncoder?.reset() }
        let streamer = self.streamer
        Task { await streamer.setAudio(on) }
    }

    /// Input arrives on the connection's main-queue receive loop; the
    /// injector is MainActor. Lazily created per session (holds drag state).
    @MainActor
    func handleInput(_ event: PerlaLink.ScreenInputEvent) {
        if inputInjector == nil {
            inputInjector = ScreenInputInjector { [weak self] in self?.inputBounds ?? .zero }
        }
        inputInjector?.handle(event)
    }

    @MainActor private var inputInjector: ScreenInputInjector?

    // MARK: - Adapt (one window, sized to the viewer)

    @MainActor private var windowFocus: WindowFocus?
    /// The adapted window's frame clipped to the display, global points.
    private var focusRect: CGRect?
    /// The display being captured: the session's, or the Adapt screen while
    /// a window that doesn't fit on it lives there.
    private var captureDisplayID: CGDirectDisplayID = 0
    /// Region changes in order, so capture is off a display before it goes away.
    @MainActor private var focusWork: Task<Void, Never>?

    /// Where normalized input lands: the adapted window, else the display.
    var inputBounds: CGRect {
        lock.lock(); defer { lock.unlock() }
        return focusRect ?? CGDisplayBounds(captureDisplayID)
    }

    /// Resizes a window to `size` points and streams only it. `pickWindow`
    /// takes the Mac's frontmost window; otherwise the adapted one is refit
    /// (viewer rotated, keyboard came up).
    @MainActor
    func adapt(to size: CGSize, pickWindow: Bool, windowID: CGWindowID? = nil) async throws -> PerlaLink.ScreenFocusState {
        if let windowID, windowFocus?.windowID != windowID {
            windowFocus?.restore()
            windowFocus = nil
            windowFocus = try WindowFocus.window(windowID)
        } else if windowID == nil, pickWindow || windowFocus == nil {
            windowFocus?.restore()
            windowFocus = nil
            windowFocus = try WindowFocus.frontmost()
        }
        guard let focus = windowFocus else { throw WindowFocus.Failure.noWindow }
        // Doesn't fit here at full size: give it the Adapt screen, where it does.
        // If that can't be made, it's shrunk to fit instead. The screen stays
        // until adapting ends, so rotating back and forth doesn't wait for it again.
        var target = display.id
        if !focus.fits(size, on: display.id), let screen = await AdaptScreen.ready() { target = screen }
        guard let frame = await focus.fit(size, on: target) else {
            endAdapt()
            throw WindowFocus.Failure.noWindow
        }
        setCaptureDisplay(target)
        applyFocus(frame)
        return PerlaLink.ScreenFocusState(active: true, app: focus.appName, title: focus.title,
                                          windowID: focus.windowID)
    }

    @MainActor
    func endAdapt() {
        windowFocus?.restore()
        let wasAdapted = windowFocus != nil
        windowFocus = nil
        guard wasAdapted else { return }
        setCaptureDisplay(display.id)
        applyFocus(nil)
        removeAdaptScreenAfterSwitch()
    }

    private func setCaptureDisplay(_ id: CGDirectDisplayID) {
        lock.lock()
        captureDisplayID = id
        lock.unlock()
    }

    @MainActor
    private func removeAdaptScreenAfterSwitch() {
        guard AdaptScreen.displayID != nil else { return }
        let previous = focusWork
        focusWork = Task { @MainActor in
            await previous?.value
            AdaptScreen.remove()
        }
    }

    /// Follows the adapted window when it moves or resizes on the Mac.
    /// Returns false when it closed (and adapting ended).
    @MainActor
    func followAdaptedWindow() -> Bool {
        guard let focus = windowFocus else { return true }
        guard let frame = focus.contentFrame else {
            windowFocus = nil
            applyFocus(nil)
            return false
        }
        lock.lock()
        let unchanged = focusRect == frame.intersection(CGDisplayBounds(captureDisplayID))
        lock.unlock()
        if !unchanged { applyFocus(frame) }
        return true
    }

    @MainActor
    private func applyFocus(_ frame: CGRect?) {
        lock.lock()
        let displayID = captureDisplayID
        lock.unlock()
        let bounds = CGDisplayBounds(displayID)
        let clipped = frame.map { $0.intersection(bounds) }.flatMap { $0.isEmpty ? nil : $0 }
        lock.lock()
        focusRect = clipped
        let knobs = appliedKnobs
        lock.unlock()
        let local = clipped?.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        let streamer = self.streamer
        let previous = focusWork
        focusWork = Task {
            await previous?.value
            await streamer.setRegion(local, displayID: displayID, fps: knobs.fps, scale: knobs.scale)
        }
        encoder.requestKeyframe()
    }

    // MARK: - Backpressure events (from the connection's VideoSendGate)

    /// A frame was shed POST-encode (the delta chain broke). The next
    /// encoded frame becomes a forced IDR with the discontinuity bit; the
    /// ladder may step down.
    func noteVideoDrop(ptsSeconds: Double) {
        lock.lock()
        postEncodeDrops += 1
        lock.unlock()
        encoder.noteDroppedFrame()
        adaptation.noteCongestion(ptsSeconds: ptsSeconds)
    }

    /// Assembled per-pong for the client HUD; `path` supplied by the caller
    /// (the connection knows its peer).
    func statsSnapshot(path: String) -> PerlaLink.ScreenStats {
        lock.lock()
        let skips = preEncodeSkips
        let drops = postEncodeDrops
        lock.unlock()
        let knobs = adaptation.knobs
        return PerlaLink.ScreenStats(
            encodeMs: encoder.averageEncodeMs,
            preEncodeSkips: skips,
            postEncodeDrops: drops,
            rung: adaptation.rungIndex,
            rungCount: adaptation.rungCount,
            bitrateMbps: knobs.bitrateMbps,
            fps: knobs.fps,
            scale: knobs.scale,
            path: path
        )
    }

    func noteVideoCongested(ptsSeconds: Double) {
        adaptation.noteCongestion(ptsSeconds: ptsSeconds)
    }

    /// The viewer measured a round trip (frame 30, one per pong). A rise over
    /// the windowed baseline is congestion the send gate hasn't felt yet.
    func noteClientRTT(_ ms: Double) {
        lock.lock()
        let active = encoding && sink != nil
        let pts = lastRelPTS
        // Strictly greater: equal means the capture callback never ran between
        // the two reports, i.e. a static desktop, where a rising RTT says
        // something about the network but nothing the ladder should answer.
        let framesFlowing = pts > lastRTTReportPTS
        lastRTTReportPTS = pts
        lock.unlock()
        guard active, framesFlowing else { return }
        // systemUptime is monotonic and read at 2 Hz, not per frame.
        guard rttDetector.note(rttMs: ms, at: ProcessInfo.processInfo.systemUptime) else { return }
        adaptation.noteCongestion(ptsSeconds: pts)
    }

    func noteVideoClean(ptsSeconds: Double) {
        adaptation.noteClean(ptsSeconds: ptsSeconds)
    }

    private func applyKnobs(_ knobs: ScreenAdaptation.Knobs) {
        lock.lock()
        let old = appliedKnobs
        appliedKnobs = knobs
        fps = knobs.fps
        bitrateMbps = knobs.bitrateMbps
        lock.unlock()
        guard knobs != old else { return }

        if knobs.bitrateMbps != old.bitrateMbps {
            encoder.updateBitrate(mbps: knobs.bitrateMbps)
        }
        // Flag off ⇒ this branch never runs ⇒ the encoder never sees a QP
        // property at all, which is the point of the default being off.
        if maxQPEnabled, knobs.maxQP != old.maxQP {
            encoder.updateMaxQP(knobs.maxQP)
        }
        if knobs.fps != old.fps {
            encoder.updateExpectedFPS(knobs.fps)
        }
        if knobs.fps != old.fps || knobs.scale != old.scale {
            lock.lock()
            let displayID = captureDisplayID
            lock.unlock()
            let streamer = self.streamer
            Task {
                await streamer.update(displayID: displayID, fps: knobs.fps, scale: knobs.scale)
            }
            // Scale changes land as new frame dimensions → encoder rebuilds
            // and re-emits videoConfig; the IDR keeps the client decodable.
            encoder.requestKeyframe()
        }
    }

    /// Full stop: nothing stays alive with no viewer (24/7 discipline).
    func teardown() async {
        await MainActor.run { endAdapt() }
        lock.withLock {
            sink = nil
            encoding = false
            graceWork?.cancel()
            graceWork = nil
        }
        await streamer.stop()
        encoder.invalidate()
    }

    private func currentSink() -> ((Data) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        return sink
    }
}
