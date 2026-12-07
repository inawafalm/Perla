#if os(iOS)
import Foundation

/// Offset-based unframer for the video-rate connection. PerlaLink.Unframer
/// rebuilds the whole buffer per frame (O(n) — fine for a terminal, not for
/// 60–120 fps); this one advances a read offset and compacts rarely, so cost
/// is amortized O(1) per frame. Single-queue use (the video queue) — not
/// Sendable on purpose.
///
/// All parsing runs inside withUnsafeBytes (zero-based raw view) and payloads
/// come out as fresh compact Data — the single copy in the receive pipeline,
/// and exactly the shape the decoder can bridge to NSData.
nonisolated final class ScreenFrameBuffer {
    private var buffer = Data()
    private var readOffset = 0

    /// Consumed prefix beyond this triggers one compaction copy.
    private static let compactThreshold = 1 << 20  // 1 MB

    func reset() {
        buffer.removeAll(keepingCapacity: true)
        readOffset = 0
    }

    func append(_ chunk: Data) -> [(type: PerlaLink.FrameType, payload: Data)] {
        buffer.append(chunk)

        var frames: [(PerlaLink.FrameType, Data)] = []
        let total = buffer.count
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while total - readOffset >= 5 {
                let len = Int(raw.loadUnaligned(fromByteOffset: readOffset, as: UInt32.self).bigEndian)
                guard len >= 1, total - readOffset >= 4 + len else { break }
                let typeByte = raw.load(fromByteOffset: readOffset + 4, as: UInt8.self)
                let payloadLen = len - 1
                if let type = PerlaLink.FrameType(rawValue: typeByte) {
                    let payload = payloadLen > 0
                        ? Data(bytes: base + readOffset + 5, count: payloadLen)
                        : Data()
                    frames.append((type, payload))
                }
                // Unknown frame types are skipped, same as the main protocol.
                readOffset += 4 + len
            }
        }

        if readOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readOffset = 0
        } else if readOffset > Self.compactThreshold {
            buffer = buffer.subdata(in: (buffer.startIndex + readOffset)..<buffer.endIndex)
            readOffset = 0
        }
        return frames
    }
}
#endif
