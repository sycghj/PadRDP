import Foundation
import PadRDPCore
import RDPKit
import Testing

@Suite("KeyboardEventArbiter & HID Scancode Mapping Tests")
struct KeyboardArbiterTests {
    @Test("Left Shift and Right Shift pass through independently for Rime / Weasel")
    func rimeShiftPassthrough() {
        var arbiter = KeyboardEventArbiter()
        _ = arbiter.setGate(open: true)

        // Left Shift tap (rime-ice default: commit_code)
        let leftDown = arbiter.receive(
            usage: HIDKeyboardUsage.leftShift,
            transition: .down,
            from: .uiKit
        )
        #expect(leftDown.events == [.keyboard(scancode: WindowsScancode.leftShift, isReleased: false)])
        #expect(leftDown.repeatUsage == nil)

        let leftUp = arbiter.receive(
            usage: HIDKeyboardUsage.leftShift,
            transition: .up,
            from: .uiKit
        )
        #expect(leftUp.events == [.keyboard(scancode: WindowsScancode.leftShift, isReleased: true)])

        // Right Shift tap (Set 1 0x36 non-extended, distinct from Left Shift 0x2A)
        let rightDown = arbiter.receive(
            usage: HIDKeyboardUsage.rightShift,
            transition: .down,
            from: .uiKit
        )
        #expect(rightDown.events == [.keyboard(scancode: RDPKeyboardScancode(code: 0x36, isExtended: false), isReleased: false)])

        let rightUp = arbiter.receive(
            usage: HIDKeyboardUsage.rightShift,
            transition: .up,
            from: .uiKit
        )
        #expect(rightUp.events == [.keyboard(scancode: RDPKeyboardScancode(code: 0x36, isExtended: false), isReleased: true)])
    }

    @Test("Single-source arbitration drops duplicate GCKeyboard events when UIKit owns the usage")
    func singleSourceDeduplication() {
        var arbiter = KeyboardEventArbiter()
        _ = arbiter.setGate(open: true)

        let uiDown = arbiter.receive(usage: HIDKeyboardUsage.keyA, transition: .down, from: .uiKit)
        let gcDown = arbiter.receive(usage: HIDKeyboardUsage.keyA, transition: .down, from: .gameController)
        #expect(uiDown.events.count == 1)
        #expect(gcDown.events.isEmpty)

        let gcUp = arbiter.receive(usage: HIDKeyboardUsage.keyA, transition: .up, from: .gameController)
        #expect(gcUp.events.isEmpty)

        let uiUp = arbiter.receive(usage: HIDKeyboardUsage.keyA, transition: .up, from: .uiKit)
        #expect(uiUp.events == [.keyboard(scancode: RDPKeyboardScancode(code: 0x1E), isReleased: true)])
    }

    @Test("Closing gate on focus loss releases held modifiers and quarantines orphan key-ups")
    func focusLossReleaseAndQuarantine() {
        var arbiter = KeyboardEventArbiter()
        _ = arbiter.setGate(open: true)

        // Hold Ctrl + A
        _ = arbiter.receive(usage: HIDKeyboardUsage.leftControl, transition: .down, from: .uiKit)
        _ = arbiter.receive(usage: HIDKeyboardUsage.keyA, transition: .down, from: .uiKit)
        #expect(arbiter.remoteHeldUsages.count == 2)

        // Focus lost / settings opened -> gate closes
        let releaseOut = arbiter.setGate(open: false)
        #expect(releaseOut.events.count == 2)
        #expect(arbiter.remoteHeldUsages.isEmpty)
        #expect(arbiter.quarantinedUsages.contains(HIDKeyboardUsage.leftControl))
        #expect(arbiter.quarantinedUsages.contains(HIDKeyboardUsage.keyA))

        // Reopen gate while user still physically holds Ctrl + A: must NOT send orphan up or repeat!
        _ = arbiter.setGate(open: true)
        #expect(arbiter.repeatTick().isEmpty)
        let orphanUp = arbiter.receive(usage: HIDKeyboardUsage.keyA, transition: .up, from: .uiKit)
        #expect(orphanUp.events.isEmpty)
        #expect(!arbiter.quarantinedUsages.contains(HIDKeyboardUsage.keyA))

        // Once physically released, pressing A again works normally
        let freshDown = arbiter.receive(usage: HIDKeyboardUsage.keyA, transition: .down, from: .uiKit)
        #expect(freshDown.events == [.keyboard(scancode: RDPKeyboardScancode(code: 0x1E), isReleased: false)])
    }

    @Test("CapsLock -> Escape and Command -> Control remapping")
    func customRemapping() {
        var config = KeyRemapConfiguration(
            commandRole: .control,
            capsLockRole: .escape
        )
        var arbiter = KeyboardEventArbiter(configuration: config)
        _ = arbiter.setGate(open: true)

        let capsDown = arbiter.receive(usage: HIDKeyboardUsage.capsLock, transition: .down, from: .uiKit)
        #expect(capsDown.events == [.keyboard(scancode: WindowsScancode.escape, isReleased: false)])
        let capsUp = arbiter.receive(usage: HIDKeyboardUsage.capsLock, transition: .up, from: .uiKit)
        #expect(capsUp.events == [.keyboard(scancode: WindowsScancode.escape, isReleased: true)])

        // Cmd + C -> Left Ctrl + C
        let cmdDown = arbiter.receive(usage: HIDKeyboardUsage.leftGUI, transition: .down, from: .uiKit)
        #expect(cmdDown.events == [.keyboard(scancode: WindowsScancode.leftControl, isReleased: false)])

        // Changing configuration mid-hold safely releases active keys first
        config.commandRole = .windowsKey
        let changedOut = arbiter.updateConfiguration(config)
        #expect(changedOut.events == [.keyboard(scancode: WindowsScancode.leftControl, isReleased: true)])
    }

    @Test("Option + Tab sends Alt + Tab cleanly")
    func optionTabAltTab() {
        var arbiter = KeyboardEventArbiter()
        _ = arbiter.setGate(open: true)

        let optDown = arbiter.receive(usage: HIDKeyboardUsage.leftAlt, transition: .down, from: .uiKit)
        let tabDown = arbiter.receive(usage: HIDKeyboardUsage.tab, transition: .down, from: .uiKit)
        let tabUp = arbiter.receive(usage: HIDKeyboardUsage.tab, transition: .up, from: .uiKit)
        let optUp = arbiter.receive(usage: HIDKeyboardUsage.leftAlt, transition: .up, from: .uiKit)

        #expect(optDown.events == [.keyboard(scancode: WindowsScancode.leftAlt, isReleased: false)])
        #expect(tabDown.events == [.keyboard(scancode: WindowsScancode.tab, isReleased: false)])
        #expect(tabUp.events == [.keyboard(scancode: WindowsScancode.tab, isReleased: true)])
        #expect(optUp.events == [.keyboard(scancode: WindowsScancode.leftAlt, isReleased: true)])
    }

    @Test("Extended navigation and Rime paging keys (- / = / PageUp / PageDown / Arrows)")
    func navigationAndRimePagingKeys() {
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.hyphen) == RDPKeyboardScancode(code: 0x0C, isExtended: false))
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.equalSign) == RDPKeyboardScancode(code: 0x0D, isExtended: false))
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.pageUp) == RDPKeyboardScancode(code: 0x49, isExtended: true))
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.pageDown) == RDPKeyboardScancode(code: 0x51, isExtended: true))
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.upArrow) == RDPKeyboardScancode(code: 0x48, isExtended: true))
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.downArrow) == RDPKeyboardScancode(code: 0x50, isExtended: true))
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.leftArrow) == RDPKeyboardScancode(code: 0x4B, isExtended: true))
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.rightArrow) == RDPKeyboardScancode(code: 0x4D, isExtended: true))
        #expect(HIDKeyboardUsage.scancode(for: HIDKeyboardUsage.deleteForward) == RDPKeyboardScancode(code: 0x53, isExtended: true))
    }

    @Test("TOFU certificate store blocks untrusted and changed certificates before credential send")
    func tofuCertificateStore() {
        let suiteName = "padrdp.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TrustedServerCertificateStore(defaults: defaults)
        let cert1 = RDPServerCertificateInfo(
            trusted: false,
            sha256: "aa:bb:cc:11",
            warnings: [],
            host: "desktop.example.invalid"
        )
        #expect(store.refusal(of: cert1, port: 3389) == .untrusted)

        store.trust(host: "desktop.example.invalid", port: 3389, sha256: "aa:bb:cc:11")
        #expect(store.refusal(of: cert1, port: 3389) == nil)

        let changedCert = RDPServerCertificateInfo(
            trusted: false,
            sha256: "dd:ee:ff:22",
            warnings: [],
            host: "desktop.example.invalid"
        )
        // Even if acceptsUntrusted were true, a changed pinned certificate MUST be refused (.changed)
        #expect(store.refusal(of: changedCert, port: 3389, acceptsUntrusted: true) == .changed)
    }
}
