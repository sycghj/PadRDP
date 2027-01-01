import Foundation
import PadRDPCore
@testable import RDPKit
import Testing

@Suite("MS-RDPECAM camera redirection")
struct CameraChannelTests {
    private let ok = Data([2, 1])
    private let malformed = Data([2, 2, 2, 0, 0, 0])
    private let inactive = Data([2, 2, 3, 0, 0, 0])
    private let sampleRequest = Data([2, 17, 0])
    private let sampleFailed = Data([2, 19, 0, 1, 0, 0, 0])
    // [MS-RDPECAM] §4.4, 26-byte MEDIA_TYPE_DESCRIPTION examples.
    private let hd = Data([1, 0, 5, 0, 0, 0xd0, 2, 0, 0, 30, 0, 0, 0,
                           1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1])
    private let vga = Data([1, 0x80, 2, 0, 0, 0xe0, 1, 0, 0, 30, 0, 0, 0,
                            1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1])

    private func device(version: UInt8 = 2, codec: CameraCodec = .h264) throws -> CameraDeviceChannel {
        var enumeration = CameraEnumerator()
        enumeration.receive(Data([version, 4]))
        _ = enumeration.setAvailable(true)
        return try #require(enumeration.makeDevice(codec: codec))
    }

    private func streaming(codec: CameraCodec = .h264) throws -> CameraDeviceChannel {
        var camera = try device(codec: codec)
        #expect(camera.receive(Data([2, 7])) == [ok])
        let media = Data([codec.rawValue]) + hd.dropFirst()
        #expect(camera.receive(Data([2, 15, 0]) + media).isEmpty)
        #expect(camera.isStarting)
        #expect(camera.captureStarted(true) == [ok])
        return camera
    }

    @Test("Version negotiation, UTF-16LE display name, ANSI DVC, idempotent hotplug", arguments: [UInt8(1), 2])
    func enumeration(version: UInt8) {
        #expect(CameraEnumerator.channels == ["RDCamera_Device_Enumerator", "RDCamera_Device_0"])
        #expect(CameraEnumerator.selectVersion == Data([2, 3]))
        var enumeration = CameraEnumerator()
        enumeration.receive(Data([version, 5]))
        enumeration.receive(Data([version, 4, 0]))
        #expect(enumeration.setAvailable(true) == nil)
        #expect(enumeration.makeDevice() == nil)
        enumeration.receive(Data([0, version, 4]).dropFirst())
        enumeration.receive(Data([3 - version, 4]))
        let name = Data("RDCamera_Device_0\0".utf8)
        let display = Data("PadRDP Camera\0".utf8.flatMap { [$0, UInt8(0)] })
        let add = Data([version, 5]) + display + name
        #expect(enumeration.setAvailable(true) == add)
        #expect(enumeration.setAvailable(true) == nil)
        #expect(enumeration.makeDevice() != nil)
        #expect(enumeration.setAvailable(false) == Data([version, 6]) + name)
        #expect(enumeration.setAvailable(false) == nil)
        #expect(enumeration.makeDevice() == nil)
        #expect(enumeration.setAvailable(true) == add)
    }

    @Test("Unsupported negotiation fails closed until a new enumerator DVC")
    func unsupported() {
        var enumeration = CameraEnumerator()
        enumeration.receive(Data([3, 4]))
        enumeration.receive(Data([2, 4]))
        #expect(enumeration.unsupported)
        #expect(enumeration.setAvailable(true) == nil)
    }

    @Test("Default MJPG negotiation and one response per pull across Windows' initial six requests", arguments: [UInt8(1), 2])
    func firstPictures(version: UInt8) throws {
        var enumeration = CameraEnumerator()
        enumeration.receive(Data([version, 4]))
        _ = enumeration.setAvailable(true)
        var camera = try #require(enumeration.makeDevice())
        let mjpgHD = Data([2]) + hd.dropFirst()
        let mjpgVGA = Data([2]) + vga.dropFirst()
        let success = Data([version, 1])
        #expect(camera.receive(Data([version, 7]), on: 1).first?.data == success)
        #expect(camera.receive(Data([version, 11, 0])) == [Data([version, 12]) + mjpgHD + mjpgVGA])
        #expect(camera.receive(Data([version, 13, 0])) == [Data([version, 14]) + mjpgHD])
        #expect(camera.receive(Data([version, 15, 0]) + hd) == [Data([version, 2, 6, 0, 0, 0])])
        #expect(!camera.needsCapture)
        #expect(camera.receive(Data([version, 15, 0]) + mjpgHD, on: 2).isEmpty)
        #expect(camera.needsCapture)
        #expect(camera.stream?.codec == .mjpeg)
        #expect(camera.startReplies(true).first?.channelID == 2)
        #expect(!camera.needsCapture)
        let pulls: [UInt32] = [3, 4, 3, 4, 3, 4]
        for channel in pulls {
            #expect(camera.receive(Data([version, 17, 0]), on: channel).isEmpty)
            #expect(camera.needsCapture)
        }
        for (i, channel) in pulls.enumerated() {
            // Sentinel payload verifies the exact boundary, without a timestamp or length prefix.
            let bytes = Data([0xff, 0xd8, UInt8(i), 0xff, 0xd9])
            let result = camera.sampleReply(bytes)
            let reply = try #require(result)
            #expect(reply.channelID == channel)
            #expect(reply.data == Data([version, 18, 0]) + bytes)
            #expect(camera.needsCapture == (i < pulls.count - 1))
        }
        #expect(camera.sampleReply(Data([42])) == nil)
        #expect(camera.receive(Data([version, 17, 0]), on: 5).isEmpty)
        #expect(camera.needsCapture)
        #expect(camera.closed(5).isEmpty)
        #expect(!camera.needsCapture)
        #expect(camera.stream?.codec == .mjpeg)
        #expect(camera.receive(Data([version, 16])) == [success])
        #expect(camera.receive(Data([version, 15, 0]) + mjpgVGA).isEmpty)
        #expect(camera.stream?.width == 640)
        #expect(camera.stream?.codec == .mjpeg)
        _ = camera.setCaptureAllowed(false)
        #expect(!camera.needsCapture)
    }

    @Test("Activation is reference counted; enumeration and property discovery never acquire a lens")
    func initialization() throws {
        var camera = try device()
        #expect(camera.receive(Data([2, 9])) == [inactive])
        #expect(camera.receive(Data([2, 7])) == [ok])
        #expect(camera.receive(Data([2, 7])) == [ok])
        #expect(camera.receive(Data([2, 8])) == [ok])
        #expect(camera.receive(Data([2, 9])) == [Data([2, 10, 1, 0, 1, 1, 0])])
        #expect(camera.receive(Data([2, 11, 0])) == [Data([2, 12]) + hd + vga])
        #expect(camera.receive(Data([2, 13, 0])) == [Data([2, 14]) + hd])
        #expect(camera.receive(Data([2, 20])) == [Data([2, 21])])
        #expect(camera.receive(Data([2, 22, 1, 1])) == [Data([2, 2, 9, 0, 0, 0])])
        #expect(camera.receive(Data([2, 24, 1, 1, 1, 0, 0, 0, 0])) == [Data([2, 2, 9, 0, 0, 0])])
        #expect(camera.stream == nil)
        #expect(camera.receive(Data([2, 8])) == [ok])
        #expect(camera.receive(Data([2, 8])) == [inactive])
    }

    @Test("v1 works without property requests")
    func versionOne() throws {
        var camera = try device(version: 1)
        #expect(camera.receive(Data([1, 7])) == [Data([1, 1])])
        #expect(camera.receive(Data([1, 20])) == [Data([1, 2, 2, 0, 0, 0])])
        #expect(camera.receive(Data([1, 15, 0]) + vga).isEmpty)
        #expect(camera.captureStarted(true) == [Data([1, 1])])
        #expect(camera.receive(Data([1, 17, 0])).isEmpty)
        #expect(camera.sample(Data([42])) == Data([1, 18, 0, 42]))
    }

    @Test("Malformed/truncated PDUs, stream index and unannounced media never start capture")
    func invalid() throws {
        var camera = try device()
        #expect(camera.receive(sampleRequest) == [Data([2, 19, 0, 3, 0, 0, 0])])
        #expect(camera.receive(Data([2, 7])) == [ok])
        let start = Data([2, 15, 0]) + hd
        for count in 0..<start.count { #expect(camera.receive(start.prefix(count)) == [malformed]) }
        for data in [Data([1, 7]), Data([2, 255]), Data([2, 17]), start + start.dropFirst(2)] {
            #expect(camera.receive(data) == [malformed])
        }
        let wrongStream = Data([2, 2, 5, 0, 0, 0])
        #expect(camera.receive(Data([2, 13, 1])) == [wrongStream])
        #expect(camera.receive(Data([2, 15, 1]) + hd) == [wrongStream])
        #expect(camera.receive(Data([2, 17, 1])) == [Data([2, 19, 1, 5, 0, 0, 0])])
        #expect(camera.receive(sampleRequest) == [Data([2, 19, 0, 4, 0, 0, 0])])
        for index in 3..<start.count {
            var changed = start
            changed[index] ^= 0x80
            #expect(camera.receive(changed) == [Data([2, 2, 6, 0, 0, 0])])
        }
        #expect(camera.stream == nil)
    }

    @Test("START waits for hardware; denial, stop-during-open, retry and format change")
    func start() throws {
        var camera = try device()
        _ = camera.receive(Data([2, 7]))
        let start = Data([2, 15, 0]) + vga
        let failure = Data([2, 2, 1, 0, 0, 0])
        #expect(camera.receive(start).isEmpty)
        #expect(camera.captureStarted(false) == [failure])
        #expect(camera.stream == nil)
        #expect(camera.receive(start).isEmpty)
        #expect(camera.receive(Data([2, 16])) == [failure, ok])
        #expect(camera.captureStarted(true).isEmpty)
        #expect(camera.stream == nil)
        #expect(camera.receive(start).isEmpty)
        #expect(camera.stream?.width == 640)
        #expect(camera.captureStarted(true) == [ok])
        #expect(camera.receive(Data([2, 13, 0])) == [Data([2, 14]) + vga])
        #expect(camera.receive(sampleRequest).isEmpty)
        #expect(camera.receive(Data([2, 15, 0]) + hd) == [sampleFailed])
        #expect(camera.stream?.height == 720)
        #expect(camera.captureStarted(true) == [ok])
        #expect(camera.receive(Data([2, 8])) == [ok])
        #expect(camera.stream == nil)
    }

    @Test("Bounded pull requests receive exactly one reply each; STOP drains pending samples")
    func demand() throws {
        var camera = try streaming()
        let frame = Data([0, 0, 0, 1, 0x65, 42])
        #expect(camera.sample(frame) == nil)
        for _ in 0..<8 { #expect(camera.receive(sampleRequest).isEmpty) }
        #expect(camera.receive(sampleRequest) == [Data([2, 19, 0, 4, 0, 0, 0])])
        #expect(camera.sample(frame) == Data([2, 18, 0]) + frame)
        #expect(camera.sample(Data()) == sampleFailed)
        #expect(camera.pendingSamples == 6)
        #expect(camera.receive(Data([2, 16])) == Array(repeating: sampleFailed, count: 6) + [ok])
        #expect(camera.sample(frame) == nil)
        #expect(camera.pendingSamples == 0)
        #expect(camera.stream == nil)
    }

    @Test("Overlapping Windows DVCs share activation and stream; replies follow the requesting DVC")
    func overlappingChannels() throws {
        var camera = try device()
        let control: UInt32 = 2, stream: UInt32 = 300, probe: UInt32 = 70_000
        let activation = camera.receive(Data([2, 7]), on: control)
        #expect(activation.first?.channelID == control)
        #expect(activation.first?.data == ok)
        let discovery = camera.receive(Data([2, 9]), on: probe)
        #expect(discovery.first?.channelID == probe)
        #expect(discovery.first?.data == Data([2, 10, 1, 0, 1, 1, 0]))
        #expect(camera.receive(Data([2, 15, 0]) + vga, on: stream).isEmpty)
        #expect(camera.closed(probe).isEmpty)
        let started = camera.startReplies(true)
        #expect(started.first?.channelID == stream)
        #expect(started.first?.data == ok)
        #expect(camera.receive(Data([2, 13, 0]), on: control).first?.data == Data([2, 14]) + vga)
        #expect(camera.receive(sampleRequest, on: control).isEmpty)
        #expect(camera.receive(sampleRequest, on: stream).isEmpty)
        let first = camera.sampleReply(Data([42]))
        #expect(first?.channelID == control)
        #expect(first?.data == Data([2, 18, 0, 42]))
        let stop = camera.receive(Data([2, 16]), on: control)
        #expect(stop.map(\.channelID) == [stream, control])
        #expect(stop.map(\.data) == [sampleFailed, ok])
    }

    @Test("Closing a probe drops only its own references and requests; IDs can be reused")
    func channelClosure() throws {
        var camera = try device()
        for id: UInt32 in [1, 1, 2] { _ = camera.receive(Data([2, 7]), on: id) }
        _ = camera.receive(Data([2, 15, 0]) + hd, on: 1)
        _ = camera.startReplies(true)
        for id: UInt32 in [2, 3, 2] { _ = camera.receive(sampleRequest, on: id) }
        #expect(camera.closed(2).isEmpty)
        #expect(camera.stream != nil)
        #expect(camera.pendingSamples == 1)
        #expect(camera.sampleReply(Data([1]))?.channelID == 3)
        #expect(camera.sampleReply(Data([2])) == nil)
        #expect(camera.receive(Data([2, 8]), on: 3).first?.data == ok)
        #expect(camera.stream != nil)
        _ = camera.receive(sampleRequest, on: 2)
        let last = camera.closed(1)
        #expect(last.first?.channelID == 2)
        #expect(last.first?.data == sampleFailed)
        #expect(camera.stream == nil)
        #expect(camera.receive(Data([2, 9]), on: 2).first?.data == inactive)
    }

    @Test("Closing the pending START caller cancels the open without replying on a reused ID")
    func abandonedStart() throws {
        var camera = try device()
        _ = camera.receive(Data([2, 7]), on: 1)
        _ = camera.receive(Data([2, 15, 0]) + hd, on: 2)
        #expect(camera.closed(2).isEmpty)
        #expect(camera.startReplies(true).isEmpty)
        #expect(camera.stream == nil)
        _ = camera.receive(Data([2, 15, 0]) + hd, on: 2)
        let abort = camera.receive(Data([2, 8]), on: 1)
        #expect(abort.map(\.channelID) == [2, 1])
        #expect(abort.map(\.data) == [Data([2, 2, 1, 0, 0, 0]), ok])
    }

    @Test("Loss of focus pauses video but keeps metadata and stream usable without hotplug")
    func pause() throws {
        var camera = try streaming()
        _ = camera.receive(sampleRequest, on: 3)
        let paused = camera.setCaptureAllowed(false)
        #expect(paused.first?.channelID == 3)
        #expect(paused.first?.data == sampleFailed)
        #expect(camera.setCaptureAllowed(false).isEmpty)
        #expect(camera.sampleReply(Data([42])) == nil)
        #expect(camera.receive(Data([2, 13, 0]), on: 2).first?.data == Data([2, 14]) + hd)
        #expect(camera.receive(sampleRequest, on: 2).first?.data == sampleFailed)
        #expect(camera.receive(Data([2, 15, 0]) + vga, on: 2).first?.data == Data([2, 2, 1, 0, 0, 0]))
        #expect(camera.pendingSamples == 0)
        #expect(camera.setCaptureAllowed(true).isEmpty)
        #expect(camera.stream?.width == 1280)
        #expect(camera.receive(sampleRequest, on: 2).isEmpty)
        #expect(camera.sampleReply(Data([1]))?.channelID == 2)
        _ = camera.receive(Data([2, 15, 0]) + vga, on: 4)
        #expect(camera.setCaptureAllowed(false).first?.channelID == 4)
        #expect(camera.startReplies(true).isEmpty)
        #expect(camera.stream == nil)
    }

    @Test("AVCC to Annex B inserts parameter sets on IDR only; rejects broken NAL lengths")
    func conversion() throws {
        let sets = [Data([0x67, 42]), Data([0x68, 43])]
        let idr = Data([0, 0, 0, 2, 6, 1, 0, 0, 0, 2, 0x65, 44])
        let wire = try #require(CameraH264.annexB(idr, lengthBytes: 4, parameterSets: sets))
        #expect(RDPH264AnnexB.nalUnitTypes(from: wire) == [7, 8, 6, 5])
        #expect(RDPH264AnnexB.sample(from: wire).sequenceParameterSet == sets[0])
        #expect(CameraH264.annexB(idr, lengthBytes: 4, parameterSets: []) == nil)
        let delta = Data([0, 0, 0, 1, 0x41, 42])
        #expect(CameraH264.annexB(Data([2, 0x41, 42]), lengthBytes: 1, parameterSets: sets) == delta)
        #expect(CameraH264.annexB(Data([0, 2, 0x41, 42]), lengthBytes: 2, parameterSets: sets) == delta)
        for count in 0..<idr.count {
            #expect(CameraH264.annexB(idr.prefix(count), lengthBytes: 4, parameterSets: sets) == nil)
        }
        #expect(CameraH264.annexB(Data(count: 4), lengthBytes: 4, parameterSets: sets) == nil)
        #expect(CameraH264.annexB(idr, lengthBytes: 3, parameterSets: sets) == nil)
    }

    @Test("RDPKit DATA_FIRST reassembles a camera picture larger than UInt16.max",
          arguments: [CameraCodec.mjpeg, .h264])
    func fragmentation(codec: CameraCodec) throws {
        var camera = try streaming(codec: codec)
        _ = camera.receive(sampleRequest)
        let sample = switch codec {
        case .h264: Data([0, 0, 0, 1, 0x65]) + Data(repeating: 42, count: 70_000)
        case .mjpeg: Data([0xff, 0xd8]) + Data(repeating: 42, count: 70_000) + Data([0xff, 0xd9])
        }
        let response = camera.sample(sample)
        let packet = try #require(response)
        let parts = RDPDynamicVirtualChannelDataPacketizer(channelID: 300, payload: packet).encodedPDUs()
        let first = try #require(try RDPDynamicVirtualChannelDataFirstPDU.parseIfPresent(from: parts[0]))
        #expect(first.totalLength == UInt32(3 + sample.count))
        #expect(first.channelID == 300)
        var restored = first.payload
        for part in parts.dropFirst() {
            let pdu = try #require(try RDPDynamicVirtualChannelDataPDU.parseIfPresent(from: part))
            #expect(pdu.channelID == 300)
            restored.append(pdu.payload)
        }
        #expect(restored == Data([2, 18, 0]) + sample)
    }
}
