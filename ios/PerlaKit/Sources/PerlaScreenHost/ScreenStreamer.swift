import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit
import CoreMedia

nonisolated enum ScreenError: Error, LocalizedError {
    case permissionMissing
    case displayNotFound

    var errorDescription: String? {
        switch self {
        case .permissionMissing:
            return "screen recording permission not granted on the Mac"
        case .displayNotFound:
            return "display not found — was it unplugged?"
        }
    }
}

/// Display enumeration for the screenQuery probe.
nonisolated enum ScreenDisplays {
    /// Enumerates via CoreGraphics + NSScreen, NOT SCShareableContent —
    /// deliberately: SCK enumeration requires the Screen Recording TCC grant,
    /// but the probe must answer before permission exists so the iPad can
    /// show the row and surface "grant it on the Mac" at start time instead.
    @MainActor
    static func list() -> [PerlaLink.ScreenDisplayInfo] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }

        let screensByID: [CGDirectDisplayID: NSScreen] = NSScreen.screens.reduce(into: [:]) { acc, screen in
            if let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                acc[CGDirectDisplayID(n.uint32Value)] = screen
            }
        }

        // The Adapt screen is an implementation detail, not a display to pick.
        let adaptScreen = AdaptScreen.displayID
        return ids.prefix(Int(count)).filter { $0 != adaptScreen }.map { id in
            let mode = CGDisplayCopyDisplayMode(id)
            let screen = screensByID[id]
            return PerlaLink.ScreenDisplayInfo(
                id: id,
                name: id == VirtualScreen.displayID ? VirtualScreen.name : screen?.localizedName ?? "Display \(id)",
                pixelWidth: mode?.pixelWidth ?? Int(CGDisplayPixelsWide(id)),
                pixelHeight: mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(id)),
                refreshHz: screen?.maximumFramesPerSecond ?? Int(mode?.refreshRate ?? 60),
                isMain: CGDisplayIsMain(id) != 0
            )
        }
    }
}

/// SCStream wrapper: captures one display at native pixels and the display's
/// max refresh, delivering complete frames on a dedicated queue. Pull-model:
/// an idle desktop delivers no frames, so idle CPU is ~zero for free.
nonisolated final class ScreenStreamer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let captureQueue = DispatchQueue(label: "perla.screen.capture", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "perla.screen.audio", qos: .userInteractive)
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var configuration: SCStreamConfiguration?
    private(set) var pixelWidth = 0
    private(set) var pixelHeight = 0

    /// SCShareableContent enumeration costs 1–3 s cold — the single biggest
    /// chunk of time-to-first-picture. Prefetched when the host starts and
    /// refreshed after each use, so screenStart normally skips it entirely.
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedContent: SCShareableContent?

    static func prefetchShareableContent() {
        Task.detached(priority: .utility) {
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let content else { return }
            store(content)
        }
    }

    /// Not async, so the lock is never held across a suspension.
    private static func store(_ content: SCShareableContent) {
        cacheLock.withLock { cachedContent = content }
    }

    private static func takeCachedContent() -> SCShareableContent? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cachedContent
    }
    /// Latest captured frame, retained so an attach on a STATIC desktop can
    /// paint immediately — SCK is pull-model and delivers nothing until the
    /// screen changes, so without this a viewer that attaches while nothing
    /// moves stares at black forever. captureQueue-confined; one buffer out
    /// of SCK's queueDepth-3 pool.
    private var lastFrame: CMSampleBuffer?

    /// Called on captureQueue with frames whose status is .complete.
    var onFrame: ((CMSampleBuffer) -> Void)?
    /// The Mac's sound, on the audio queue, while `capturesAudio`.
    var onAudio: ((CMSampleBuffer) -> Void)?
    private var capturesAudio = false
    /// Capture died out from under us (display unplug, SCK failure).
    var onStopped: ((Error?) -> Void)?

    private var showsCursor = true
    private var capturedDisplayID: CGDirectDisplayID = 0
    /// The long edge the ladder's scale is relative to: the display the session
    /// started on, even when a window took the capture to a larger one.
    private var longEdgeAtScaleOne: Double = 0
    /// Adapt: the captured part of the display, in display-local points.
    private var region: CGRect?

    func start(displayID: CGDirectDisplayID, fps: Int, scale: Double = 1.0, showsCursor: Bool = true, audio: Bool = false) async throws {
        self.showsCursor = showsCursor
        capturesAudio = audio
        capturedDisplayID = displayID
        let startMode = CGDisplayCopyDisplayMode(displayID)
        longEdgeAtScaleOne = Double(max(startMode?.pixelWidth ?? 0, startMode?.pixelHeight ?? 0))
        // Cached content first (prefetched at host start — saves 1–3 s);
        // fall through to a live fetch only when the display isn't in it
        // (fresh plug-in, stale cache).
        var display = Self.takeCachedContent()?.displays.first { $0.displayID == displayID }
        if display == nil { display = try await Self.findDisplay(displayID) }
        // Refresh for the NEXT session while this one runs.
        Self.prefetchShareableContent()
        guard let display else {
            throw ScreenError.displayNotFound
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        // Bi-planar YUV: skips the RGB→YUV conversion inside VideoToolbox.
        let config = makeConfiguration(displayID: displayID, fps: fps, scale: scale)

        self.filter = filter
        self.configuration = config
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        // Always there, so sound can be turned on without restarting capture.
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        try await stream.startCapture()
        self.stream = stream
    }

    /// A display that just woke or was just created can take a moment to appear.
    private static func findDisplay(_ displayID: CGDirectDisplayID) async throws -> SCDisplay? {
        for attempt in 0..<6 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(300)) }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if let display = content.displays.first(where: { $0.displayID == displayID }) { return display }
        }
        return nil
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        captureQueue.async { [weak self] in self?.lastFrame = nil }
        try? await stream.stopCapture()
    }

    /// Re-delivers the newest captured frame through the normal onFrame path.
    /// Called on attach and keyframe request so a static screen still yields
    /// the IDR the decoder is waiting for. When NO frame has arrived yet
    /// (SCStream just started, desktop static), falls back to a one-shot
    /// SCScreenshotManager grab (~100 ms) — without this, the first picture
    /// waits for the Mac's screen to change on its own.
    func replayLastFrame() {
        captureQueue.async { [weak self] in
            guard let self else { return }
            if let frame = self.lastFrame {
                self.onFrame?(frame)
                return
            }
            guard let filter = self.filter, let config = self.configuration else { return }
            // Screenshots don't support the stream's YUV '420v' format — the
            // grab silently failed and the first picture waited for screen
            // motion again. BGRA copy; VT converts the one-off frame fine.
            let shot = SCStreamConfiguration()
            shot.width = config.width
            shot.height = config.height
            shot.pixelFormat = kCVPixelFormatType_32BGRA
            shot.showsCursor = config.showsCursor
            Self.applyColorSpace(shot)
            Task { [weak self] in
                guard let captured = try? await SCScreenshotManager.captureSampleBuffer(
                    contentFilter: filter, configuration: shot
                ) else { return }
                // A finished sample buffer isn't changed again, so handing it to the capture queue is safe.
                nonisolated(unsafe) let buffer = captured
                self?.captureQueue.async {
                    guard let self else { return }
                    // A live frame may have raced us in — newest wins.
                    if self.lastFrame == nil { self.lastFrame = buffer }
                    self.onFrame?(self.lastFrame ?? buffer)
                }
            }
        }
    }

    /// The Mac's sound on or off, without restarting capture.
    func setAudio(_ on: Bool) async {
        guard capturesAudio != on else { return }
        capturesAudio = on
        guard let stream, let config = configuration else { return }
        Self.applyAudio(config, on: on)
        try? await stream.updateConfiguration(config)
    }

    private static func applyAudio(_ config: SCStreamConfiguration, on: Bool) {
        config.capturesAudio = on
        config.sampleRate = Int(ScreenAudioEncoder.sampleRate)
        config.channelCount = 2
        // Perla's own sounds aren't the Mac's.
        config.excludesCurrentProcessAudio = true
    }

    /// Adaptation ladder: live fps/resolution change without restarting
    /// capture. New dimensions flow into the encoder via its
    /// rebuild-on-dimension-change path on the next frame.
    func update(displayID: CGDirectDisplayID, fps: Int, scale: Double) async {
        guard let stream else { return }
        let config = makeConfiguration(displayID: displayID, fps: fps, scale: scale)
        self.configuration = config
        try? await stream.updateConfiguration(config)
    }

    /// Captures only `region` (display-local points), or the whole display
    /// when nil. Used by Adapt to stream a single window, which may be on
    /// another display than the last one: the stream follows it.
    func setRegion(_ region: CGRect?, displayID: CGDirectDisplayID, fps: Int, scale: Double) async {
        self.region = region
        if displayID != capturedDisplayID, let stream,
           let display = try? await Self.findDisplay(displayID) {
            let filter = SCContentFilter(display: display, excludingWindows: [])
            self.filter = filter
            capturedDisplayID = displayID
            try? await stream.updateContentFilter(filter)
        }
        // The retained frame has the old size; a fresh one replaces it.
        captureQueue.sync { lastFrame = nil }
        await update(displayID: displayID, fps: fps, scale: scale)
        replayLastFrame()
    }

    /// Encoders want even dimensions: native pixels scaled by the adaptation
    /// ladder's resolution rung. A region is captured at native pixels as long
    /// as its long edge stays within the rung's.
    private func makeConfiguration(displayID: CGDirectDisplayID, fps: Int, scale: Double) -> SCStreamConfiguration {
        let mode = CGDisplayCopyDisplayMode(displayID)
        let bounds = CGDisplayBounds(displayID)
        let nativeW = Double(mode?.pixelWidth ?? Int(bounds.width))
        let nativeH = Double(mode?.pixelHeight ?? Int(bounds.height))
        let config = SCStreamConfiguration()
        var w = nativeW * scale, h = nativeH * scale
        if let region, bounds.width > 0 {
            let pixelsPerPoint = nativeW / bounds.width
            let regionW = region.width * pixelsPerPoint, regionH = region.height * pixelsPerPoint
            let limit = (longEdgeAtScaleOne > 0 ? longEdgeAtScaleOne : max(nativeW, nativeH)) * scale
            let fit = min(1, limit / max(regionW, regionH, 1))
            w = regionW * fit
            h = regionH * fit
            config.sourceRect = region
        }
        pixelWidth = max(Int(w) & ~1, 2)
        pixelHeight = max(Int(h) & ~1, 2)
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(fps, 1)))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 3
        config.showsCursor = showsCursor
        Self.applyColorSpace(config)
        Self.applyAudio(config, on: capturesAudio)
        return config
    }

    /// Pins capture to sRGB primaries + the BT.709 YCbCr matrix, which is
    /// exactly what ScreenEncoder tags the bitstream with.
    ///
    /// SCK's default is "same color space as the display" — Display P3 on
    /// every modern Mac — while the HEVC the iPad receives is tagged 709/sRGB.
    /// Wide-gamut pixels rendered through a 709 tag are the classic
    /// screen-share saturation mismatch, and the encoder is the side that
    /// cannot follow the Mac's display (the tag is baked into the SPS at
    /// session build, the display can change under us). So the capture side
    /// converts instead: one GPU colorspace conversion inside the compositor,
    /// no cost in the pipeline, and both ends agree.
    private static func applyColorSpace(_ config: SCStreamConfiguration) {
        config.colorSpaceName = CGColorSpace.sRGB
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            if capturesAudio, sampleBuffer.isValid { onAudio?(sampleBuffer) }
            return
        }
        guard type == .screen, sampleBuffer.isValid else { return }
        // SCK also delivers idle/status buffers; only .complete carries pixels.
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let statusRaw = attachments.first?[.status] as? Int,
            SCFrameStatus(rawValue: statusRaw) == .complete
        else { return }
        lastFrame = sampleBuffer  // retained even pre-attach — see replayLastFrame
        onFrame?(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        onStopped?(error)
    }
}
