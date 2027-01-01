import Foundation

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

    public func makeDevice() -> CameraDeviceChannel? {
        guard announced, let version else { return nil }
        return CameraDeviceChannel(version: version)
    }
}

/// [MS-RDPECAM] §§2.2.3, 3.1.1, 3.2.5. One color capture stream. Each
/// returned Data is a complete message; only the DVC transport fragments it.
public struct CameraDeviceChannel: Sendable {
    public struct Format: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let fps: Int

        fileprivate var descriptionBytes: Data {
            var bytes = Data([1]) // H.264 Annex B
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

    private enum Phase { case idle, starting, streaming }
    private static let formats = [Format(width: 1280, height: 720, fps: 30), Format(width: 640, height: 480, fps: 30)]
    private let version: UInt8
    private var activations = 0
    private var phase = Phase.idle
    private var current = formats[0]
    public private(set) var pendingSamples = 0
    public var isStarting: Bool { phase == .starting }
    public var stream: Format? { phase == .idle ? nil : current }

    fileprivate init(version: UInt8) { self.version = version }

    public mutating func receive(_ message: Data) -> [Data] {
        guard message.count >= 2, message.first == version else { return [error(.invalidMessage)] }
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
        default: return [error(.invalidMessage)]
        }
        guard body.count == expected else { return [error(.invalidMessage)] }
        let index = body.first ?? 0
        if id == 17 { // SampleRequest is the only request with its own error PDU.
            guard activations > 0 else { return [sampleError(index, .notInitialized)] }
            guard index == 0 else { return [sampleError(index, .invalidStream)] }
            guard phase == .streaming, pendingSamples < 8 else { return [sampleError(index, .invalidRequest)] }
            pendingSamples += 1
            return []
        }
        guard activations > 0 || id == 7 else { return [error(.notInitialized)] }
        if (id == 11 || id == 13 || id == 15) && index != 0 { return [error(.invalidStream)] }
        switch id {
        case 7: // Activation is reference counted, and does not start the camera.
            activations += 1
            return [success]
        case 8:
            activations -= 1
            return activations == 0 ? stop() + [success] : [success]
        case 9:
            return [Data([version, 10, 1, 0, 1, 1, 0])] // Color, Capture, Selected, exclusive
        case 11:
            var list = Data([version, 12])
            for format in Self.formats { list.append(format.descriptionBytes) }
            return [list]
        case 13:
            return [Data([version, 14]) + current.descriptionBytes]
        case 15:
            guard let format = Self.formats.first(where: { $0.descriptionBytes == body.dropFirst() })
            else { return [error(.invalidMedia)] }
            guard phase != .starting else { return [error(.invalidRequest)] }
            if phase == .streaming && current == format { return [success] }
            let replies = stop()
            current = format
            phase = .starting // Defer success until AVFoundation and the encoder are ready.
            return replies
        case 16:
            return stop() + [success]
        case 20:
            return [Data([version, 21])] // No remotely writable lens or processing controls.
        default:
            return [error(.setNotFound)]
        }
    }

    public mutating func captureStarted(_ succeeded: Bool) -> [Data] {
        guard phase == .starting else { return [] }
        phase = succeeded ? .streaming : .idle
        return [succeeded ? success : error(.unexpected)]
    }

    /// Never send unsolicited pictures. No timestamp, length or padding precedes the sample.
    public mutating func sample(_ annexB: Data) -> Data? {
        guard pendingSamples > 0 else { return nil }
        pendingSamples -= 1
        guard !annexB.isEmpty else { return sampleError(0, .unexpected) }
        return Data([version, 18, 0]) + annexB
    }

    /// Settle outstanding requests before Stop/Deactivate or local device removal.
    public mutating func stop() -> [Data] {
        var replies = captureStarted(false)
        replies += Array(repeating: sampleError(0, .unexpected), count: pendingSamples)
        pendingSamples = 0
        phase = .idle
        return replies
    }

    private var success: Data { Data([version, 1]) }
    private func error(_ code: Failure) -> Data { Data([version, 2, code.rawValue, 0, 0, 0]) }
    private func sampleError(_ index: UInt8, _ code: Failure) -> Data {
        Data([version, 19, index, code.rawValue, 0, 0, 0])
    }
}
