import Foundation
import PadRDPCore
import Testing

@Suite("MS-RDPEAI microphone redirection")
struct AudioInputTests {
    private let version = Data([1, 2, 0, 0, 0])
    private let incoming = Data([5])
    private let mono = Data([1, 0, 1, 0, 0x80, 0x3e, 0, 0, 0, 0x7d, 0, 0, 2, 0, 16, 0, 0, 0])
    private let stereo = Data([1, 0, 2, 0, 0x44, 0xac, 0, 0, 0x10, 0xb1, 2, 0, 4, 0, 16, 0, 0, 0])
    private let compressed = Data([17, 0, 1, 0, 0x80, 0x3e, 0, 0, 0, 0, 0, 0, 0, 1, 4, 0, 2, 0, 0xf9, 1])
    private let open = Data([3, 160, 0, 0, 0, 0, 0, 0, 0])
    private let change = Data([7, 0, 0, 0, 0])
    private let success = Data([4, 0, 0, 0, 0])

    private func offer(_ formats: [Data]) -> Data {
        formats.reduce(Data([2, UInt8(formats.count), 0, 0, 0, 0, 0, 0, 0x80]), +)
    }

    private func negotiate() -> AudioInputChannel {
        var channel = AudioInputChannel()
        #expect(channel.receive(version) == [version])
        let response = Data([2, 2, 0, 0, 0, 45, 0, 0, 0]) + mono + stereo
        #expect(channel.receive(offer([compressed, mono, stereo]) + Data([9, 8])) == [incoming, response])
        return channel
    }

    @Test("Windows OPEN uses filtered format index, not its trailing device suggestion")
    func windowsOpen() throws {
        var channel = negotiate()
        let request = Data([3, 0x9d, 8, 0, 0, 1, 0, 0, 0]) + mono
        #expect(channel.receive(request).isEmpty)
        #expect(channel.isOpening)
        #expect(channel.stream?.sampleRate == 44100)
        #expect(channel.stream?.framesPerPacket == 2205)
        let voice = Data([0x34, 0x12]) + Data(repeating: 0xff, count: 4408)
        #expect(channel.packetize(voice).isEmpty)
        #expect(channel.captureStarted(.success) == [Data([7, 1, 0, 0, 0]), success])
        let packets = channel.packetize(voice)
        try #require(packets.count == 2)
        #expect(packets[0] == incoming)
        #expect(packets[1].count == 8821)
        #expect(packets[1].prefix(5) == Data([6, 0x34, 0x12, 0x34, 0x12]))
    }

    @Test("No samples after denied/failed OPEN; retry without a new DVC")
    func retry() {
        var channel = negotiate()
        #expect(channel.receive(open).isEmpty)
        #expect(channel.captureStarted(.accessDenied) == [change, Data([4, 5, 0, 7, 0x80])])
        #expect(channel.stream == nil)
        #expect(channel.packetize(Data(count: 320)).isEmpty)
        #expect(channel.receive(open).isEmpty)
        #expect(channel.captureStarted(.deviceFailure) == [change, Data([4, 5, 0x40, 0, 0x80])])
        #expect(channel.receive(open).isEmpty)
        #expect(channel.captureStarted(.success) == [change, success])
    }

    @Test("Mute, interruption and resume discard partial audio, without another OPEN_REPLY")
    func suspend() {
        var channel = negotiate()
        _ = channel.receive(open)
        _ = channel.captureStarted(.success)
        #expect(channel.packetize(Data(repeating: 42, count: 300)).isEmpty)
        channel.suspend()
        #expect(!channel.isCapturing)
        #expect(channel.packetize(Data(count: 320)).isEmpty)
        #expect(channel.captureStarted(.success).isEmpty)
        #expect(channel.packetize(Data([1])).isEmpty)
        #expect(channel.packetize(Data(count: 20)).isEmpty)
        let packet = Data([6]) + Data(count: 320)
        #expect(channel.packetize(Data(count: 620)) == [incoming, packet, incoming, packet])
    }

    @Test("Backpressure drops the old partial packet without stopping the device")
    func congestion() {
        var channel = negotiate()
        _ = channel.receive(open)
        _ = channel.captureStarted(.success)
        _ = channel.packetize(Data(repeating: 42, count: 300))
        channel.discardPartialPacket()
        #expect(channel.packetize(Data(count: 20)).isEmpty)
        #expect(channel.packetize(Data(count: 300)) == [incoming, Data([6]) + Data(count: 320)])
    }

    @Test("Format change drains old frames, switches rate, acknowledges once and waits for restart")
    func switchFormat() {
        var channel = negotiate()
        _ = channel.receive(open)
        _ = channel.captureStarted(.success)
        _ = channel.packetize(Data(count: 100))
        #expect(channel.receive(Data([7, 4, 0, 0, 0])).isEmpty)
        #expect(channel.receive(change) == [change])
        #expect(channel.isCapturing)
        let stereoChange = Data([7, 1, 0, 0, 0])
        #expect(channel.receive(stereoChange) == [stereoChange])
        #expect(channel.stream?.channels == 2)
        #expect(!channel.isCapturing)
        #expect(channel.captureStarted(.success).isEmpty)
        #expect(channel.packetize(Data(count: 220)).isEmpty)
        #expect(channel.packetize(Data(count: 100)) == [incoming, Data([6]) + Data(count: 640)])
    }

    @Test("Malformed or out-of-order input cannot authorize capture or poison negotiation")
    func malformed() {
        var channel = AudioInputChannel()
        #expect(channel.receive(open).isEmpty)
        #expect(channel.receive(Data([1, 0, 0, 0, 0])).isEmpty)
        #expect(channel.receive(Data([1, 1, 0, 0, 0])) == [version])
        #expect(channel.receive(Data([2, 255, 255, 255, 255, 0, 0, 0, 0])).isEmpty)
        let input = offer([mono, compressed])
        for length in 0..<input.count { #expect(channel.receive(input.prefix(length)).isEmpty) }
        #expect(channel.receive(input).count == 2)
        #expect(channel.receive(change).isEmpty)
        #expect(channel.receive(open + Data([0])).isEmpty)
        #expect(channel.receive(Data([3, 160, 0, 0, 0, 1, 0, 0, 0])).isEmpty)
        #expect(channel.receive(Data([3, 255, 255, 255, 255, 0, 0, 0, 0])).last == Data([4, 0x57, 0, 7, 0x80]))
        #expect(channel.stream == nil)
        #expect(channel.receive(open).isEmpty)
        #expect(channel.isOpening)
    }

    @Test("Non-PCM and invalid PCM offers produce an empty list, not a fabricated format")
    func unsupported() {
        var channel = AudioInputChannel()
        _ = channel.receive(version)
        var invalid = mono
        invalid[12] = 4
        let reply = channel.receive(offer([compressed, invalid]))
        #expect(reply == [incoming, Data([2, 0, 0, 0, 0, 9, 0, 0, 0])])
        #expect(channel.hasNoSupportedFormat)
        #expect(channel.receive(open).isEmpty)
        #expect(channel.stream == nil)
    }

    @Test("Extensible PCM subformat and full Windows capture hint")
    func extensible() {
        var channel = AudioInputChannel()
        _ = channel.receive(version)
        var extended = stereo
        extended[0] = 0xfe
        extended[1] = 0xff
        extended[16] = 22
        extended += Data([16, 0, 3, 0, 0, 0, 1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113])
        var float = extended
        float[24] = 3
        let reply = channel.receive(offer([float, extended]))
        #expect(reply == [incoming, Data([2, 1, 0, 0, 0, 49, 0, 0, 0]) + extended])
        #expect(channel.receive(open + extended).isEmpty)
        #expect(channel.isOpening)
    }
}
