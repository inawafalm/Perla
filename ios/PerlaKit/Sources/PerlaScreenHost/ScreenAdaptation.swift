import Foundation

/// Backpressure accounting for the video sends of ONE connection. The
/// existing fire-and-forget send is fine for terminals and fatal for video:
/// NWConnection buffers unboundedly, so a slow Tailscale path turns into
/// seconds of latency. The gate counts in-flight sends via .contentProcessed
/// completions and sheds NON-keyframes when the pipe backs up — a dropped
/// P-frame is recovered by the forced IDR the encoder arms on every drop.
nonisolated final class VideoSendGate: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlightFrames = 0
    private var inFlightBytes = 0

    /// ~3 encoded frames / 3 MB of un-acked send = the pipe is backed up.
    /// Sized so a single keyframe (~1–2 MB at the top bitrate rung) does NOT
    /// instantly congest the gate — that guaranteed a post-IDR drop burst.
    /// Post-encode drops still recover via forced IDR; pre-encode skips are
    /// free.
    private static let maxFrames = 3
    private static let maxBytes = 3 << 20

    var isCongested: Bool {
        lock.lock(); defer { lock.unlock() }
        return inFlightFrames >= Self.maxFrames || inFlightBytes >= Self.maxBytes
    }

    /// Keyframes never drop — they are what recovery is made of.
    func shouldDrop(isKeyframe: Bool) -> Bool {
        guard !isKeyframe else { return false }
        return isCongested
    }

    func willSend(bytes: Int) {
        lock.lock()
        inFlightFrames += 1
        inFlightBytes += bytes
        lock.unlock()
    }

    func didComplete(bytes: Int) {
        lock.lock()
        inFlightFrames = max(0, inFlightFrames - 1)
        inFlightBytes = max(0, inFlightBytes - bytes)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        inFlightFrames = 0
        inFlightBytes = 0
        lock.unlock()
    }
}

/// Quality ladder, driven purely by gate events with time measured off frame
/// PTS — no timers, per the 24/7 discipline.
///
/// Policy (latency → fps → pixels): the ladder is an explicit rung table.
/// Degrading walks DOWN the table; the tables are built so the cheapest,
/// invisible knob (bitrate — one VTSessionSetProperty) moves first, then
/// resolution (expensive transition: SCStream reconfig + VT rebuild + IDR),
/// and fps is surrendered only at the floor. Recovery walks back UP, which
/// restores fps first by construction.
nonisolated final class ScreenAdaptation: @unchecked Sendable {
    enum Mode: String, Sendable {
        /// Default: 60 fps locked, 1440p-class, latency-first.
        case interactive
        /// Opt-in: up to 120 fps, higher bitrate — for direct paths.
        case performance
    }

    struct Knobs: Equatable, Sendable {
        var bitrateMbps: Int
        var fps: Int
        var scale: Double
        /// Worst-case encoded frame QP, or nil for "let the rate controller
        /// decide". Only the starved rungs set it — see `legibilityQP`.
        var maxQP: Int? = nil
    }

    /// Frame-QP ceiling for a bitrate tier, or nil for no clamp.
    ///
    /// This product streams terminals and code, and HEVC QP past roughly 42 on
    /// text is where glyph strokes stop resolving into letters — the single
    /// worst way for a screen share to degrade. Pinning the ceiling on the
    /// starved rungs converts that failure into one the ladder already trades
    /// deliberately: VideoToolbox satisfies the clamp by DROPPING frames
    /// (measured — the encode callback simply isn't invoked, which leaves the
    /// delta chain intact because the next P-frame still references the last
    /// ENCODED one), so degradation lands on fps instead of legibility. The
    /// bitrate overshoot that buys is absorbed by the send gate, and sustained
    /// overshoot walks the ladder down on its own.
    ///
    /// The bottom rung gets the LOOSER 42, not a tighter number: it has the
    /// least bitrate to spend, so a hard ceiling there costs the most frames.
    /// Rungs above 10 Mb/s have bitrate to spare and stay unclamped so the
    /// encoder keeps full freedom.
    static func legibilityQP(forMbps mbps: Int) -> Int? {
        if mbps <= 6 { return 42 }
        if mbps <= 10 { return 40 }
        return nil
    }

    private let lock = NSLock()
    private let rungs: [Knobs]
    private var index = 0
    private var lastStepPTS: Double = -.infinity
    private var lastCongestionPTS: Double = -.infinity

    /// Fired (on whatever queue noted the event) when the knobs change.
    var onChange: ((Knobs) -> Void)?

    /// - Parameters:
    ///   - nativeLongEdgePixels: the display's long edge; scale caps derive
    ///     from it (2560-class for interactive — text stays legible on the
    ///     iPad panel and encode cost drops ~40% vs full 3024+ native).
    /// Clean PTS required before stepping UP one rung. Two figures because the
    /// two kinds of step cost wildly different things: a bitrate change is one
    /// VTSessionSetProperty the viewer cannot see, so hesitating costs quality
    /// for nothing; a scale or fps change is an SCStream reconfig + VT rebuild
    /// + IDR, which is visible, so it has to be worth doing.
    static let bitrateRecoverySeconds: Double = 2
    static let reconfigRecoverySeconds: Double = 5

    /// Rung table seam — the harness (Tools/ladder_harness.swift) drives
    /// synthetic ladders through here so recovery walks can be tested on
    /// shapes the two production modes don't happen to contain.
    init(rungs table: [Knobs]) {
        // Collapse rungs that became identical under caps/low-refresh panels.
        rungs = table.reduce(into: [Knobs]()) { acc, k in
            if acc.last != k { acc.append(k) }
        }
    }

    convenience init(
        mode: Mode,
        nativeFPS: Int,
        nativeLongEdgePixels: Int,
        maxFPSOverride: Int? = nil,
        maxBitrateOverride: Int? = nil,
        maxLongEdgeOverride: Int? = nil
    ) {
        func capScale(_ modeTarget: Double) -> Double {
            // User's resolution pick caps the mode target, never raises it.
            let target = min(modeTarget, Double(maxLongEdgeOverride ?? Int.max))
            return min(1.0, target / Double(max(nativeLongEdgePixels, 1)))
        }
        var table: [Knobs]
        switch mode {
        case .interactive:
            let cap = capScale(2560)
            let f = min(nativeFPS, maxFPSOverride ?? 60)
            table = [
                Knobs(bitrateMbps: 20, fps: f, scale: cap),
                Knobs(bitrateMbps: 15, fps: f, scale: cap),
                Knobs(bitrateMbps: 12, fps: f, scale: cap * 0.75),
                Knobs(bitrateMbps: 10, fps: f, scale: cap * 0.6, maxQP: 40),
                Knobs(bitrateMbps: 8, fps: f, scale: cap * 0.5, maxQP: 40),
                Knobs(bitrateMbps: 8, fps: min(f, 45), scale: cap * 0.5, maxQP: 40),
                Knobs(bitrateMbps: 6, fps: min(f, 30), scale: cap * 0.5, maxQP: 42),
            ]
        case .performance:
            // The DEFAULT on direct paths (a working ladder makes an
            // ambitious top safe — congestion just walks the rungs down).
            // 3072 cap = native on laptop panels; 35 Mb/s keeps fast motion
            // sharp at 120 fps.
            let cap = capScale(3072)
            let f = min(nativeFPS, maxFPSOverride ?? 120)
            table = [
                Knobs(bitrateMbps: 35, fps: f, scale: cap),
                Knobs(bitrateMbps: 25, fps: f, scale: cap),
                Knobs(bitrateMbps: 18, fps: f, scale: cap * 0.75),
                Knobs(bitrateMbps: 18, fps: min(f, 60), scale: cap * 0.75),
                Knobs(bitrateMbps: 12, fps: min(f, 60), scale: cap * 0.5),
                Knobs(bitrateMbps: 8, fps: min(f, 45), scale: cap * 0.5, maxQP: 40),
                Knobs(bitrateMbps: 6, fps: min(f, 30), scale: cap * 0.5, maxQP: 42),
            ]
        }
        if let capMbps = maxBitrateOverride {
            // Re-derive the clamp from the CAPPED bitrate: a user who pins the
            // stream to 8 Mb/s has starved every rung, so the top of the table
            // needs the same legibility floor the bottom always had.
            table = table.map {
                let mbps = min($0.bitrateMbps, capMbps)
                return Knobs(bitrateMbps: mbps, fps: $0.fps, scale: $0.scale,
                             maxQP: Self.legibilityQP(forMbps: mbps))
            }
        }
        self.init(rungs: table)
    }

    /// A step between these two rungs moves the bitrate tier only — invisible,
    /// one or two VTSessionSetProperty calls, no capture or encoder rebuild.
    /// `maxQP` is deliberately NOT compared: it is part of the bitrate tier
    /// (it exists to make a given bitrate legible) and applying it is the same
    /// kind of live property write, so a maxQP-only difference stays a cheap
    /// step that the recovery walk may chain through for free.
    static func isBitrateOnlyStep(from: Knobs, to: Knobs) -> Bool {
        from.fps == to.fps && from.scale == to.scale
    }

    var knobs: Knobs {
        lock.lock(); defer { lock.unlock() }
        return rungs[index]
    }

    var rungIndex: Int {
        lock.lock(); defer { lock.unlock() }
        return index
    }

    var rungCount: Int { rungs.count }

    /// A frame was dropped or the gate reported congestion.
    func noteCongestion(ptsSeconds: Double) {
        lock.lock()
        lastCongestionPTS = ptsSeconds
        // At most one rung per second of stream time — congestion bursts must
        // not free-fall the ladder before the previous change can help.
        guard ptsSeconds - lastStepPTS >= 1.0, index < rungs.count - 1 else {
            lock.unlock()
            return
        }
        index += 1
        lastStepPTS = ptsSeconds
        let k = rungs[index]
        lock.unlock()
        onChange?(k)
    }

    /// A frame completed sending with the gate uncongested.
    ///
    /// Recovery is asymmetric on purpose. The first step up is priced by what
    /// it costs to make: 2 s of clean PTS for a bitrate-only step, 5 s for one
    /// that reconfigures capture or the encoder. After that the walk keeps
    /// climbing for FREE through further bitrate-only steps and stops the
    /// moment a step would touch scale or fps — that next step has to earn its
    /// own 5 s. This is what makes an idle desktop recover sanely: SCK delivers
    /// no frames on a static screen, so PTS jumps forward in one leap, and the
    /// stream should come back at the best bitrate its current scale/fps rung
    /// allows rather than one rung per resumed second — without turning a 60 s
    /// idle into a burst of visible reconfigs.
    func noteClean(ptsSeconds: Double) {
        lock.lock()
        let clean = min(ptsSeconds - lastCongestionPTS, ptsSeconds - lastStepPTS)
        var i = index
        var steps = 0
        while i > 0 {
            let cheap = Self.isBitrateOnlyStep(from: rungs[i], to: rungs[i - 1])
            if steps == 0 {
                let needed = cheap ? Self.bitrateRecoverySeconds : Self.reconfigRecoverySeconds
                guard clean >= needed else { break }
            } else if !cheap {
                break
            }
            i -= 1
            steps += 1
            // One expensive transition per decision: rebuilding capture and
            // the encoder again in the same breath is the reconfig storm.
            if !cheap { break }
        }
        guard steps > 0 else {
            lock.unlock()
            return
        }
        index = i
        lastStepPTS = ptsSeconds
        let k = rungs[i]
        lock.unlock()
        // ONE change event for the whole walk — each one costs the session an
        // encoder touch, and multi-rung walks are the common idle-gap case.
        onChange?(k)
    }
}

/// Delay-gradient congestion detector: turns the client's RTT reports into the
/// same `noteCongestion` signal the send gate produces, only earlier. Queues on
/// the path (Wi-Fi driver, home router, DERP relay) fill and add latency well
/// before the host's 3-frame send gate backs up, so this is the difference
/// between stepping down while the picture is still smooth and stepping down
/// after the viewer already saw a stutter.
///
/// No timers and no clock of its own: the caller supplies `now` (the RTT
/// reports arrive on their own 2 Hz cadence, which is the sampling clock).
nonisolated final class RTTCongestionDetector: @unchecked Sendable {
    /// Baseline is the MINIMUM over this window, not a mean: a mean chases the
    /// very congestion it is supposed to detect. Windowed rather than
    /// lifetime, because a path can genuinely improve (DERP relay → direct)
    /// and a stale 200 ms floor would then hide every real queue.
    static let windowSeconds: Double = 30
    /// Relative rise that counts as congestion.
    static let riseFactor: Double = 1.5
    /// …but the rise must ALSO clear this in absolute terms. It is a floor,
    /// not an alternative: at a 3 ms LAN baseline, 1.5× is 4.5 ms — pure
    /// scheduling noise — so the trigger sits at 33 ms instead. At relay
    /// baselines the 1.5× term is the larger one and this never binds.
    static let riseFloorMs: Double = 30
    /// Wi-Fi throws isolated spikes constantly; one is never congestion.
    static let consecutiveTriggers = 2
    /// Hard cap on retained samples — this app runs 24/7 and the client
    /// controls the report rate, so the window alone is not a bound.
    private static let maxSamples = 256

    private let lock = NSLock()
    private var times: [Double] = []
    private var values: [Double] = []
    private var consecutive = 0

    /// Current windowed floor, nil until the first sample.
    var baselineMs: Double? {
        lock.lock(); defer { lock.unlock() }
        return values.min()
    }

    /// Feeds one RTT sample. Returns true when it completes a congestion
    /// trigger (the caller then steps the ladder, which applies its own
    /// 1-rung-per-second-of-PTS damping).
    func note(rttMs: Double, at now: Double) -> Bool {
        guard rttMs.isFinite, rttMs > 0 else { return false }
        lock.lock()
        defer { lock.unlock() }

        times.append(now)
        values.append(rttMs)
        // Sample times are monotonic in practice; drop from the front while
        // stale, then clamp so a misbehaving client can't grow the arrays.
        var drop = 0
        while drop < times.count, now - times[drop] > Self.windowSeconds { drop += 1 }
        if times.count - drop > Self.maxSamples {
            drop = times.count - Self.maxSamples
        }
        if drop > 0 {
            times.removeFirst(drop)
            values.removeFirst(drop)
        }

        // The current sample is in the window: sustained higher RTT becomes
        // the new baseline after `windowSeconds`, which is the point — that is
        // the path now, not congestion on it.
        guard let baseline = values.min() else { return false }
        let threshold = max(baseline * Self.riseFactor, baseline + Self.riseFloorMs)
        guard rttMs > threshold else {
            consecutive = 0
            return false
        }
        // Saturating: sustained congestion keeps returning true (the ladder
        // damps the rate), but the counter never runs away.
        consecutive = min(consecutive + 1, Self.consecutiveTriggers)
        return consecutive >= Self.consecutiveTriggers
    }

    func reset() {
        lock.lock()
        times.removeAll(keepingCapacity: true)
        values.removeAll(keepingCapacity: true)
        consecutive = 0
        lock.unlock()
    }
}
