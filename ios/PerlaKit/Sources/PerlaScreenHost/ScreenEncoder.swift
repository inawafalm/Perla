import Foundation
import VideoToolbox
import CoreMedia
import QuartzCore

/// HEVC low-latency encoder for one screen stream. Input arrives on the
/// capture queue; VideoToolbox invokes the output handler on its own thread —
/// all mutable state is behind `lock`.
///
/// Output is the complete `videoFrame` wire payload (12-byte header + AVCC
/// access unit exactly as VT emits it) plus `videoConfig` re-emitted on every
/// format change, so the session layer only frames and sends.
nonisolated final class ScreenEncoder: @unchecked Sendable {
    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var configSeq = 0
    private var currentConfig: PerlaLink.VideoConfig?
    private var lastFormat: CMFormatDescription?
    private var basePTS: CMTime?
    private var lastForcedKeyframeSeconds: Double = -1
    private var pendingForceKeyframe = false
    private var pendingDiscontinuity = false
    private var width = 0
    private var height = 0
    private var fps = 60
    private var bitrateMbps = 60
    private var maxQP: Int?
    /// EMA of encode-call → output-callback latency, for the stats HUD.
    private var encodeMsEMA: Double = 0

    var averageEncodeMs: Double {
        lock.lock(); defer { lock.unlock() }
        return encodeMsEMA
    }

    /// Both fire on VideoToolbox's output thread.
    var onVideoConfig: ((PerlaLink.VideoConfig) -> Void)?
    var onEncodedFrame: ((_ payload: Data, _ isKeyframe: Bool) -> Void)?

    func prepare(width: Int, height: Int, fps: Int, bitrateMbps: Int, maxQP: Int? = nil) throws {
        lock.lock()
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateMbps = bitrateMbps
        self.maxQP = maxQP
        let old: VTCompressionSession?
        do {
            old = try rebuildSessionLocked()
        } catch {
            lock.unlock()
            throw error
        }
        lock.unlock()
        if let old { VTCompressionSessionInvalidate(old) }  // outside the lock — see invalidate()
    }

    func invalidate() {
        lock.lock()
        let s = session
        session = nil
        currentConfig = nil
        lastFormat = nil
        basePTS = nil
        lock.unlock()
        // NEVER hold `lock` across Invalidate: it waits for in-flight output
        // callbacks, and those callbacks take `lock` (EMA + format checks) —
        // holding it deadlocks the compression queue. This froze the app on
        // every mid-stream restart (the bolt toggle).
        if let s { VTCompressionSessionInvalidate(s) }
    }

    var videoConfig: PerlaLink.VideoConfig? {
        lock.lock(); defer { lock.unlock() }
        return currentConfig
    }

    /// Rate-limited to one forced IDR per second of PTS (keyframeRequest
    /// storms from a flapping client must not tank quality).
    func requestKeyframe() {
        lock.lock(); defer { lock.unlock() }
        pendingForceKeyframe = true
    }

    /// Attach path only: bypasses the rate limiter once. A fresh viewer MUST
    /// get an IDR even if one was forced within the last second — otherwise
    /// the replayed frame goes out as an undecodable delta and the viewer
    /// stares at black until the next natural change.
    func forceKeyframeNow() {
        lock.lock(); defer { lock.unlock() }
        pendingForceKeyframe = true
        lastForcedKeyframeSeconds = -1
    }

    /// The frame after a drop must be an IDR (P-frames referencing dropped
    /// frames are garbage to the decoder) and carries the discontinuity bit.
    func noteDroppedFrame() {
        lock.lock(); defer { lock.unlock() }
        pendingForceKeyframe = true
        pendingDiscontinuity = true
    }

    func updateBitrate(mbps: Int) {
        lock.lock(); defer { lock.unlock() }
        bitrateMbps = mbps
        guard let s = session else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate,
                             value: (mbps * 1_000_000) as CFNumber)
    }

    /// Worst-case frame QP ceiling, nil = let the rate controller decide.
    /// Mirrors `updateBitrate`: a live property write, no session rebuild.
    ///
    /// Unlike every other optional VT property, this one CANNOT be cleared by
    /// writing kCFNull or nil — both return paramErr (-50) and leave the
    /// previous clamp in force. `-1` is the real "no clamp" value: it is what
    /// the property reads back on a fresh session, and a session set to 40 and
    /// then back to -1 encodes byte-identically to one that was never clamped
    /// (probe, 2026-08-11). 51 is NOT equivalent — despite being the maximum
    /// legal HEVC QP it still changes the encoder's frame-drop behavior.
    ///
    /// Unlike DataRateLimits below, MaxAllowedFrameQP was probed against this
    /// exact session configuration (low-latency RC, forced keyframes, live
    /// bitrate and ExpectedFrameRate updates, thousands of frames) with no
    /// crash and noErr throughout.
    func updateMaxQP(_ qp: Int?) {
        lock.lock(); defer { lock.unlock() }
        // Flag-off and steady-state both land here with no change — never
        // touch the session for a no-op.
        guard qp != maxQP else { return }
        maxQP = qp
        guard let s = session else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxAllowedFrameQP,
                             value: (qp ?? Self.noQPClamp) as CFNumber)
    }

    /// VideoToolbox's own "unclamped" value for MaxAllowedFrameQP.
    private static let noQPClamp = -1

    // DO NOT set kVTCompressionPropertyKey_DataRateLimits on this session:
    // it is incompatible with EnableLowLatencyRateControl — the low-latency
    // rate controller corrupts its own state and SIGABRTs in
    // VCPRateControlSessionBeforeEmitEncodedFrame ("pointer being freed was
    // not allocated") on the FIRST encoded frame (crash 2026-08-11). The
    // low-latency RC manages burst behavior itself; keyframe spikes are
    // absorbed by the send gate instead.

    func updateExpectedFPS(_ fps: Int) {
        lock.lock(); defer { lock.unlock() }
        self.fps = fps
        guard let s = session else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate,
                             value: fps as CFNumber)
    }

    func encode(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        lock.lock()
        guard let session else { lock.unlock(); return }

        // Dimension change (display mode switch mid-stream) → rebuild.
        let bufW = CVPixelBufferGetWidth(pixelBuffer)
        let bufH = CVPixelBufferGetHeight(pixelBuffer)
        if bufW != width || bufH != height {
            width = bufW
            height = bufH
            var old: VTCompressionSession?
            do {
                old = try rebuildSessionLocked()
            } catch {
                lock.unlock()
                return
            }
            guard let rebuilt = self.session else {
                lock.unlock()
                if let old { VTCompressionSessionInvalidate(old) }
                return
            }
            encodeLocked(rebuilt, pixelBuffer, sampleBuffer)  // exits unlocked
            if let old { VTCompressionSessionInvalidate(old) }  // outside the lock
            return
        }
        encodeLocked(session, pixelBuffer, sampleBuffer)
    }

    /// Enters with lock held; exits unlocked.
    private func encodeLocked(_ session: VTCompressionSession, _ pixelBuffer: CVPixelBuffer, _ sampleBuffer: CMSampleBuffer) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if basePTS == nil { basePTS = pts }
        let seconds = CMTimeSubtract(pts, basePTS ?? pts).seconds
        let ptsMicros = UInt64(max(seconds, 0) * 1_000_000)

        var force = false
        if pendingForceKeyframe, seconds - lastForcedKeyframeSeconds >= 1.0 || lastForcedKeyframeSeconds < 0 {
            force = true
            pendingForceKeyframe = false
            lastForcedKeyframeSeconds = seconds
        }
        let discontinuity = pendingDiscontinuity
        if force { pendingDiscontinuity = false }
        let seq = UInt8(configSeq & 0xFF)
        lock.unlock()

        let frameProps: CFDictionary? = force
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary
            : nil

        let encodeStart = CACurrentMediaTime()
        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: frameProps,
            infoFlagsOut: nil
        ) { [weak self] status, _, encoded in
            guard let self, status == noErr, let encoded else { return }
            let ms = (CACurrentMediaTime() - encodeStart) * 1000
            self.lock.lock()
            self.encodeMsEMA = self.encodeMsEMA == 0 ? ms : self.encodeMsEMA * 0.9 + ms * 0.1
            self.lock.unlock()
            self.emit(encoded, ptsMicros: ptsMicros, configSeq: seq, discontinuity: discontinuity && force)
        }
    }

    private func emit(_ encoded: CMSampleBuffer, ptsMicros: UInt64, configSeq: UInt8, discontinuity: Bool) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(encoded) else { return }

        // Parameter sets: emit videoConfig on first output / format change.
        if let format = CMSampleBufferGetFormatDescription(encoded) {
            let changed: Bool = {
                lock.lock(); defer { lock.unlock() }
                if let last = lastFormat, CMFormatDescriptionEqual(last, otherFormatDescription: format) {
                    return false
                }
                lastFormat = format
                return true
            }()
            if changed, let config = extractConfig(from: format) {
                onVideoConfig?(config)
            }
        }

        let isKeyframe: Bool = {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(encoded, createIfNecessary: false)
                as? [[CFString: Any]] else { return true }
            let notSync = attachments.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            return !notSync
        }()

        let length = CMBlockBufferGetDataLength(dataBuffer)
        var flags: UInt8 = 0
        if isKeyframe { flags |= PerlaLink.VideoFrameHeader.flagKeyframe }
        if discontinuity { flags |= PerlaLink.VideoFrameHeader.flagDiscontinuity }

        var payload = Data(count: PerlaLink.VideoFrameHeader.size + length)
        payload[0] = flags
        payload[1] = configSeq
        // bytes 2-3 reserved, already zero
        var pts = ptsMicros.bigEndian
        withUnsafeBytes(of: &pts) { src in
            payload.replaceSubrange(4..<12, with: src)
        }
        let copyStatus = payload.withUnsafeMutableBytes { dst -> OSStatus in
            guard let base = dst.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(
                dataBuffer,
                atOffset: 0,
                dataLength: length,
                destination: base + PerlaLink.VideoFrameHeader.size
            )
        }
        guard copyStatus == noErr else { return }
        onEncodedFrame?(payload, isKeyframe)
    }

    private func extractConfig(from format: CMFormatDescription) -> PerlaLink.VideoConfig? {
        func parameterSet(_ index: Int) -> Data? {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format, parameterSetIndex: index,
                parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, let ptr else { return nil }
            return Data(bytes: ptr, count: size)
        }
        guard let vps = parameterSet(0), let sps = parameterSet(1), let pps = parameterSet(2) else {
            return nil
        }
        lock.lock()
        configSeq += 1
        let config = PerlaLink.VideoConfig(
            seq: configSeq,
            codec: "hevc",
            pixelWidth: width,
            pixelHeight: height,
            fps: fps,
            nalLengthSize: 4,
            vps: vps, sps: sps, pps: pps
        )
        currentConfig = config
        lock.unlock()
        return config
    }

    /// Returns the replaced session; the CALLER must invalidate it AFTER
    /// releasing `lock` (Invalidate waits for callbacks that take `lock`).
    private func rebuildSessionLocked() throws -> VTCompressionSession? {
        let old = session
        session = nil
        lastFormat = nil

        var newSession: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue!] as CFDictionary
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: spec,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &newSession
        )
        guard status == noErr, let s = newSession else {
            throw NSError(domain: "PerlaScreen", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "VTCompressionSessionCreate failed (\(status))"])
        }

        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 1 as CFNumber)
        // Keyframes are demand-only: attach/drop/recovery force them.
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 100_000 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: (bitrateMbps * 1_000_000) as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        // Sessions rebuild on every dimension change (a scale rung, a display
        // mode switch), so the clamp has to be re-applied or a ladder step
        // down would silently drop it. Skipped entirely when unclamped: a
        // fresh session already reads -1, so writing it would be the only QP
        // property call in the default (flag-off) configuration.
        if let maxQP {
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxAllowedFrameQP,
                                 value: maxQP as CFNumber)
        }
        // Colorimetry MUST be stated here or it never reaches the iPad. VT
        // does NOT propagate the source CVPixelBuffer's color attachments into
        // the HEVC VUI; with these three unset the SPS carries no
        // colour_description at all, and the iPad rebuilds its format
        // description from VPS/SPS/PPS alone
        // (CMVideoFormatDescriptionCreateFromHEVCParameterSets, extensions:
        // nil) — so it would guess. Setting them writes colour_description
        // into the SPS, which survives that rebuild verbatim. Values match
        // what ScreenStreamer pins the capture to: sRGB primaries (== 709),
        // the sRGB transfer the desktop pixels are actually encoded with, and
        // the 709 matrix used for the 420v conversion.
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ColorPrimaries,
                             value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_TransferFunction,
                             value: kCVImageBufferTransferFunction_sRGB)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_YCbCrMatrix,
                             value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTCompressionSessionPrepareToEncodeFrames(s)

        session = s
        // Fresh session must open on an IDR with fresh parameter sets.
        pendingForceKeyframe = true
        lastForcedKeyframeSeconds = -1
        return old
    }
}
