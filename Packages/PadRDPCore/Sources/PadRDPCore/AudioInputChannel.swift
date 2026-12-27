import Foundation

/// One [MS-RDPEAI] state machine per server-created AUDIO_INPUT DVC. The transport
/// delivers whole messages; each returned Data is a separate DVC write, in order.
public struct AudioInputChannel: Sendable {
    public struct Stream: Equatable, Sendable {
        public let sampleRate: Int
        public let channels: Int
        public let framesPerPacket: Int
    }

    public enum OpenResult: UInt32, Sendable {
        case success = 0
        case accessDenied = 0x8007_0005
        case deviceFailure = 0x8000_4005
    }

    private enum Phase: Equatable {
        case version, formats, ready, opening(Int), streaming, unsupported
    }

    private struct Format: Sendable {
        let rate: Int
        let channels: Int
        let bytes: Data
    }

    private var phase = Phase.version
    private var formats: [Format] = []
    private var partial = Data()
    public private(set) var stream: Stream?
    public private(set) var isCapturing = false
    public var hasNoSupportedFormat: Bool { phase == .unsupported }
    public var isOpening: Bool {
        if case .opening = phase { return true }
        return false
    }

    public init() {}

    /// Ignore unknown, malformed and out-of-order PDUs without mutating the stream (§3.1.5).
    public mutating func receive(_ message: Data) -> [Data] {
        guard let id = message.first else { return [] }
        switch (phase, id) {
        case (.version, 0x01):
            guard message.count == 5, (1...2).contains(message.uint32(at: 1)) else { return [] }
            phase = .formats
            return [Self.pdu(0x01, 2)]

        case (.formats, 0x02):
            guard let supported = Self.parseFormats(message) else { return [] }
            formats = supported
            phase = formats.isEmpty ? .unsupported : .ready
            let size = formats.reduce(9) { $0 + $1.bytes.count }
            var response = Self.pdu(0x02, UInt32(formats.count))
            response.appendLE(UInt32(size))
            for format in formats { response.append(format.bytes) }
            return [Data([0x05]), response]

        case (.ready, 0x03):
            // The trailing WAVEFORMATEX, when present, describes the suggested
            // capture device, NOT the wire format. Some peers omit it entirely.
            guard message.count == 9 || (message.count >= 27 && message.count == 27 + message.uint16(at: 25))
            else { return [] }
            let frames = message.uint32(at: 1)
            let index = message.uint32(at: 5)
            guard formats.indices.contains(index) else { return [] }
            let format = formats[index]
            // Bound memory and the number of writes requested by an untrusted peer (1 ms ... 1 s).
            guard (format.rate / 1000 ... format.rate).contains(frames) else {
                return [Self.pdu(0x07, UInt32(index)), Self.pdu(0x04, 0x8007_0057)]
            }
            stream = Stream(sampleRate: format.rate, channels: format.channels, framesPerPacket: frames)
            phase = .opening(index)
            return [] // Wait for the actual device result, including an asynchronous permission prompt.

        case (.streaming, 0x07):
            guard message.count == 5, let stream else { return [] }
            let index = message.uint32(at: 1)
            guard formats.indices.contains(index) else { return [] }
            let format = formats[index]
            let next = Stream(sampleRate: format.rate, channels: format.channels, framesPerPacket: stream.framesPerPacket)
            if next != stream {
                suspend()
                self.stream = next
            }
            return [Self.pdu(0x07, UInt32(index))]

        default:
            return []
        }
    }

    /// §3.2.5.1.7–8: confirm the selected index before OPEN_REPLY. A failed
    /// OPEN may be retried; resuming an existing stream must not repeat the reply.
    public mutating func captureStarted(_ result: OpenResult) -> [Data] {
        if case let .opening(index) = phase {
            isCapturing = result == .success
            phase = isCapturing ? .streaming : .ready
            if !isCapturing { stream = nil }
            return [Self.pdu(0x07, UInt32(index)), Self.pdu(0x04, result.rawValue)]
        }
        if phase == .streaming, result == .success { isCapturing = true }
        return []
    }

    /// Keep the negotiated stream across local mute/interruption, never its samples.
    public mutating func suspend() {
        isCapturing = false
        discardPartialPacket()
    }

    public mutating func discardPartialPacket() {
        partial = Data()
    }

    /// Input is mono signed PCM16LE at the negotiated rate. A stereo-only Windows
    /// offer needs the same voice in both channels, not alternating samples.
    public mutating func packetize(_ mono: Data) -> [Data] {
        guard isCapturing, let stream, !mono.isEmpty, mono.count.isMultiple(of: 2) else { return [] }
        let packetBytes = stream.framesPerPacket * 2
        partial.append(mono)
        var messages: [Data] = []
        while partial.count >= packetBytes {
            let frames = partial.prefix(packetBytes)
            var payload = Data([0x06])
            if stream.channels == 1 {
                payload.append(frames)
            } else {
                payload.count = 1 + 2 * packetBytes
                payload.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                    frames.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                        for i in stride(from: 0, to: packetBytes, by: 2) {
                            output[2 * i + 1] = input[i]
                            output[2 * i + 2] = input[i + 1]
                            output[2 * i + 3] = input[i]
                            output[2 * i + 4] = input[i + 1]
                        }
                    }
                }
            }
            messages.append(Data([0x05]))
            messages.append(payload)
            partial.removeFirst(packetBytes)
        }
        return messages
    }

    private static func pdu(_ id: UInt8, _ value: UInt32) -> Data {
        var message = Data([id])
        message.appendLE(value)
        return message
    }

    private static func parseFormats(_ data: Data) -> [Format]? {
        guard data.count >= 9 else { return nil }
        let count = data.uint32(at: 1)
        guard count <= 1024, count <= (data.count - 9) / 18 else { return nil }
        // cbSizeFormatsPacket is reserved on input (Windows may send 0x80000000).
        var offset = 9
        var supported: [Format] = []
        for _ in 0..<count {
            guard data.count - offset >= 18 else { return nil }
            let extra = data.uint16(at: offset + 16)
            let end = offset + 18 + extra
            guard end <= data.count else { return nil }
            defer { offset = end }
            let tag = data.uint16(at: offset)
            let channels = data.uint16(at: offset + 2)
            let rate = data.uint32(at: offset + 4)
            guard (1...2).contains(channels), (8000...48000).contains(rate),
                  data.uint32(at: offset + 8) == rate * channels * 2,
                  data.uint16(at: offset + 12) == channels * 2,
                  data.uint16(at: offset + 14) == 16 else { continue }
            if tag == 0xFFFE, extra == 22 {
                let pcmGUID: [UInt8] = [1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113]
                guard data.uint16(at: offset + 18) == 16,
                      data.dropFirst(offset + 24).prefix(16).elementsEqual(pcmGUID) else { continue }
            } else if tag != 1 || extra != 0 {
                continue
            }
            let bytes = Data(data.dropFirst(offset).prefix(end - offset))
            supported.append(Format(rate: rate, channels: channels, bytes: bytes))
        }
        return supported // Ignore optional trailing ExtraData (§2.2.2.2).
    }
}

private extension Data {
    // Callers validate the fixed-size header before reading any fields in it.
    func uint16(at offset: Int) -> Int {
        withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
    }

    func uint32(at offset: Int) -> Int {
        withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }

    mutating func appendLE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
