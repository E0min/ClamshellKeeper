import Foundation

public enum LineFrameError: Error, Equatable, Sendable {
    case oversized
    case invalidUTF8
    case emptyFrame
}

/// Bounded newline framing shared by watchdog control pipes. It preserves a
/// partial trailing frame and emits every complete frame from a coalesced read.
public struct LineFrameDecoder: Sendable {
    private var buffer = Data()
    public let maximumBufferedBytes: Int

    public init(maximumBufferedBytes: Int = 4_096) {
        self.maximumBufferedBytes = maximumBufferedBytes
    }

    public mutating func append(_ data: Data) throws -> [String] {
        buffer.append(data)
        guard buffer.count <= maximumBufferedBytes else {
            throw LineFrameError.oversized
        }

        var frames: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let frameData = buffer[..<newline]
            buffer.removeSubrange(...newline)
            guard !frameData.isEmpty else {
                throw LineFrameError.emptyFrame
            }
            guard let frame = String(data: frameData, encoding: .utf8) else {
                throw LineFrameError.invalidUTF8
            }
            frames.append(frame)
        }
        return frames
    }
}
