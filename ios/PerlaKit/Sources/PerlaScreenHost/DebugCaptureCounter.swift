#if DEBUG
import Foundation

/// Counting sink for the capture self-test. Wire frames arrive on
/// VideoToolbox's output thread; counters behind a lock.
nonisolated final class DebugCaptureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var keyframes = 0
    private var configs = 0
    private var bytes = 0

    func record(_ wireFrame: Data) {
        // Wire layout: [4B len][1B type][payload]; videoFrame payload starts
        // with the flags byte.
        guard wireFrame.count > 5 else { return }
        lock.lock(); defer { lock.unlock() }
        let type = wireFrame[4]
        if type == PerlaLink.FrameType.videoConfig.rawValue {
            configs += 1
        } else if type == PerlaLink.FrameType.videoFrame.rawValue {
            frames += 1
            bytes += wireFrame.count
            if wireFrame[5] & PerlaLink.VideoFrameHeader.flagKeyframe != 0 {
                keyframes += 1
            }
        }
    }

    func summary(seconds: Double, display: PerlaLink.ScreenDisplayInfo) -> String {
        lock.lock(); defer { lock.unlock() }
        let fps = Double(frames) / seconds
        let mbps = Double(bytes) * 8 / seconds / 1_000_000
        return String(
            format: "%dx%d · %.0f fps · %.1f Mb/s · %d key · %d cfg",
            display.pixelWidth, display.pixelHeight, fps, mbps, keyframes, configs
        )
    }
}
#endif
