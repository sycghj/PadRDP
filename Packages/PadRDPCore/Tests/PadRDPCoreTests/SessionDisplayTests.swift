import Foundation
import PadRDPCore
import Testing

@Suite("Session display recovery and toolbar movement")
struct SessionDisplayTests {
    @Test("Temporary system focus changes never clear, rebuild or request a keyframe")
    func transientFocusChanges() {
        var state = SessionDisplayState<Int>()
        #expect(state.setActivity(.active) == .none)
        state.receive(0)
        for frame in 1...10 {
            // UIKit and SwiftUI can report the same interruption in either order.
            #expect(state.setActivity(.inactive) == .none)
            #expect(state.setActivity(.inactive) == .none)
            #expect(!state.isActive)
            #expect(state.canPresent)
            #expect(state.visibleFrame == frame - 1)
            state.receive(frame)
            #expect(state.visibleFrame == frame)
            #expect(state.setActivity(.active) == .none)
            #expect(state.setActivity(.active) == .none)
            #expect(state.isActive)
            #expect(state.takeRefreshRequest() == false)
        }
        #expect(state.takeRefreshRequest(manual: true) == true)
    }

    @Test("Background after focus loss clears once and restores once on activation")
    func backgroundAfterInterruption() {
        var state = SessionDisplayState<Int>()
        state.setActivity(.active)
        state.receive(1)
        #expect(state.setActivity(.inactive) == .none)
        #expect(state.setActivity(.background) == .clear)
        #expect(state.setActivity(.background) == .none)
        state.receive(2)
        #expect(state.setActivity(.inactive) == .none)
        #expect(!state.isActive)
        #expect(!state.canPresent)
        #expect(state.visibleFrame == nil)
        #expect(state.setActivity(.active) == .restore)
        #expect(state.visibleFrame == 2)
        #expect(state.setActivity(.active) == .none)
        #expect(state.takeRefreshRequest() == true)
        #expect(state.takeRefreshRequest() == false)
    }

    @Test("Only a pending background refresh can survive a temporary focus interruption")
    func delayedDisplayControl() {
        var state = SessionDisplayState<Int>()
        state.setActivity(.active)
        state.receive(1)
        for cycle in 1...2 {
            #expect(state.setActivity(.background) == .clear)
            #expect(state.setActivity(.active) == .restore)
            // Display Control becomes ready while the foreground scene is inactive.
            #expect(state.setActivity(.inactive) == .none)
            #expect(state.takeRefreshRequest() == false)
            if cycle == 2 { state.receive(2) }
            #expect(state.setActivity(.active) == .none)
            #expect(state.takeRefreshRequest() == (cycle == 1))
            #expect(state.takeRefreshRequest() == false)
        }
    }

    @Test("An idle desktop is replayable after suspension, even with no new decoded frames")
    func foregroundReplay() {
        var state = SessionDisplayState<Int>()
        #expect(state.visibleFrame == nil)
        #expect(state.setActivity(.active) == .none)
        #expect(state.isActive)
        #expect(state.takeRefreshRequest() == false)
        state.receive(1)
        #expect(state.setActivity(.background) == .clear)
        #expect(!state.isActive)
        #expect(state.visibleFrame == nil)
        #expect(state.takeRefreshRequest(manual: true) == false)
        #expect(state.setActivity(.active) == .restore)
        #expect(state.visibleFrame == 1)
        #expect(state.setActivity(.active) == .none)
        #expect(state.takeRefreshRequest() == true)
        #expect(state.takeRefreshRequest() == false)
        #expect(state.takeRefreshRequest(manual: true) == true)
    }

    @Test("Keep only the latest inactive frame; a live frame supersedes delayed display control")
    func lateFramesAndReconnect() {
        var state = SessionDisplayState<Int>()
        state.receive(1)
        state.receive(2)
        #expect(state.visibleFrame == nil)
        #expect(state.setActivity(.active) == .restore)
        #expect(state.visibleFrame == 2)
        state.receive(3)
        #expect(state.takeRefreshRequest() == false)
        state.setActivity(.background)
        state.setActivity(.active)
        state.clear()
        #expect(state.visibleFrame == nil)
        #expect(state.takeRefreshRequest() == false)
        #expect(state.takeRefreshRequest(manual: true) == false)
        state.receive(4)
        #expect(state.visibleFrame == 4)
    }

    @Test("The entire pill stays on screen when dragged, folded, expanded and rotated")
    func boundedPlacement() {
        let area = CGSize(width: 800, height: 600)
        let badge = CGSize(width: 300, height: 44)
        let grip = CGSize(width: 44, height: 44)
        let start = SessionToolbarPlacement()
        #expect(start.center(in: area, bar: badge) == CGPoint(x: 400, y: 22))
        let drag = start.moved(by: CGSize(width: 100, height: 120), in: area, bar: badge)
        #expect(drag.center(in: area, bar: badge) == CGPoint(x: 500, y: 142))
        let pinned = drag.moved(by: CGSize(width: 900, height: 900), in: area, bar: badge)
        #expect(pinned.center(in: area, bar: grip) == CGPoint(x: 778, y: 578))
        let portrait = CGSize(width: 600, height: 800)
        #expect(pinned.center(in: portrait, bar: badge) == CGPoint(x: 450, y: 778))
        let expanded = CGSize(width: 600, height: 44)
        let top = pinned.moved(by: CGSize(width: -900, height: -900), in: portrait, bar: expanded)
        #expect(top.center(in: portrait, bar: expanded) == CGPoint(x: 300, y: 22))
        #expect(top.center(in: portrait, bar: grip) == CGPoint(x: 578, y: 22))
        #expect(top.center(in: .zero, bar: grip) == .zero)
    }
}
