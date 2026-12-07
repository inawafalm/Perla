#if os(iOS)
import Foundation
import AVFoundation
import UIKit
import Observation
import GameController

/// Lifecycle brain for one screen-viewing session, mirroring
/// LinkTerminalController beat for beat: owns the connection + decoder,
/// exponential-backoff reconnect (skipped while backgrounded), foreground
/// reattach, and full teardown on dismiss — nothing survives leaving the
/// view (a hidden decoder burns CPU; that's why Screen is a route, not a tab).
@MainActor
@Observable
final class ScreenStreamController {
    enum State: Equatable {
        case idle
        case connecting
        case streaming
        /// Stream ended by the host with a protocol reason.
        case stopped(String)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var videoSize: CGSize = .zero
    private(set) var stats = ScreenVideoDecoder.Stats()
    /// Round-trip time over the video connection, from the 0.5 s ping cadence.
    private(set) var latencyMs: Double?
    /// Host pipeline metrics (encode ms, ladder rung, path), per pong.
    private(set) var hostStats: PerlaLink.ScreenStats?
    /// Mac capture works but Accessibility is missing → view-only.
    private(set) var inputUnavailable = false

    /// Adapt: one Mac window, resized to this screen and streamed alone.
    private(set) var adapted: PerlaLink.ScreenFocusState?
    /// Shown briefly when Adapt fails ("tap the window you want first").
    private(set) var adaptError: String?
    /// The size the adapted window should have; kept to re-apply after a
    /// reconnect or when the visible area changes.
    private var adaptSize: CGSize?
    private var adaptRefitWork: DispatchWorkItem?

    /// Fits a window to `size` points: the one picked on the phone, or the
    /// Mac's frontmost one.
    func adapt(window: UInt32? = nil, to size: CGSize) {
        adaptSize = size
        adaptError = nil
        connection?.sendFocus(PerlaLink.ScreenFocus(enabled: true, width: size.width, height: size.height,
                                                    pickWindow: true, windowID: window))
    }

    /// The visible area changed (rotation, keyboard): refit the same window.
    func adaptedAreaChanged(to size: CGSize) {
        guard adapted?.active == true, let current = adaptSize,
              abs(current.width - size.width) > 1 || abs(current.height - size.height) > 1 else { return }
        adaptSize = size
        adaptRefitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.connection?.sendFocus(PerlaLink.ScreenFocus(enabled: true, width: size.width,
                                                                  height: size.height, pickWindow: false))
            }
        }
        adaptRefitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func endAdapt() {
        adaptSize = nil
        adaptRefitWork?.cancel()
        adapted = nil
        connection?.sendFocus(PerlaLink.ScreenFocus(enabled: false))
    }
    /// User quality ceilings from the viewer menu, persisted across
    /// sessions. nil = Auto (full rate: up to 120 fps, native-class res).
    /// The adaptation ladder still degrades below these under congestion —
    /// these are ceilings, not locks. Changing one restarts the stream.
    var fpsCap: Int? {
        didSet {
            guard fpsCap != oldValue else { return }
            UserDefaults.standard.set(fpsCap ?? 0, forKey: Self.fpsCapKey)
            restartIfLive()
        }
    }
    var resolutionCap: Int? {
        didSet {
            guard resolutionCap != oldValue else { return }
            UserDefaults.standard.set(resolutionCap ?? 0, forKey: Self.resolutionCapKey)
            restartIfLive()
        }
    }

    /// Smoothness vs latency. Unlike the caps above this is CLIENT-ONLY — the
    /// Mac never hears about it — so it must not restart the stream; it goes
    /// straight to the decoder and takes effect on the next frame.
    var pacing: FramePacer.Preference {
        didSet {
            guard pacing != oldValue else { return }
            UserDefaults.standard.set(pacing.rawValue, forKey: Self.pacingKey)
            decoder.setPacingPreference(pacing)
        }
    }

    /// The Mac's sound in the stream, remembered. On unless turned off: the Mac as it is.
    var soundOn: Bool {
        didSet {
            guard soundOn != oldValue else { return }
            UserDefaults.standard.set(soundOn, forKey: Self.soundKey)
            connection?.sendAudio(soundOn)
            if !soundOn { audio?.stop() }
        }
    }
    private let audio = ScreenAudioPlayer()

    private static let soundKey = "perla.screen.sound"
    private static let fpsCapKey = "perla.screen.fpscap"
    private static let resolutionCapKey = "perla.screen.rescap"
    private static let pacingKey = "perla.screen.pacing"

    private func restartIfLive() {
        guard state == .streaming || state == .connecting else { return }
        reconnectAttempts = 0
        connect()
    }

    private let machine: PerlaMachine
    private let display: PerlaLink.ScreenDisplayInfo

    private var connection: ScreenLinkConnection?
    private let decoder = ScreenVideoDecoder()
    private var renderer: AVSampleBufferVideoRenderer?

    private var reconnectAttempts = 0
    private var reconnectWork: DispatchWorkItem?
    private var statsTimerWork: DispatchWorkItem?
    private var shutDown = false
    private nonisolated(unsafe) var foregroundObserver: NSObjectProtocol?

    init(machine: PerlaMachine, display: PerlaLink.ScreenDisplayInfo) {
        self.machine = machine
        self.display = display
        soundOn = UserDefaults.standard.object(forKey: Self.soundKey) as? Bool ?? true
        let fps = UserDefaults.standard.integer(forKey: Self.fpsCapKey)
        fpsCap = fps > 0 ? fps : nil
        let res = UserDefaults.standard.integer(forKey: Self.resolutionCapKey)
        resolutionCap = res > 0 ? res : nil
        // Absent key reads 0 = .auto, which is the intended default.
        pacing = FramePacer.Preference(
            rawValue: UserDefaults.standard.integer(forKey: Self.pacingKey)
        ) ?? .auto
        decoder.setPacingPreference(pacing)

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reattachAfterForeground()
            }
        }

        decoder.onNeedKeyframe = { [weak self] in
            // Stuck discarding deltas → nag the Mac for an IDR (which also
            // replays the last frame server-side, so static screens heal too).
            Task { @MainActor in self?.connection?.requestKeyframe() }
        }
        decoder.onDecodeFailure = { [weak self] consecutive in
            Task { @MainActor in
                guard let self else { return }
                if consecutive >= 3 {
                    self.reconnect(after: 0.5)
                } else {
                    self.decoder.flush()
                    self.connection?.requestKeyframe()
                }
            }
        }
    }

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard state == .idle || isRetryableState else { return }
        shutDown = false
        connect()
    }

    /// The render view exists — hand its renderer to the decoder and ask the
    /// Mac for a fresh IDR so the first visible frame arrives immediately.
    func attachRenderer(_ newRenderer: AVSampleBufferVideoRenderer) {
        renderer = newRenderer
        decoder.attach(renderer: newRenderer)
        connection?.requestKeyframe()
    }

    func retry() {
        guard isRetryableState else { return }
        reconnectAttempts = 0
        connect()
    }

    /// Dismiss/background: stop the Mac's encoder now (battery on both ends),
    /// tear everything down.
    func shutdown() {
        shutDown = true
        reconnectWork?.cancel()
        reconnectWork = nil
        statsTimerWork?.cancel()
        statsTimerWork = nil
        connection?.stop()
        connection = nil
        decoder.teardown()
        audio?.stop()
        state = .idle
    }

    func backgrounded() {
        // Sockets die with no background mode anyway; proactive stop lets the
        // Mac stop encoding immediately instead of waiting out the 5 s grace.
        connection?.stop()
        connection = nil
        audio?.stop()
        statsTimerWork?.cancel()
        statsTimerWork = nil
        if state == .streaming || state == .connecting {
            state = .connecting
        }
    }

    // MARK: - Input

    /// Key-bar modifier state. Tap cycles off → armed (one-shot) → locked.
    private(set) var armedMods = 0
    private(set) var lockedMods = 0

    func modifierState(_ bit: Int) -> ScreenKeyBar.ModifierState {
        if lockedMods & bit != 0 { return .locked }
        if armedMods & bit != 0 { return .armed }
        return .off
    }

    func cycleModifier(_ bit: Int) {
        if lockedMods & bit != 0 {
            lockedMods &= ~bit
        } else if armedMods & bit != 0 {
            armedMods &= ~bit
            lockedMods |= bit
        } else {
            armedMods |= bit
        }
    }

    func send(_ event: PerlaLink.ScreenInputEvent) {
        guard !inputUnavailable, state == .streaming else { return }
        connection?.sendInput(event)
    }

    /// The render view emits events without key-bar modifiers; merge them
    /// here. Armed (one-shot) modifiers are consumed by the next event that
    /// can carry them — a click, keyDown, or text.
    func sendMerged(_ event: PerlaLink.ScreenInputEvent) {
        var event = event
        switch event.kind {
        case "click", "down", "keyDown", "text":
            let barMods = armedMods | lockedMods
            event.mods = (event.mods ?? 0) | barMods
            armedMods = 0
            // ⌘/⌃ + typed letter is a SHORTCUT, not text: convert single
            // characters to key events so the Mac sees ⌘A, not "a".
            if event.kind == "text",
               let mods = event.mods, mods & 0b1010 != 0,
               let text = event.text, text.count == 1,
               let hid = Self.characterHID[Character(text.lowercased())] {
                event = PerlaLink.ScreenInputEvent(
                    kind: "keyDown", x: nil, y: nil, dx: nil, dy: nil,
                    button: nil, clicks: nil, mods: mods, key: hid, text: nil
                )
                send(event)
                event.kind = "keyUp"
            }
        default:
            break
        }
        send(event)
    }

    /// Remote scroll, deltas already in remote points (zoom-compensated by
    /// the viewport math).
    func sendScroll(_ delta: CGSize) {
        send(PerlaLink.ScreenInputEvent(
            kind: "scroll",
            x: nil, y: nil,
            dx: Double(delta.width), dy: Double(delta.height),
            button: nil, clicks: nil, mods: lockedMods == 0 ? nil : lockedMods,
            key: nil, text: nil
        ))
    }

    /// Key-bar keys (esc/tab/arrows/F-row): full down+up tap with merged mods.
    func sendKeyTap(hid: Int) {
        let mods = armedMods | lockedMods
        armedMods = 0
        send(PerlaLink.ScreenInputEvent(
            kind: "keyDown", x: nil, y: nil, dx: nil, dy: nil,
            button: nil, clicks: nil, mods: mods, key: hid, text: nil
        ))
        send(PerlaLink.ScreenInputEvent(
            kind: "keyUp", x: nil, y: nil, dx: nil, dy: nil,
            button: nil, clicks: nil, mods: mods, key: hid, text: nil
        ))
    }

    /// One key with explicit modifiers (Deck shortcuts like ⌘B), plus any
    /// key-bar modifiers that are armed or locked.
    func sendShortcut(hid: Int, mods: Int) {
        let all = mods | armedMods | lockedMods
        armedMods = 0
        send(PerlaLink.ScreenInputEvent(kind: "keyDown", x: nil, y: nil, dx: nil, dy: nil,
                                        button: nil, clicks: nil, mods: all, key: hid, text: nil))
        send(PerlaLink.ScreenInputEvent(kind: "keyUp", x: nil, y: nil, dx: nil, dy: nil,
                                        button: nil, clicks: nil, mods: all, key: hid, text: nil))
    }

    // MARK: - Deck pointer

    /// The Deck trackpad's pointer, normalized to the stream. Drawn by the
    /// video view since the Mac's own cursor is left out of the stream.
    private(set) var cursor = CGPoint(x: 0.5, y: 0.5)
    /// Applies a Deck pinch to the video view (scale since the last call).
    @ObservationIgnored var onZoom: ((_ scale: CGFloat, _ ended: Bool) -> Void)?

    func zoom(by scale: CGFloat, ended: Bool = false) { onZoom?(scale, ended) }
    private var lastCursorSend: CFTimeInterval = 0
    private var cursorFlush: DispatchWorkItem?

    /// Moves by a fraction of the stream's size; moves go out at most ~120 Hz.
    func moveCursor(dx: Double, dy: Double) {
        cursor.x = min(max(cursor.x + dx, 0), 1)
        cursor.y = min(max(cursor.y + dy, 0), 1)
        let now = CACurrentMediaTime()
        if now - lastCursorSend >= 1.0 / 120 {
            sendCursor(kind: "move")
        } else if cursorFlush == nil {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.cursorFlush = nil
                    self?.sendCursor(kind: "move")
                }
            }
            cursorFlush = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 120, execute: work)
        }
    }

    func click(button: Int = 0, clicks: Int = 1) {
        sendCursor(kind: "click", button: button, clicks: clicks)
    }

    func pointerDown() { sendCursor(kind: "down", clicks: 1) }
    func pointerUp() { sendCursor(kind: "up", clicks: 1) }

    private func sendCursor(kind: String, button: Int = 0, clicks: Int? = nil) {
        lastCursorSend = CACurrentMediaTime()
        var event = PerlaLink.ScreenInputEvent(kind: kind, x: cursor.x, y: cursor.y, dx: nil, dy: nil,
                                               button: button, clicks: clicks, mods: nil, key: nil, text: nil)
        if kind != "move" {
            event.mods = armedMods | lockedMods
            armedMods = 0
        }
        send(event)
    }

    /// a–z / 0–9 → HID usage, for the ⌘-shortcut conversion only (text
    /// otherwise goes through the IME-safe text path).
    private static let characterHID: [Character: Int] = {
        var map: [Character: Int] = [:]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() { map[c] = 4 + i }
        for (i, c) in "1234567890".enumerated() { map[c] = 30 + i }
        return map
    }()

    // MARK: - Internals

    private var isRetryableState: Bool {
        switch state {
        case .failed, .stopped: return true
        default: return false
        }
    }

    private func connect() {
        connection?.stop()

        guard let token = machine.linkToken else {
            state = .failed("machine has no pair token")
            return
        }
        let conn = ScreenLinkConnection(
            host: machine.host,
            port: UInt16(machine.port),
            token: token,
            start: PerlaLink.ScreenStart(
                displayID: display.id,
                maxFPS: fpsCap,
                maxBitrateMbps: nil,
                // Always the ambitious ladder; the user's menu caps shape it.
                mode: "performance",
                // The native iPadOS pointer is the cursor; the Mac's is
                // omitted from the stream (host honors only when input
                // works). Touch users need no cursor — taps are absolute.
                hideCursor: true,
                maxLongEdge: resolutionCap,
                audio: soundOn
            )
        )
        connection = conn
        state = .connecting

        conn.onVideoConfig = { [weak self] config in
            guard let self else { return }
            self.decoder.apply(config: config)
            Task { @MainActor in
                self.videoSize = CGSize(width: config.pixelWidth, height: config.pixelHeight)
            }
        }
        conn.onVideoFrame = { [weak self] flags, seq, pts, payload in
            self?.decoder.enqueue(flags: flags, configSeq: seq, ptsMicros: pts, payload: payload)
        }
        conn.onAudioFrame = { [weak self] packet in
            self?.audio?.play(packet)
        }
        conn.onScreenStats = { [weak self] stats in
            Task { @MainActor in self?.hostStats = stats }
        }
        conn.onFocusState = { [weak self] focus in
            Task { @MainActor in
                guard let self else { return }
                if focus.active {
                    self.adapted = focus
                } else {
                    self.adapted = nil
                    self.adaptSize = nil
                    self.adaptError = focus.error
                    if focus.error != nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                            if self?.adaptError == focus.error { self?.adaptError = nil }
                        }
                    }
                }
            }
        }
        conn.onPong = { [weak self, weak conn] payload in
            // Payload = the CACurrentMediaTime we sent, bit-packed. Stateless:
            // any pong computes its own RTT even across dropped pings.
            guard payload.count == 8 else { return }
            let sent = Double(bitPattern: payload.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 0, as: UInt64.self).bigEndian
            })
            let rtt = (CACurrentMediaTime() - sent) * 1000
            guard rtt >= 0, rtt < 10_000 else { return }
            // Straight back out on the video queue — the host's delay-gradient
            // detector wants the freshest sample, not one that waited on a
            // main-actor hop behind the decoder.
            conn?.sendRTTReport(rtt)
            Task { @MainActor in self?.latencyMs = rtt }
        }
        conn.onEvent = { [weak self] event in
            guard let self, self.connection === conn else { return }
            switch event {
            case .connecting:
                self.state = .connecting
            case .started(let started):
                self.reconnectAttempts = 0
                self.inputUnavailable = started.inputUnavailable ?? false
                if let w = started.pixelWidth, let h = started.pixelHeight {
                    self.videoSize = CGSize(width: w, height: h)
                }
                self.state = .streaming
                self.scheduleStatsTick()
                // A reconnect is a new session on the Mac: adapt the same app again.
                if let size = self.adaptSize, let adapted = self.adapted {
                    conn.sendFocus(PerlaLink.ScreenFocus(enabled: true, width: size.width, height: size.height,
                                                         pickWindow: true, windowID: adapted.windowID))
                }
            case .stopped(let reason):
                // "replaced" / "displayDisconnected" are terminal for this
                // view; the user decides whether to retry.
                self.statsTimerWork?.cancel()
                self.state = .stopped(reason)
            case .failed(let message):
                self.statsTimerWork?.cancel()
                guard !self.shutDown else { return }
                if self.reconnectAttempts < 6 {
                    self.state = .connecting
                    self.reconnect(after: min(pow(2.0, Double(self.reconnectAttempts)), 8))
                } else {
                    self.state = .failed(message)
                }
            }
        }
        conn.connect()
    }

    private func reconnect(after delay: TimeInterval) {
        guard !shutDown else { return }
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.shutDown else { return }
                guard UIApplication.shared.applicationState != .background else { return }
                self.reconnectAttempts += 1
                if self.decoder.requiresFlushToResume { self.decoder.flush() }
                self.connect()
            }
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func reattachAfterForeground() {
        guard !shutDown, connection == nil || state != .streaming else { return }
        reconnectAttempts = 0
        if decoder.requiresFlushToResume { decoder.flush() }
        connect()
    }

    /// Stats surface at 2 Hz — never per frame (nothing video-rate may touch
    /// the main actor). One-shot work items, rescheduled while streaming;
    /// cancelled on stop/background — no orphaned repeating timer.
    ///
    /// Every tick pings: 8 bytes each way at 2 Hz is nothing on a link already
    /// carrying 20 Mb/s of video, and the host's delay-gradient detector needs
    /// samples dense enough to see a queue build before the send gate fills —
    /// the old 2 s cadence took 4 s to confirm what a 0.5 s cadence sees in 1 s.
    private func scheduleStatsTick() {
        statsTimerWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state == .streaming else { return }
                self.stats = self.decoder.currentStats()
                var payload = Data(capacity: 8)
                var bits = CACurrentMediaTime().bitPattern.bigEndian
                withUnsafeBytes(of: &bits) { payload.append(contentsOf: $0) }
                self.connection?.sendPing(payload)
                self.scheduleStatsTick()
            }
        }
        statsTimerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
}
#endif
