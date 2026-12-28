import PadRDPCore
import RDPKit
import Testing

@Suite("Mouse buttons and Windows XBUTTON passthrough")
struct PointerButtonTests {
    private let point = RDPRemotePoint(x: 42, y: 81)
    private let center = RDPRemotePoint(x: 400, y: 300)

    private func buttons(_ numbers: Set<Int>, indirect: Bool = true) -> Set<RDPPointerButton> {
        PointerButtonRouter.touchButtons(isIndirect: indirect, hasMask: !numbers.isEmpty) { numbers.contains($0) }
    }

    @Test("Only a finger or a maskless tap defaults to left; high buttons never do")
    func mapping() {
        #expect(buttons([]) == [.left])
        #expect(buttons([4], indirect: false) == [.left])
        #expect(buttons([1, 2, 3]) == [.left, .right, .middle])
        #expect(buttons([4]) == [.extended1])
        #expect(buttons([5]) == [.extended2])
        #expect(buttons([6]) == [])
        #expect(buttons([1, 3, 4, 5, 7]) == [.left, .middle, .extended1, .extended2])
        #expect(PointerButtonRouter.auxiliaryButtons == [.extended1, .extended2])
    }

    @Test("UIKit drag, partial release and cancellation emit only changed buttons")
    func drag() {
        var router = PointerButtonRouter()
        #expect(router.updateTouch(buttons([1, 4])) == [.down(.left), .down(.extended1)])
        #expect(router.updateTouch(buttons([1, 4])).isEmpty)
        #expect(router.updateTouch(buttons([1, 5])) == [.up(.extended1), .down(.extended2)])
        #expect(router.updateTouch(buttons([5])) == [.up(.left)])
        #expect(router.updateTouch([]) == [.up(.extended2)])
        #expect(router.updateTouch([]).isEmpty)
    }

    @Test("Each bound auxiliary button has one source, even with late UIKit echoes")
    func mixedSources() {
        let input = MouseButton()
        let id = ObjectIdentifier(input)
        var router = PointerButtonRouter()
        #expect(router.bindAuxiliary([id: .extended1]).isEmpty)
        #expect(router.updateTouch(buttons([4])).isEmpty)
        #expect(router.updateAuxiliary(id, pressed: true) == [.down(.extended1)])
        #expect(router.updateAuxiliary(id, pressed: true).isEmpty)
        #expect(router.updateTouch(buttons([2, 4, 5])) == [.down(.right), .down(.extended2)])
        #expect(router.updateTouch([]) == [.up(.right), .up(.extended2)])
        #expect(router.updateAuxiliary(id, pressed: false) == [.up(.extended1)])
        #expect(router.updateTouch(buttons([4])).isEmpty)
        #expect(router.updateTouch([]).isEmpty)
        #expect(router.updateAuxiliary(id, pressed: false).isEmpty)
    }

    @Test("Disconnect releases the last owner only, ignores stale callbacks and restores UIKit")
    func hotPlug() {
        let mouseA = MouseButton(), mouseB = MouseButton()
        let a = ObjectIdentifier(mouseA), b = ObjectIdentifier(mouseB)
        var router = PointerButtonRouter()
        #expect(router.updateTouch(buttons([1, 4])) == [.down(.left), .down(.extended1)])
        #expect(router.bindAuxiliary([a: .extended1, b: .extended1]) == [.up(.extended1)])
        #expect(router.updateAuxiliary(a, pressed: true) == [.down(.extended1)])
        #expect(router.updateAuxiliary(b, pressed: true).isEmpty)
        #expect(router.bindAuxiliary([b: .extended1]).isEmpty)
        #expect(router.bindAuxiliary([:]) == [.up(.extended1)])
        #expect(router.updateAuxiliary(b, pressed: true).isEmpty)
        #expect(router.updateTouch([]) == [.up(.left)])
        #expect(router.updateTouch(buttons([4])) == [.down(.extended1)])
    }

    @Test("Focus reset forgets held buttons but preserves source ownership; disconnect also clears UIKit sides")
    func resetAndDisconnect() {
        let input = MouseButton()
        let id = ObjectIdentifier(input)
        var router = PointerButtonRouter()
        _ = router.bindAuxiliary([id: .extended1])
        _ = router.updateAuxiliary(id, pressed: true)
        _ = router.updateTouch(buttons([1, 5]))
        router.reset()
        #expect(router.updateTouch([]).isEmpty)
        #expect(router.updateAuxiliary(id, pressed: false).isEmpty)
        #expect(router.updateTouch(buttons([4])).isEmpty)
        #expect(router.updateAuxiliary(id, pressed: true) == [.down(.extended1)])
        #expect(router.updateTouch(buttons([1, 5])) == [.down(.left), .down(.extended2)])
        #expect(router.bindAuxiliary([:], mouseDisconnected: true) == [.up(.extended1), .up(.extended2)])
        #expect(router.updateTouch([]) == [.up(.left)])
    }

    @Test("GC-only first press uses the viewport center; subsequent edges follow the pointer")
    func coordinates() {
        var state = RDPInputStateTracker()
        #expect(state.buttonTransition(.extended1, isDown: true, at: nil) == nil)
        #expect(state.buttonTransition(.extended1, isDown: true, at: nil, fallback: center)
            == .pointerButton(button: .extended1, isDown: true, x: 400, y: 300))
        #expect(state.buttonTransition(.extended1, isDown: true, at: nil, fallback: center) == nil)
        _ = state.pointerMove(to: point)
        #expect(state.buttonTransition(.extended2, isDown: true, at: nil, fallback: center)
            == .pointerButton(button: .extended2, isDown: true, x: 42, y: 81))
        #expect(state.buttonTransition(.extended1, isDown: false, at: nil)
            == .pointerButton(button: .extended1, isDown: false, x: 42, y: 81))
        #expect(state.buttonTransition(.extended1, isDown: false, at: point) == nil)
    }

    @Test("Focus loss releases both side buttons and keys once; a late physical up stays local")
    func focusLoss() {
        var arbiter = KeyboardEventArbiter()
        _ = arbiter.setGate(open: true)
        _ = arbiter.receive(usage: HIDKeyboardUsage.leftShift, transition: .down, from: .uiKit)
        for button in PointerButtonRouter.auxiliaryButtons {
            _ = arbiter.inputState.buttonTransition(button, isDown: true, at: point)
        }
        #expect(arbiter.setGate(open: false).events == [
            .pointerButton(button: .extended1, isDown: false, x: 42, y: 81),
            .pointerButton(button: .extended2, isDown: false, x: 42, y: 81),
            .keyboard(scancode: WindowsScancode.leftShift, isReleased: true),
        ])
        #expect(arbiter.releaseAll(reason: .focusLost).events.isEmpty)
        _ = arbiter.setGate(open: true)
        #expect(arbiter.inputState.buttonTransition(.extended1, isDown: false, at: point) == nil)
        #expect(arbiter.inputState.buttonTransition(.extended1, isDown: true, at: nil) != nil)
        #expect(arbiter.releaseAll(reason: .sessionEnded).events.count == 1)
    }
}

private final class MouseButton {}
