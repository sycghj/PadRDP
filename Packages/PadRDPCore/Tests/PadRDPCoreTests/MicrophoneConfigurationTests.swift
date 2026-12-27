import Foundation
import PadRDPCore
@testable import RDPKit
import Testing

@Suite("Microphone opt-in and Client Info flags")
struct MicrophoneConfigurationTests {
    @Test("Pre-microphone profiles retain UUID, host and playback; opt-in round trips")
    func legacyProfile() throws {
        var profile = ConnectionProfile(name: "Test", host: "example.invalid", audioPlaybackEnabled: true)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var object = try #require(JSONSerialization.jsonObject(with: encoder.encode(profile)) as? [String: Any])
        object.removeValue(forKey: "microphoneEnabled")
        let old = try decoder.decode(ConnectionProfile.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old == profile)
        #expect(!old.microphoneRedirectionEnabled)
        profile.microphoneRedirectionEnabled = true
        let profiles = try decoder.decode([ConnectionProfile].self, from: encoder.encode([profile, old]))
        #expect(profiles == [profile, old])
        #expect(profiles.first?.microphoneRedirectionEnabled == true)
        #expect(ConnectionProfile.starterProfiles.allSatisfy { !$0.microphoneRedirectionEnabled })
    }

    @Test("RDPKit fragments and restores an actual 50 ms Windows microphone PDU")
    func fragmentation() throws {
        var audio = AudioInputChannel()
        _ = audio.receive(Data([1, 2, 0, 0, 0]))
        let stereo = Data([1, 0, 2, 0, 0x44, 0xac, 0, 0, 0x10, 0xb1, 2, 0, 4, 0, 16, 0, 0, 0])
        _ = audio.receive(Data([2, 1, 0, 0, 0, 0, 0, 0, 0]) + stereo)
        _ = audio.receive(Data([3, 0x9d, 8, 0, 0, 0, 0, 0, 0]) + stereo)
        _ = audio.captureStarted(.success)
        let messages = audio.packetize(Data((0..<4410).map { UInt8(truncatingIfNeeded: $0) }))
        try #require(messages.count == 2)
        let fragments = RDPDynamicVirtualChannelDataPacketizer(channelID: 3, payload: messages[1]).encodedPDUs()
        try #require(fragments.count > 1)
        let first = try #require(try RDPDynamicVirtualChannelDataFirstPDU.parseIfPresent(from: fragments[0]))
        #expect(first.totalLength == 8821)
        var restored = first.payload
        for fragment in fragments.dropFirst() {
            let part = try #require(try RDPDynamicVirtualChannelDataPDU.parseIfPresent(from: fragment))
            #expect(part.channelID == 3)
            restored.append(part.payload)
        }
        #expect(restored == messages[1])
    }

    @Test("AUDIO_INPUT alone opts into INFO_AUDIOCAPTURE without enabling playback or clipboard",
          arguments: [false, true], [false, true])
    func flags(capture: Bool, playback: Bool) throws {
        var config = RDPConnectionConfiguration(host: "example.invalid", clipboardEnabled: false,
                                                audioPlaybackEnabled: playback, customDynamicChannels: ["other"])
        #expect(!config.audioCaptureEnabled)
        if capture { config.customDynamicChannels.insert(RDPConnectionConfiguration.audioInputChannelName) }
        #expect(config.customDynamicChannels.contains("AUDIO_INPUT") == capture)
        #expect(config.audioCaptureEnabled == capture)
        let names = config.staticVirtualChannels.map(\.name)
        #expect(names.contains("drdynvc"))
        #expect(!names.contains("cliprdr"))
        #expect(names.contains("rdpdr") == (playback || capture))
        #expect(names.contains("rdpsnd") == (playback || capture))
        let info = RDPClientInfoPDU(credentials: nil, audioPlaybackEnabled: config.audioPlaybackEnabled,
                                    audioCaptureEnabled: config.audioCaptureEnabled)
        let data = try info.encodedPDUData()
        // 4-byte security header + 4-byte CodePage, then little-endian flags.
        #expect((data[10] & 0x20 != 0) == capture)
        #expect((data[10] & 0x08 == 0) == playback)
    }
}
