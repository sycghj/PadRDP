import Foundation
import PadRDPCore
import Testing

@Suite("Profile migration and session recovery")
struct SessionPolicyTests {
    @Test("Old profiles retain their identity and never opt into automatic sharing or reconnection")
    func migration() throws {
        let old = ConnectionProfile(name: "Test", host: "desktop.example.invalid",
                                    audioPlaybackEnabled: true, microphoneRedirectionEnabled: true,
                                    cameraRedirectionEnabled: true)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var json = try #require(JSONSerialization.jsonObject(with: encoder.encode(old)) as? [String: Any])
        #expect(json["clipboardChannelEnabled"] as? Bool == false)
        #expect(json["automaticClipboard"] == nil)
        #expect(json["backgroundPolicy"] == nil)
        json["clipboardChannelEnabled"] = true
        let on = json
        json.removeValue(forKey: "clipboardChannelEnabled")
        let data = try JSONSerialization.data(withJSONObject: [json, on])
        let profiles = try decoder.decode([ConnectionProfile].self, from: data)
        #expect(profiles.map(\.clipboardMode) == [.off, .manual])
        #expect(profiles.allSatisfy {
            $0.id == old.id && $0.backgroundConnectionPolicy == .keep && $0.audioPlaybackEnabled
                && $0.microphoneRedirectionEnabled && $0.cameraRedirectionEnabled
        })
        #expect(ConnectionProfile.starterProfiles.allSatisfy { !$0.clipboardChannelEnabled })
        var config = profiles[1]
        config.clipboardMode = .automatic
        config.backgroundConnectionPolicy = .resume
        let saved = try decoder.decode(ConnectionProfile.self, from: encoder.encode(config))
        #expect(saved == config)
        #expect(saved.clipboardMode == .automatic)
        config.clipboardChannelEnabled = false
        #expect(config.clipboardMode == .off)
        config.clipboardChannelEnabled = true
        #expect(config.clipboardMode == .manual)
        config.backgroundConnectionPolicy = .disconnect
        let next = try decoder.decode(ConnectionProfile.self, from: encoder.encode(config))
        #expect(next.backgroundConnectionPolicy == .disconnect)
    }

    @Test("Home indicator and permission overlays do not arm a reconnect or disconnect",
          arguments: BackgroundPolicy.allCases)
    func focus(_ policy: BackgroundPolicy) {
        var state = BackgroundSession(policy: policy)
        #expect(state.activity(.inactive) == .none)
        #expect(state.activity(.active) == .none)
        #expect(state.ended(wasConnected: true, transient: true, active: true) == .none)
        #expect(state.activity(.inactive) == .none)
        let expected: BackgroundSession.Action = policy == .disconnect ? .disconnect : .none
        #expect(state.activity(.background) == expected)
        #expect(state.activity(.background) == .none)
        #expect(state.activity(.inactive) == .none)
        #expect(state.ended(wasConnected: true, transient: true, active: false)
                == (policy == .resume ? .waitForForeground : .none))
        #expect(state.activity(.inactive) == .none)
        #expect(state.activity(.active) == (policy == .resume ? .reconnect : .none))
        #expect(state.activity(.active) == .none)
        #expect(state.ended(wasConnected: true, transient: true, active: true) == .none)
    }

    @Test("Only a previously established connection can retry a transient failure")
    func noLoop() {
        for (connected, transient) in [(false, true), (true, false)] {
            var state = BackgroundSession(policy: .resume)
            #expect(state.activity(.background) == .none)
            #expect(state.ended(wasConnected: connected, transient: transient, active: false) == .none)
            #expect(state.activity(.active) == .none)
        }
    }

    @Test("A delayed socket failure gets one foreground retry, and duplicate wakes cannot extend it")
    func delayedFailure() {
        let start = ContinuousClock.now
        var state = BackgroundSession(policy: .resume)
        #expect(state.activity(.background) == .none)
        #expect(state.activity(.active, now: start) == .none)
        #expect(state.activity(.active, now: start.advanced(by: .seconds(30))) == .none)
        var expired = state
        #expect(expired.ended(wasConnected: true, transient: true, active: true,
                              now: start.advanced(by: .seconds(41))) == .none)
        #expect(state.ended(wasConnected: true, transient: true, active: true,
                            now: start.advanced(by: .seconds(15))) == .reconnect)
        #expect(state.ended(wasConnected: true, transient: true, active: true) == .none)
    }
}
