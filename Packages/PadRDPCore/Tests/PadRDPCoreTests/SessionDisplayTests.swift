import Foundation
import PadRDPCore
import Testing

@Suite("Session display recovery and toolbar movement")
struct SessionDisplayTests {
    @Test("An idle desktop is replayable after suspension, even with no new decoded frames")
    func foregroundReplay() {
        var state = SessionDisplayState<Int>()
        #expect(state.visibleFrame == nil)
        #expect(state.setActive(true) == true)
        #expect(state.takeRefreshRequest() == false)
        state.receive(1)
        #expect(state.setActive(false) == true)
        #expect(state.visibleFrame == nil)
        #expect(state.takeRefreshRequest(manual: true) == false)
        #expect(state.setActive(true) == true)
        #expect(state.visibleFrame == 1)
        #expect(state.setActive(true) == false)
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
        state.setActive(true)
        #expect(state.visibleFrame == 2)
        state.receive(3)
        #expect(state.takeRefreshRequest() == false)
        state.setActive(false)
        state.setActive(true)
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
