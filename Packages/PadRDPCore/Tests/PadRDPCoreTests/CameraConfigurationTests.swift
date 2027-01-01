import Foundation
import PadRDPCore
@testable import RDPKit
import Testing

@Suite("Camera opt-in")
struct CameraConfigurationTests {
    @Test("Old profiles retain their keychain identity and audio choices; camera defaults off")
    func profile() throws {
        let old = ConnectionProfile(name: "Test", host: "example.invalid", audioPlaybackEnabled: true,
                                    microphoneRedirectionEnabled: true)
        let encoder = JSONEncoder()
        let legacy = try encoder.encode(old)
        #expect(!String(decoding: legacy, as: UTF8.self).contains("cameraEnabled"))
        var profile = try JSONDecoder().decode(ConnectionProfile.self, from: legacy)
        #expect(profile == old)
        #expect(!profile.cameraRedirectionEnabled)
        #expect(ConnectionProfile.starterProfiles.allSatisfy { !$0.cameraRedirectionEnabled })
        profile.cameraRedirectionEnabled = true
        var saved = try JSONDecoder().decode(ConnectionProfile.self, from: encoder.encode(profile))
        #expect(saved.cameraRedirectionEnabled)
        #expect(saved.cameraCodec == .mjpeg)
        saved.cameraCodec = .h264
        saved = try JSONDecoder().decode(ConnectionProfile.self, from: encoder.encode(saved))
        #expect(saved.cameraCodec == .h264)
        #expect(saved.cameraRedirectionEnabled)
        saved.cameraCodec = .mjpeg
        saved.cameraRedirectionEnabled = false
        #expect(saved == old)
    }

    @Test("Camera DVCs neither enable audio nor replace microphone or custom listeners", arguments: [false, true])
    func channels(microphone: Bool) {
        var config = RDPConnectionConfiguration(host: "example.invalid", clipboardEnabled: false,
                                                audioPlaybackEnabled: false, customDynamicChannels: ["other"])
        if microphone { config.customDynamicChannels.insert(RDPConnectionConfiguration.audioInputChannelName) }
        let original = config.staticVirtualChannels.map(\.name)
        config.customDynamicChannels.formUnion(CameraEnumerator.channels)
        #expect(config.customDynamicChannels.contains("other"))
        #expect(config.audioCaptureEnabled == microphone)
        #expect(config.staticVirtualChannels.map(\.name) == original)
        #expect(original.contains("drdynvc"))
    }
}
