import Foundation

/// [MS-RDPECAM] §2.2.3.8.1. Both compressed formats require server-side decoding.
public enum CameraCodec: UInt8, Codable, Sendable {
    case h264 = 1
    case mjpeg = 2
}

/// [MS-RDPECAM] §§2.1–2.2.2. Both DVC listeners are installed before connecting.
/// Windows opens the second one by name after DeviceAdded. A single logical
/// device keeps lens selection local and avoids exposing hardware identifiers.
public struct CameraEnumerator: Sendable {
    public static let channelName = "RDCamera_Device_Enumerator"
    public static let deviceChannelName = "RDCamera_Device_0"
    public static let channels: Set<String> = [channelName, deviceChannelName]
    public static let selectVersion = Data([2, 3])

    public private(set) var version: UInt8?
    public private(set) var unsupported = false
    public private(set) var announced = false

    public init() {}

    public mutating func receive(_ message: Data) {
        guard version == nil, !unsupported, message.count == 2, message.last == 4,
              let selected = message.first else { return }
        guard selected == 1 || selected == 2 else { unsupported = true; return }
        version = selected
    }

    public mutating func setAvailable(_ available: Bool) -> Data? {
        guard let version, available != announced else { return nil }
        announced = available
        var packet = Data([version, available ? 5 : 6])
        if available {
            packet.append(Data("PadRDP Camera\0".utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] }))
        }
        packet.append(contentsOf: Self.deviceChannelName.utf8)
        packet.append(0)
        return packet
    }

    public func makeDevice(codec: CameraCodec = .mjpeg) -> CameraDeviceChannel? {
        guard announced, let version else { return nil }
        return CameraDeviceChannel(version: version, codec: codec)
    }
}

/// [MS-RDPECAM] §§1.3, 3.1.1, 3.2.5. One device and stream, not one per
/// DVC: Windows can activate on one channel, probe or pull frames on another.
public struct CameraDeviceChannel: Sendable {
    public struct Reply: Sendable, Equatable {
        public let channelID: UInt32
        public let data: Data
    }

    public struct Format: Sendable, Equatable {
        public let codec: CameraCodec
        public let width: Int
        public let height: Int
        public let fps: Int

        fileprivate var descriptionBytes: Data {
            var bytes = Data([codec.rawValue])
            for field in [width, height, fps, 1, 1, 1] {
                withUnsafeBytes(of: UInt32(field).littleEndian) { bytes.append(contentsOf: $0) }
            }
            bytes.append(1) // DecodingRequired, top-down
            return bytes
        }
    }

    private enum Failure: UInt8 {
        case unexpected = 1, invalidMessage, notInitialized, invalidRequest, invalidStream, invalidMedia
        case setNotFound = 9
    }

    private enum Phase: Equatable { case idle, starting(UInt32), streaming }
    private let formats: [Format]
    private let version: UInt8
    private var activations: [UInt32: Int] = [:]
    private var phase = Phase.idle
    private var current: Format
    private var captureAllowed = true
    private var sampleChannels: [UInt32] = []
    public var pendingSamples: Int { sampleChannels.count }
    public var nextSampleChannel: UInt32? { sampleChannels.first }
    public var isStarting: Bool {
        if case .starting = phase { return true }
        return false
    }
    public var stream: Format? { phase == .idle ? nil : current }
    /// An open stream may be idle. Only an unanswered START or pull needs a new lens.
    public var needsCapture: Bool { captureAllowed && (isStarting || pendingSamples > 0) }

    fileprivate init(version: UInt8, codec: CameraCodec) {
        self.version = version
        // Offer a single codec per device. Windows may otherwise choose H.264
        // even when its decoder buffers more pictures than the initial pulls.
        let hd = Format(codec: codec, width: 1280, height: 720, fps: 30)
        formats = [hd, Format(codec: codec, width: 640, height: 480, fps: 30)]
        current = hd
    }

    // Single-DVC convenience API. Multi-DVC callers must use routed replies throughout.
    public mutating func receive(_ message: Data) -> [Data] { receive(message, on: 0).map(\.data) }
    public mutating func captureStarted(_ succeeded: Bool) -> [Data] { startReplies(succeeded).map(\.data) }
    public mutating func sample(_ picture: Data) -> Data? { sampleReply(picture)?.data }
    public mutating func stop() -> [Data] { stopReplies().map(\.data) }

    public mutating func receive(_ message: Data, on channelID: UInt32) -> [Reply] {
        func reply(_ data: Data) -> [Reply] { [Reply(channelID: channelID, data: data)] }
        guard message.count >= 2, message.first == version else { return reply(error(.invalidMessage)) }
        let id = message[message.startIndex + 1]
        let body = message.dropFirst(2)
        let expected: Int
        switch id {
        case 7, 8, 9, 16: expected = 0
        case 11, 13, 17: expected = 1
        case 15: expected = 27 // StreamIndex + exactly one advertised MEDIA_TYPE_DESCRIPTION
        case 20 where version == 2: expected = 0
        case 22 where version == 2: expected = 2
        case 24 where version == 2: expected = 7
        default: return reply(error(.invalidMessage))
        }
        guard body.count == expected else { return reply(error(.invalidMessage)) }
        let index = body.first ?? 0
        if id == 17 { // SampleRequest is the only request with its own error PDU.
            guard !activations.isEmpty else { return reply(sampleError(index, .notInitialized)) }
            guard index == 0 else { return reply(sampleError(index, .invalidStream)) }
            guard captureAllowed else { return reply(sampleError(index, .unexpected)) }
            guard phase == .streaming, pendingSamples < 8 else { return reply(sampleError(index, .invalidRequest)) }
            sampleChannels.append(channelID)
            return []
        }
        guard !activations.isEmpty || id == 7 else { return reply(error(.notInitialized)) }
        if (id == 11 || id == 13 || id == 15) && index != 0 { return reply(error(.invalidStream)) }
        switch id {
        case 7: // Activation is reference counted, and does not start the camera.
            activations[channelID, default: 0] += 1
            return reply(success)
        case 8:
            // Deactivate can arrive on a different DVC. Prefer the caller's own reference.
            guard let owner = activations[channelID] != nil ? channelID : activations.keys.min()
            else { return reply(error(.notInitialized)) }
            if activations[owner] == 1 { activations[owner] = nil }
            else { activations[owner]? -= 1 }
            return activations.isEmpty ? stopReplies() + reply(success) : reply(success)
        case 9:
            return reply(Data([version, 10, 1, 0, 1, 1, 0])) // Color, Capture, Selected, exclusive
        case 11:
            var list = Data([version, 12])
            for format in formats { list.append(format.descriptionBytes) }
            return reply(list)
        case 13:
            return reply(Data([version, 14]) + current.descriptionBytes)
        case 15:
            guard let format = formats.first(where: { $0.descriptionBytes == body.dropFirst() })
            else { return reply(error(.invalidMedia)) }
            guard captureAllowed else { return reply(error(.unexpected)) }
            guard !isStarting else { return reply(error(.invalidRequest)) }
            if phase == .streaming && current == format { return reply(success) }
            let replies = stopReplies()
            current = format
            phase = .starting(channelID) // Defer success until AVFoundation and the encoder are ready.
            return replies
        case 16:
            return stopReplies() + reply(success)
        case 20:
            return reply(Data([version, 21])) // No remotely writable lens or processing controls.
        default:
            return reply(error(.setNotFound))
        }
    }

    public mutating func startReplies(_ succeeded: Bool) -> [Reply] {
        guard case let .starting(channelID) = phase else { return [] }
        phase = succeeded ? .streaming : .idle
        return [Reply(channelID: channelID, data: succeeded ? success : error(.unexpected))]
    }

    /// Never send unsolicited pictures. Preserve request order even across DVCs.
    public mutating func sampleReply(_ picture: Data) -> Reply? {
        guard !sampleChannels.isEmpty else { return nil }
        let data = picture.isEmpty ? sampleError(0, .unexpected) : Data([version, 18, 0]) + picture
        return Reply(channelID: sampleChannels.removeFirst(), data: data)
    }

    /// Releasing a short-lived discovery channel must not tear down another caller's stream.
    public mutating func closed(_ channelID: UInt32) -> [Reply] {
        activations[channelID] = nil
        sampleChannels.removeAll { $0 == channelID }
        if phase == .starting(channelID) { phase = .idle }
        return activations.isEmpty ? stopReplies() : []
    }

    /// Focus is a capture gate, not a plug/unplug event. Fail outstanding pulls
    /// immediately but retain an established stream for a fresh pull on resume.
    public mutating func setCaptureAllowed(_ allowed: Bool) -> [Reply] {
        captureAllowed = allowed
        return allowed ? [] : cancelRequests()
    }

    public mutating func stopReplies() -> [Reply] {
        let replies = cancelRequests()
        phase = .idle
        return replies
    }

    private mutating func cancelRequests() -> [Reply] {
        var replies = startReplies(false)
        for channel in sampleChannels { replies.append(Reply(channelID: channel, data: sampleError(0, .unexpected))) }
        sampleChannels.removeAll()
        return replies
    }

    private var success: Data { Data([version, 1]) }
    private func error(_ code: Failure) -> Data { Data([version, 2, code.rawValue, 0, 0, 0]) }
    private func sampleError(_ index: UInt8, _ code: Failure) -> Data {
        Data([version, 19, index, code.rawValue, 0, 0, 0])
    }
}
