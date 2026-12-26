import Foundation
import PadRDPCore
import RDPKit
import Testing

@Suite("User-defined physical key mappings")
struct KeyMappingTests {
    private typealias HID = HIDKeyboardUsage
    private let f1 = RDPKeyboardScancode(code: 0x3B)
    private let shortcut = KeyMapping(
        source: KeyChord(HID.digit1, modifiers: [.alt]),
        target: KeyChord(HID.f1, modifiers: [.shift])
    )

    private func opened(_ mappings: [KeyMapping]) -> KeyboardEventArbiter {
        var arbiter = KeyboardEventArbiter(configuration: KeyRemapConfiguration(mappings: mappings))
        _ = arbiter.setGate(open: true)
        return arbiter
    }

    @Test("Windows-mode Shift+F1 stays native, including right Shift")
    func nativeF1() {
        var arbiter = opened([shortcut])
        #expect(arbiter.down(HID.rightShift) == [.keyboard(scancode: WindowsScancode.rightShift, isReleased: false)])
        #expect(arbiter.down(HID.f1) == [.keyboard(scancode: f1, isReleased: false)])
        #expect(arbiter.up(HID.f1) == [.keyboard(scancode: f1, isReleased: true)])
        #expect(arbiter.up(HID.rightShift) == [.keyboard(scancode: WindowsScancode.rightShift, isReleased: true)])
    }

    @Test("Option+1 sends exactly one Shift+F1 without Alt, then restores held right Alt")
    func atomicChord() {
        var arbiter = opened([shortcut])
        _ = arbiter.down(HID.rightAlt)
        let events = arbiter.down(HID.digit1)
        #expect(events == [
            .keyboard(scancode: WindowsScancode.rightAlt, isReleased: true),
            .keyboard(scancode: WindowsScancode.leftShift, isReleased: false),
            .keyboard(scancode: f1, isReleased: false),
            .keyboard(scancode: f1, isReleased: true),
            .keyboard(scancode: WindowsScancode.leftShift, isReleased: true),
            .keyboard(scancode: WindowsScancode.rightAlt, isReleased: false),
        ])
        #expect(arbiter.down(HID.digit1).isEmpty)
        #expect(arbiter.receive(usage: HID.digit1, transition: .down, from: .gameController).events.isEmpty)
        #expect(arbiter.repeatTick().isEmpty)
        #expect(arbiter.up(HID.rightAlt) == [.keyboard(scancode: WindowsScancode.rightAlt, isReleased: true)])
        #expect(arbiter.up(HID.digit1).isEmpty)
        #expect(arbiter.releaseAll(reason: .focusLost).events.isEmpty)
    }

    @Test("An extra modifier prevents matching; keyboard snapshots cannot trigger a shortcut")
    func exactModifiers() {
        var arbiter = opened([shortcut])
        let one = RDPKeyboardScancode(code: 0x02)
        _ = arbiter.receive(usage: HID.leftAlt, transition: .down, from: .gameController)
        #expect(arbiter.down(HID.digit1) == [.keyboard(scancode: one, isReleased: false)])
        _ = arbiter.up(HID.digit1)
        _ = arbiter.down(HID.leftAlt)
        _ = arbiter.down(HID.leftShift)
        #expect(arbiter.down(HID.digit1) == [.keyboard(scancode: one, isReleased: false)])
    }

    @Test("Physical Command matches before its global role, sharing existing target modifiers")
    func physicalSourceAndHeldTarget() {
        let rule = KeyMapping(
            source: KeyChord(HID.keyA, modifiers: [.command, .shift]),
            target: KeyChord(HID.f1, modifiers: [.control, .shift])
        )
        var arbiter = opened([rule])
        _ = arbiter.updateConfiguration(KeyRemapConfiguration(commandRole: .control, mappings: [rule]))
        _ = arbiter.down(HID.leftGUI)
        _ = arbiter.down(HID.rightShift)
        #expect(arbiter.down(HID.keyA) == [
            .keyboard(scancode: f1, isReleased: false), .keyboard(scancode: f1, isReleased: true),
        ])
        #expect(arbiter.setGate(open: false).events.count == 2)
        #expect(arbiter.quarantinedUsages.contains(HID.keyA))
        #expect(arbiter.up(HID.keyA).isEmpty)
        #expect(arbiter.down(HID.f1).isEmpty)
    }

    @Test("Single-key mappings hold and repeat their target; shared remote keys release once")
    func mappedHold() {
        let rule = KeyMapping(source: KeyChord(HID.keyA), target: KeyChord(HID.f1))
        var arbiter = opened([rule])
        #expect(arbiter.down(HID.keyA) == [.keyboard(scancode: f1, isReleased: false)])
        #expect(arbiter.repeatTick() == [.keyboard(scancode: f1, isReleased: false, wasDown: true)])
        _ = arbiter.down(HID.f1)
        #expect(arbiter.up(HID.keyA).isEmpty)
        #expect(arbiter.up(HID.f1) == [.keyboard(scancode: f1, isReleased: true)])
        _ = arbiter.down(HID.keyA)
        let result = arbiter.updateConfiguration(KeyRemapConfiguration())
        #expect(result.events == [.keyboard(scancode: f1, isReleased: true)])
        #expect(arbiter.repeatTick().isEmpty)
        #expect(arbiter.up(HID.keyA).isEmpty)
    }

    @Test("Custom rules override built-ins and do not swallow the up of a held target")
    func precedenceAndOverlap() {
        let rule = KeyMapping(source: KeyChord(HID.graveAccent, modifiers: [.alt]), target: KeyChord(HID.f1))
        var arbiter = opened([rule])
        _ = arbiter.down(HID.f1)
        _ = arbiter.down(HID.leftAlt)
        #expect(arbiter.down(HID.graveAccent) == [
            .keyboard(scancode: WindowsScancode.leftAlt, isReleased: true),
            .keyboard(scancode: f1, isReleased: false, wasDown: true),
            .keyboard(scancode: WindowsScancode.leftAlt, isReleased: false),
        ])
        #expect(arbiter.up(HID.graveAccent).isEmpty)
        #expect(arbiter.up(HID.f1) == [.keyboard(scancode: f1, isReleased: true)])
    }

    @Test("Invalid and duplicate inputs are rejected, single key to chord is one-shot")
    func validation() {
        let duplicate = KeyMapping(source: shortcut.source, target: KeyChord(HID.escape))
        #expect(!duplicate.canSave(in: [shortcut]))
        #expect(shortcut.canSave(in: [shortcut]))
        let invalid = KeyMapping(source: KeyChord(HID.leftShift), target: KeyChord(HID.pause))
        #expect(!invalid.canSave(in: []))
        let rule = KeyMapping(source: KeyChord(HID.f12), target: shortcut.target)
        var arbiter = opened([invalid, rule])
        #expect(arbiter.down(HID.f12).count == 4)
        #expect(arbiter.repeatTick().isEmpty)
        #expect(arbiter.up(HID.f12).isEmpty)
        #expect(arbiter.down(HID.leftShift) == [.keyboard(scancode: WindowsScancode.leftShift, isReleased: false)])
        #expect(KeyChord.availableKeys.allSatisfy { !KeyChord.keyName($0).hasPrefix("HID ") })
    }

    @Test("Focus loss stops repeat and releases both mapped keys and pointer buttons")
    func interruptedHold() {
        let rule = KeyMapping(source: KeyChord(HID.keyA), target: KeyChord(HID.f1))
        var arbiter = opened([rule])
        _ = arbiter.down(HID.keyA)
        _ = arbiter.inputState.pointerButton(.left, isDown: true, at: RDPRemotePoint(x: 12, y: 34))
        let closed = arbiter.setGate(open: false)
        #expect(closed.restartsRepeatTimer)
        #expect(closed.events == [
            .pointerButton(button: .left, isDown: false, x: 12, y: 34),
            .keyboard(scancode: f1, isReleased: true),
        ])
        _ = arbiter.setGate(open: true)
        #expect(arbiter.down(HID.keyA).isEmpty)
        #expect(arbiter.repeatTick().isEmpty)
        arbiter.reconcilePhysicalSnapshot([])
        #expect(arbiter.down(HID.keyA) == [.keyboard(scancode: f1, isReleased: false)])
    }

    @Test("Mapping a repeatable key to a lock key does not toggle it repeatedly")
    func nonRepeatingLock() {
        let rule = KeyMapping(source: KeyChord(HID.keyA), target: KeyChord(HID.capsLock))
        var arbiter = opened([rule])
        #expect(arbiter.down(HID.keyA) == [.keyboard(scancode: WindowsScancode.capsLock, isReleased: false)])
        #expect(arbiter.repeatTick().isEmpty)
        #expect(arbiter.up(HID.keyA) == [.keyboard(scancode: WindowsScancode.capsLock, isReleased: true)])
    }

    @Test("Existing v1 settings decode without rules; adding, editing and removing survive reload")
    func persistence() throws {
        let legacy = Data(#"{"commandRole":"control","capsLockRole":"escape","optionTabSendsAltTab":false,"optionGraveSendsWinTab":true,"repeatPreset":"disabled","toolbarMacros":["winKey"]}"#.utf8)
        var config = try JSONDecoder().decode(KeyRemapConfiguration.self, from: legacy)
        #expect(config.mappings.isEmpty)
        #expect(config.commandRole == .control)
        #expect(config.toolbarMacros == [.winKey])
        let suite = "padrdp.mapping-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KeyRemapConfigurationStore(defaults: defaults)
        config.mappings.append(shortcut)
        store.save(config)
        #expect(store.load() == config)
        config.mappings[0].target = KeyChord(HID.f12)
        store.save(config)
        #expect(store.load().mappings.first?.target.usage == HID.f12)
        config.mappings.removeAll()
        store.save(config)
        #expect(store.load() == config)
    }
}

private extension KeyboardEventArbiter {
    mutating func down(_ usage: UInt16) -> [RDPSlowPathInputEvent] {
        receive(usage: usage, transition: .down, from: .uiKit).events
    }

    mutating func up(_ usage: UInt16) -> [RDPSlowPathInputEvent] {
        receive(usage: usage, transition: .up, from: .uiKit).events
    }
}
