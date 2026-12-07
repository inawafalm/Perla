import AVFoundation
import CoreMedia

/// The Mac's sound for the screen stream: what ScreenCaptureKit hears, as 20 ms Opus packets
/// (48 kHz stereo, about 96 kbps), one per `audioFrame`. Small next to the video, and short
/// enough that the sound stays with the picture.
///
/// @unchecked Sendable: used only on the streamer's audio queue.
nonisolated final class ScreenAudioEncoder: @unchecked Sendable {
    static let sampleRate = 48_000.0
    static let packetFrames = 960

    /// Each Opus packet, on the audio queue.
    var onPacket: ((Data) -> Void)?

    private let pcm: AVAudioFormat
    private let opus: AVAudioFormat
    private let converter: AVAudioConverter
    private var left: [Float] = []
    private var right: [Float] = []
    /// For sound that doesn't come at 48 kHz float, made when first needed.
    private var resampler: AVAudioConverter?

    init?() {
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2) else { return nil }
        var description = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.packetFrames), mBytesPerFrame: 0, mChannelsPerFrame: 2,
            mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &description),
              let converter = AVAudioConverter(from: pcm, to: opus) else { return nil }
        converter.bitRate = 96_000
        self.pcm = pcm
        self.opus = opus
        self.converter = converter
    }

    /// Sound from ScreenCaptureKit; sends a packet for every 20 ms gathered.
    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let description = sampleBuffer.formatDescription else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                           into: buffer.mutableAudioBufferList) == noErr else { return }
        guard let samples = format == pcm ? buffer : resampled(buffer), let data = samples.floatChannelData else { return }
        let count = Int(samples.frameLength)
        let channels = Int(samples.format.channelCount)
        left.append(contentsOf: UnsafeBufferPointer(start: data[0], count: count))
        right.append(contentsOf: UnsafeBufferPointer(start: data[channels > 1 ? 1 : 0], count: count))
        while left.count >= Self.packetFrames {
            encodePacket()
        }
    }

    /// Drops what's gathered: the next sound starts a fresh packet.
    func reset() {
        left.removeAll(keepingCapacity: true)
        right.removeAll(keepingCapacity: true)
    }

    private func encodePacket() {
        let n = Self.packetFrames
        guard let input = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(n)),
              let channels = input.floatChannelData else { return }
        input.frameLength = AVAudioFrameCount(n)
        left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: n) }
        right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress!, count: n) }
        left.removeFirst(n)
        right.removeFirst(n)

        let output = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: converter.maximumOutputPacketSize)
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, output.packetCount > 0, output.byteLength > 0 else { return }
        onPacket?(Data(bytes: output.data, count: Int(output.byteLength)))
    }

    private func resampled(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if resampler?.inputFormat != buffer.format { resampler = AVAudioConverter(from: buffer.format, to: pcm) }
        guard let resampler else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.sampleRate / buffer.format.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        resampler.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
