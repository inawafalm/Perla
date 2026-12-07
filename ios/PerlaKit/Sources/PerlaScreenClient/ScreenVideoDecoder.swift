#if os(iOS)
import Foundation
import AVFoundation
import CoreMedia
import QuartzCore

/// HEVC decode-to-display via AVSampleBufferVideoRenderer (the display
/// layer's sampleBufferRenderer — hardware decode + compositing in one
/// object, no VT session, no pixel round-trip through app memory).
///
/// Two render modes, chosen per frame by `FramePacer`:
///
/// - **Immediate** (the shipped latency guarantee): every sample carries
///   DisplayImmediately, so the renderer bypasses timebase scheduling and
///   shows each frame as soon as it decodes. Display cadence == arrival
///   cadence, which is optimal on a clean path and judder on a jittery one.
/// - **Paced**: no DisplayImmediately; the sample's PTS is rewritten to the
///   pacer's target display time and the renderer schedules it. The mechanism
///   is the DEFAULT timebase: with no `controlTimebase` and no
///   AVSampleBufferRenderSynchronizer, AVSampleBufferDisplayLayer documents
///   that timestamps are interpreted "according to the host time clock
///   (mach_absolute_time … this is the same as Core Animation's
///   CACurrentMediaTime)", and the renderer's read-only `timebase` measures
///   rate 1.0 against that clock. So a CACurrentMediaTime-domain PTS schedules
///   a frame with no timebase mutation at all — which matters, because
///   `AVSampleBufferVideoRenderer.timebase` is read-only and the documented
///   way to drive it (a render synchronizer) starts at rate 0 and would need
///   its own start/stop lifecycle to avoid freezing an idle desktop.
///
/// Frames arriving before the config or the renderer are DROPPED — stale
/// video is worthless; the controller requests a keyframe once both exist.
///
/// Touched from the video queue (config/frames) and the main actor
/// (renderer attach, flush, pacing pref) — mutable state behind `lock`.
nonisolated final class ScreenVideoDecoder: @unchecked Sendable {
    struct Stats: Equatable, Sendable {
        var fps: Double = 0
        var mbps: Double = 0
        var frames: Int = 0
        var pixelSize: CGSize = .zero
        /// Effective render mode of the most recent frame (HUD).
        var paced: Bool = false
        /// Pacer's jitter estimate, the input to the Auto decision (HUD).
        var jitterMs: Double = 0
    }

    private let lock = NSLock()
    private var renderer: AVSampleBufferVideoRenderer?
    private var formatDesc: CMVideoFormatDescription?
    private var configSeq: UInt8 = 0
    /// After config/flush/reconnect: drop deltas until an IDR arrives
    /// (P-frames without their reference are decoder poison).
    private var waitingForKeyframe = true
    private var consecutiveFailures = 0
    private var pacer = FramePacer()

    // Stats window (1 s sliding, published at most ~2 Hz by the caller).
    private var windowStart: UInt64 = 0
    private var windowFrames = 0
    private var windowBytes = 0
    private var lastStats = Stats()

    /// Fired on the video queue after repeated enqueue/renderer failures —
    /// controller flushes + requests a keyframe (3× → full reconnect).
    var onDecodeFailure: ((_ consecutive: Int) -> Void)?
    /// Fired (≤1/s, video queue) while deltas are being discarded waiting
    /// for an IDR — the self-heal nag so a stuck picture never waits on the
    /// Mac's screen to change or luck to deliver a keyframe.
    var onNeedKeyframe: (() -> Void)?
    private var lastKeyframeNag: TimeInterval = 0

    func attach(renderer newRenderer: AVSampleBufferVideoRenderer) {
        lock.lock()
        renderer = newRenderer
        waitingForKeyframe = true
        pacer.reset()
        lock.unlock()
    }

    /// Client-only knob (`perla.screen.pacing`) — no stream restart, no
    /// renegotiation with the Mac. Takes effect on the next frame.
    func setPacingPreference(_ preference: FramePacer.Preference) {
        lock.lock()
        pacer.preference = preference
        lock.unlock()
    }

    func apply(config: PerlaLink.VideoConfig) {
        var desc: CMVideoFormatDescription?
        let status: OSStatus = config.vps.withUnsafeBytes { vps in
            config.sps.withUnsafeBytes { sps in
                config.pps.withUnsafeBytes { pps in
                    let sets: [UnsafePointer<UInt8>] = [
                        vps.bindMemory(to: UInt8.self).baseAddress!,
                        sps.bindMemory(to: UInt8.self).baseAddress!,
                        pps.bindMemory(to: UInt8.self).baseAddress!,
                    ]
                    let sizes = [config.vps.count, config.sps.count, config.pps.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: nil,
                        parameterSetCount: 3,
                        parameterSetPointers: sets,
                        parameterSetSizes: sizes,
                        nalUnitHeaderLength: Int32(config.nalLengthSize),
                        extensions: nil,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        guard status == noErr, let desc else { return }

        lock.lock()
        formatDesc = desc
        configSeq = UInt8(config.seq & 0xFF)
        waitingForKeyframe = true
        pacer.setSourceFPS(config.fps)
        pacer.reset()
        lastStats.pixelSize = CGSize(width: config.pixelWidth, height: config.pixelHeight)
        let r = renderer
        lock.unlock()
        r?.flush()
    }

    func enqueue(flags: UInt8, configSeq seq: UInt8, ptsMicros: UInt64, payload: Data) {
        lock.lock()
        guard let formatDesc, let renderer, seq == configSeq else {
            lock.unlock()
            return
        }
        let isKeyframe = flags & PerlaLink.VideoFrameHeader.flagKeyframe != 0
        if waitingForKeyframe {
            guard isKeyframe else {
                let now = CACurrentMediaTime()
                let nag = now - lastKeyframeNag >= 1.0
                if nag { lastKeyframeNag = now }
                lock.unlock()
                if nag { onNeedKeyframe?() }
                return
            }
            waitingForKeyframe = false
        }
        // Same critical section as the keyframe gate — discarded deltas must
        // never reach the pacer: they are not displayed, so they carry no
        // timing information, and the gap they leave would read as jitter.
        let decision = pacer.decide(
            arrivalSeconds: CACurrentMediaTime(),
            ptsSeconds: Double(ptsMicros) / 1_000_000
        )
        lock.unlock()

        guard let sample = makeSampleBuffer(
            payload: payload, formatDesc: formatDesc, ptsMicros: ptsMicros, decision: decision
        ) else {
            noteFailure()
            return
        }
        if renderer.status == .failed {
            noteFailure()
            return
        }
        renderer.enqueue(sample)
        lock.lock()
        consecutiveFailures = 0
        accumulateStatsLocked(bytes: payload.count, ptsMicros: ptsMicros, decision: decision)
        lock.unlock()
    }

    /// Called by the controller after a decode failure or on foreground
    /// (requiresFlushToResumeDecoding).
    func flush() {
        lock.lock()
        waitingForKeyframe = true
        // The renderer just dropped everything that was scheduled, so the
        // mapping has nothing left to be continuous with; the IDR that
        // restarts the picture must land now, not in a stale schedule slot.
        pacer.reset()
        let r = renderer
        lock.unlock()
        r?.flush()
    }

    var requiresFlushToResume: Bool {
        lock.lock(); defer { lock.unlock() }
        return renderer?.requiresFlushToResumeDecoding ?? false
    }

    func currentStats() -> Stats {
        lock.lock(); defer { lock.unlock() }
        return lastStats
    }

    func teardown() {
        lock.lock()
        let r = renderer
        renderer = nil
        formatDesc = nil
        waitingForKeyframe = true
        consecutiveFailures = 0
        // Whole pacer, not reset(): jitter/hysteresis are per-session state and
        // must not outlive shutdown. Only the user's preference is restored,
        // since it is a pref, not session state.
        let preference = pacer.preference
        pacer = FramePacer()
        pacer.preference = preference
        lock.unlock()
        r?.flush()
    }

    // MARK: - Internals

    private func noteFailure() {
        lock.lock()
        consecutiveFailures += 1
        waitingForKeyframe = true
        pacer.reset()
        let n = consecutiveFailures
        lock.unlock()
        onDecodeFailure?(n)
    }

    private func accumulateStatsLocked(bytes: Int, ptsMicros: UInt64, decision: FramePacer.Decision) {
        if windowStart == 0 { windowStart = ptsMicros }
        windowFrames += 1
        windowBytes += bytes
        lastStats.frames += 1
        lastStats.paced = decision.paced
        lastStats.jitterMs = pacer.jitterSeconds * 1000
        let elapsed = Double(ptsMicros &- windowStart) / 1_000_000
        if elapsed >= 1.0 {
            lastStats.fps = Double(windowFrames) / elapsed
            lastStats.mbps = Double(windowBytes) * 8 / elapsed / 1_000_000
            windowStart = ptsMicros
            windowFrames = 0
            windowBytes = 0
        }
    }

    private func makeSampleBuffer(
        payload: Data,
        formatDesc: CMVideoFormatDescription,
        ptsMicros: UInt64,
        decision: FramePacer.Decision
    ) -> CMSampleBuffer? {
        // Zero-copy: the block buffer borrows the NSData's bytes and the
        // custom block source's FreeBlock releases the retain. `payload` is a
        // fresh compact Data from the unframer, so the NSData bridge is free.
        let nsData = payload as NSData
        var source = CMBlockBufferCustomBlockSource(
            version: kCMBlockBufferCustomBlockSourceVersion,
            AllocateBlock: nil,
            FreeBlock: { refCon, _, _ in
                guard let refCon else { return }
                Unmanaged<NSData>.fromOpaque(refCon).release()
            },
            refCon: Unmanaged.passRetained(nsData).toOpaque()
        )
        var blockBuffer: CMBlockBuffer?
        let bbStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: UnsafeMutableRawPointer(mutating: nsData.bytes),
            blockLength: nsData.length,
            blockAllocator: kCFAllocatorNull,
            customBlockSource: &source,
            offsetToData: 0,
            dataLength: nsData.length,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard bbStatus == kCMBlockBufferNoErr, let blockBuffer else {
            // Creation failed → FreeBlock was not called; drop the retain here.
            Unmanaged<NSData>.fromOpaque(source.refCon!).release()
            return nil
        }

        // Paced: the PTS IS the schedule — the renderer reads it on the host
        // clock. Immediate: the source stamp, which DisplayImmediately ignores
        // anyway, kept as-is so the shipped path is untouched.
        let pts: CMTime = decision.paced
            ? CMTime(value: CMTimeValue((decision.displayTime * 1_000_000).rounded()), timescale: 1_000_000)
            : CMTime(value: CMTimeValue(ptsMicros), timescale: 1_000_000)
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleSize = nsData.length
        var sample: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sample
        )
        guard sbStatus == noErr, let sample else { return nil }

        // Render on decode, no timebase scheduling — this is the latency win.
        // Its absence is also what makes the paced mode work, and what makes
        // leaving paced mode seamless: DisplayImmediately "replac[es] all
        // previously enqueued images regardless of their timestamps", so
        // samples still scheduled from the paced run are superseded and the
        // queue drains with no flush and no visible seam.
        if !decision.paced,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}
#endif
