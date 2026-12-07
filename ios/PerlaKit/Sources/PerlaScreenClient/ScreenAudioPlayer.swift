#if os(iOS)
import AVFoundation

/// Plays the Mac's sound from the screen stream: each Opus packet (20 ms of 48 kHz stereo)
/// decoded and queued on a player node. It starts once 60 ms are queued, so small gaps in
/// arrival don't click, and drops packets rather than fall more than a quarter second behind
/// the picture.
///
/// @unchecked Sendable: `play` runs on the stream's video queue, `stop` anywhere; the shared
/// counters are under `lock`, and AVAudioEngine and the player node are thread-safe for this.
nonisolated final class ScreenAudioPlayer: @unchecked Sendable {
    private static let sampleRate = 48_000.0
    private static let packetFrames = 960
    /// Queued before playing starts.
    private static let startFrames = 3 * packetFrames
    /// Queued at most: the sound stays within a quarter second of the picture.
    private static let maxFrames = Int(sampleRate / 4)

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pcm: AVAudioFormat
    private let opus: AVAudioFormat
    private let decoder: AVAudioConverter
    private let lock = NSLock()
    private var queuedFrames = 0
    private var running = false
    private var playing = false
    private var observer: NSObjectProtocol?

    init?() {
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2) else { return nil }
        var description = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.packetFrames), mBytesPerFrame: 0, mChannelsPerFrame: 2,
            mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &description),
              let decoder = AVAudioConverter(from: opus, to: pcm) else { return nil }
        self.pcm = pcm
        self.opus = opus
        self.decoder = decoder
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: pcm)
        // A route change (headphones, AirPlay) stops the engine by itself: start again on the next packet.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                          queue: nil) { [weak self] _ in
            self?.markStopped()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// One packet from the Mac.
    func play(_ packet: Data) {
        guard !packet.isEmpty, ensureRunning() else { return }
        lock.lock()
        let full = queuedFrames >= Self.maxFrames
        lock.unlock()
        guard !full, let buffer = decode(packet) else { return }
        let frames = Int(buffer.frameLength)
        lock.lock()
        queuedFrames += frames
        let startNow = !playing && queuedFrames >= Self.startFrames
        if startNow { playing = true }
        lock.unlock()
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.queuedFrames = max(0, self.queuedFrames - frames)
            self.lock.unlock()
        }
        if startNow { node.play() }
    }

    /// Sound off, or the stream ended.
    func stop() {
        node.stop()
        engine.stop()
        markStopped()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func markStopped() {
        lock.lock()
        running = false
        playing = false
        queuedFrames = 0
        lock.unlock()
    }

    private func ensureRunning() -> Bool {
        lock.lock()
        let isRunning = running
        lock.unlock()
        if isRunning { return true }
        let session = AVAudioSession.sharedInstance()
        // Alongside the phone's own sound, as a call doesn't stop music either.
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        do {
            try engine.start()
        } catch {
            return false
        }
        lock.lock()
        running = true
        playing = false
        queuedFrames = 0
        lock.unlock()
        return true
    }

    private func decode(_ packet: Data) -> AVAudioPCMBuffer? {
        let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(Self.packetFrames)) else { return nil }
        var fed = false
        var error: NSError?
        decoder.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return input
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
#endif
