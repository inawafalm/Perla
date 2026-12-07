#if os(iOS)
import Foundation

/// Jitter estimation + display scheduling for the screen video path.
///
/// DisplayImmediately renders every frame the instant it decodes, so the
/// inter-display interval is exactly the inter-ARRIVAL interval — on a jittery
/// path that is visible judder even when the average fps is perfect. This type
/// decides when a one-frame cushion is worth its latency and, while it is,
/// hands the decoder the display time each frame should carry.
///
/// Pure logic on purpose: no AVFoundation, no clock, no timer. Time is injected
/// by the caller (the video queue passes the arrival stamp it already has), and
/// every decision is taken on a frame arrival — nothing here ticks. That is the
/// concurrency contract AND what lets `Tools/pacing_harness.swift` compile this
/// exact source instead of a copy that can drift.
nonisolated struct FramePacer: Sendable {
    /// Persisted as `perla.screen.pacing`.
    enum Preference: Int, Sendable, CaseIterable {
        case auto = 0
        case lowestLatency = 1
        case smoothest = 2
    }

    struct Decision: Equatable, Sendable {
        /// false → the shipped latency path: DisplayImmediately, PTS untouched.
        var paced: Bool
        /// Target display time on the renderer's clock (CACurrentMediaTime
        /// domain). Only meaningful when `paced`.
        var displayTime: Double
        /// The PTS→local mapping was re-anchored on this frame.
        var didResync: Bool
    }

    // MARK: - Tuning

    /// WebRTC's jitter filter: J += (|Δarrival − Δpts| − J) / 16.
    static let jitterTaps = 16.0
    /// Engage once jitter eats half a frame interval; disengage only after it
    /// has stayed under a quarter for `disengageDwellSeconds`. The gap between
    /// the two is the hysteresis that stops a borderline path from flapping.
    static let engageFactor = 0.5
    static let disengageFactor = 0.25
    static let disengageDwellSeconds = 3.0
    /// One frame interval of cushion — the smallest buffer that can absorb a
    /// late frame at all, and the most latency we are willing to spend.
    static let targetDelayFrames = 1.0
    /// Past this, an arrival/PTS step is a discontinuity (idle desktop gap,
    /// clock jump, burst after a stall), not jitter.
    static let discontinuitySeconds = 0.200
    /// Drift correction is capped at 2% of the media time each frame covers —
    /// a skew, not a jump. 2% of a 60 fps interval is 0.3 ms per frame.
    static let maxSkew = 0.02
    /// One frame past due is a burst and self-clears — the next on-time
    /// arrival has its full cushion back. Two in a row means the source
    /// cadence itself moved, which no 2% skew will catch up with, so the
    /// mapping re-anchors. Two also bounds how far behind the schedule can
    /// fall before that happens: under one frame interval.
    static let persistentLatenessFrames = 2
    /// Used until a videoConfig names the source rate.
    static let defaultFrameInterval = 1.0 / 60

    // MARK: - State

    var preference: Preference = .auto

    private(set) var jitterSeconds: Double = 0
    /// Auto-mode verdict, independent of `preference` so switching back to
    /// Auto lands on a warm estimate instead of a cold one.
    private(set) var isEngaged = false
    private(set) var frameInterval = FramePacer.defaultFrameInterval

    private var lastArrival: Double?
    private var lastPTS: Double?
    private var calmSince: Double?

    /// PTS→local mapping: displayTime = localAnchor + (pts − ptsAnchor) + offset.
    private var ptsAnchor: Double = 0
    private var localAnchor: Double = 0
    private var offset: Double = 0

    private var pacingActive = false
    private var needsResync = true
    private var latenessRun = 0

    init() {}

    var targetDelay: Double { Self.targetDelayFrames * frameInterval }

    // MARK: - Input

    /// From videoConfig. The frame interval scales every threshold here, so a
    /// 30 fps stream tolerates twice the jitter a 120 fps stream does.
    mutating func setSourceFPS(_ fps: Int) {
        frameInterval = fps > 0 ? 1.0 / Double(min(max(fps, 1), 240)) : Self.defaultFrameInterval
        needsResync = true
    }

    /// Flush / renderer swap / config change: the renderer's queue is gone, so
    /// the mapping must re-anchor on the next frame. The jitter estimate is
    /// knowledge about the network, not about the queue — it survives.
    mutating func reset() {
        lastArrival = nil
        lastPTS = nil
        needsResync = true
        pacingActive = false
        latenessRun = 0
        offset = 0
    }

    // MARK: - Decision

    mutating func decide(arrivalSeconds arrival: Double, ptsSeconds pts: Double) -> Decision {
        let previousPTS = lastPTS
        var discontinuity = needsResync

        if let lastArrival, let lastPTS {
            let dPTS = pts - lastPTS
            let dArrival = arrival - lastArrival
            let step = abs(dArrival - dPTS)
            if dPTS <= 0 || dPTS > Self.discontinuitySeconds || step > Self.discontinuitySeconds {
                discontinuity = true
            } else {
                // Only genuine inter-frame timing feeds the estimator: folding
                // a 60 s idle gap into a 16-tap EWMA would pin the pacer
                // engaged for minutes after the desktop wakes back up.
                jitterSeconds += (step - jitterSeconds) / Self.jitterTaps
            }
        }
        lastArrival = arrival
        lastPTS = pts

        updateEngagement(now: arrival)

        let wantsPacing: Bool
        switch preference {
        case .auto: wantsPacing = isEngaged
        case .lowestLatency: wantsPacing = false
        case .smoothest: wantsPacing = true
        }

        guard wantsPacing else {
            // The mapping is meaningless while the immediate path runs; make
            // sure pacing re-anchors whenever it comes back.
            pacingActive = false
            needsResync = true
            return Decision(paced: false, displayTime: arrival, didResync: false)
        }

        let resync = discontinuity || !pacingActive || latenessRun >= Self.persistentLatenessFrames
        if resync {
            ptsAnchor = pts
            localAnchor = arrival + targetDelay
            offset = 0
            latenessRun = 0
        }
        pacingActive = true
        needsResync = false

        let displayTime = localAnchor + (pts - ptsAnchor) + offset

        if !resync, let previousPTS {
            // Positive error = the cushion has eroded (frames arriving slower
            // than their PTS cadence, buffer emptying). Correct by sliding the
            // mapping, never by jumping it: a jump is a visible hitch, a 2%
            // skew is not.
            let error = targetDelay - (displayTime - arrival)
            let maxStep = Self.maxSkew * max(0, pts - previousPTS)
            offset += min(max(error, -maxStep), maxStep)
            latenessRun = error > frameInterval ? latenessRun + 1 : 0
        }

        return Decision(paced: true, displayTime: displayTime, didResync: resync)
    }

    // MARK: - Internals

    private mutating func updateEngagement(now: Double) {
        if isEngaged {
            guard jitterSeconds < Self.disengageFactor * frameInterval else {
                calmSince = nil
                return
            }
            let since = calmSince ?? now
            calmSince = since
            if now - since >= Self.disengageDwellSeconds {
                isEngaged = false
                calmSince = nil
            }
        } else if jitterSeconds > Self.engageFactor * frameInterval {
            isEngaged = true
            calmSince = nil
        }
    }
}
#endif
