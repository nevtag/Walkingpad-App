import Foundation

/// Reassembles WalkingPad response frames received as arbitrary FE01 BLE chunks.
///
/// Response framing is length-based because `0xFD` may also occur inside a
/// packet's payload. Bytes that cannot begin a supported response are discarded;
/// at most a trailing `0xF8` is retained while waiting for the response type.
public struct WalkingPadFrameAssembler: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    /// The number of bytes currently retained for an incomplete frame.
    public var bufferedByteCount: Int {
        buffer.count
    }

    /// Appends an FE01 chunk and returns every complete response it contains.
    public mutating func append(_ chunk: Data) -> [Data] {
        buffer.append(contentsOf: chunk)

        var frames: [Data] = []

        while true {
            guard let headerIndex = firstSupportedHeaderIndex() else {
                retainPossiblePartialHeader()
                break
            }

            if headerIndex > 0 {
                buffer.removeFirst(headerIndex)
            }

            guard let frameLengths = Self.frameLengths(for: buffer[1]),
                  let maximumFrameLength = frameLengths.max()
            else {
                // `firstSupportedHeaderIndex()` only returns known response types.
                buffer.removeFirst()
                continue
            }

            let frameLength = frameLengths
                .filter { buffer.count >= $0 && buffer[$0 - 1] == 0xFD }
                .sorted(by: >)
                .first { length in
                    // A6 exists in both 16- and 20-byte firmware variants. For
                    // every response type the checksum distinguishes a real
                    // frame from an inner 0xFD or a false header in noise.
                    Self.hasValidChecksum(Array(buffer.prefix(length)))
                }

            if let frameLength {
                frames.append(Data(buffer.prefix(frameLength)))
                buffer.removeFirst(frameLength)
                continue
            }

            guard buffer.count >= maximumFrameLength else {
                break
            }

            // A false header in noise must not block a later valid frame.
            buffer.removeFirst()
            continue
        }

        return frames
    }

    /// Discards an incomplete frame, for example when the BLE connection resets.
    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    private func firstSupportedHeaderIndex() -> Int? {
        guard buffer.count >= 2 else { return nil }

        for index in 0..<(buffer.count - 1) where buffer[index] == 0xF8 {
            if Self.frameLengths(for: buffer[index + 1]) != nil {
                return index
            }
        }

        return nil
    }

    private mutating func retainPossiblePartialHeader() {
        if buffer.last == 0xF8 {
            buffer = [0xF8]
        } else {
            buffer.removeAll(keepingCapacity: true)
        }
    }

    private static func frameLengths(for responseType: UInt8) -> [Int]? {
        switch responseType {
        case 0xA2: [20]
        case 0xA6: [16, 20]
        default: nil
        }
    }

    private static func hasValidChecksum(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 3 else { return false }
        return bytes[bytes.count - 2] == WalkingPadPacket.checksum(for: bytes)
    }
}
