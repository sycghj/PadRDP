import Foundation
import RDPKit

/// Physical input source observed on iPadOS.
public enum HardwareKeyboardSource: String, Hashable, Sendable, CaseIterable {
    /// `UIResponder.pressesBegan` / `pressesEnded` / `pressesCancelled`.
    case uiKit
    /// `GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler`.
    case gameController
}

public enum KeyTransition: String, Hashable, Sendable {
    case down
    case up
}

public enum InputReleaseReason: String, Hashable, Sendable {
    case gateClosed
    case focusLost
    case pressesCancelled
    case keyboardDisconnected
    case configurationChanged
    case sessionEnded
}

/// Result of feeding one physical key transition into `KeyboardEventArbiter`.
public struct KeyboardArbiterOutput: Equatable, Sendable {
    public var events: [RDPSlowPathInputEvent]
    /// When true, the caller should cancel its repeat timer and, if `repeatUsage != nil`, schedule a fresh initial delay.
    public var restartsRepeatTimer: Bool
    public var repeatUsage: UInt16?

    public static let none = KeyboardArbiterOutput(
        events: [],
        restartsRepeatTimer: false,
        repeatUsage: nil
    )

    public init(
        events: [RDPSlowPathInputEvent],
        restartsRepeatTimer: Bool = false,
        repeatUsage: UInt16? = nil
    ) {
        self.events = events
        self.restartsRepeatTimer = restartsRepeatTimer
        self.repeatUsage = repeatUsage
    }
}

/// Single-source hardware keyboard arbiter, remapper, quarantine guard, and typematic repeat state machine.
///
/// Design invariants (validated against `mRemote` & `RDPKit` review findings):
/// 1. Each HID usage has a single authoritative delivery source (`uiKit` by default, per-usage override supported)
///    so simultaneous UIKit + `GCKeyboard` callbacks never double-fire a key.
/// 2. Physical state (`physicallyHeld`) is tracked separately from remote state (`remoteHeldUsages` + `inputState`).
///    When the input gate closes (settings sheet open, scene inactive, `pressesCancelled`), all remote keys are
///    immediately released (`releaseAll`) and any still-held physical keys enter `quarantinedUsages` until physically
///    released—preventing orphan key-ups or stuck Ctrl/Shift/Alt on Windows.
/// 3. Left Shift (`0xE1` -> `0x2A`) and Right Shift (`0xE5` -> `0x36`) transitions pass through immediately with
///    zero artificial buffering so Rime (Weasel / 雾凇拼音) `ascii_composer` tap detection works identically to a local PC keyboard.
public struct KeyboardEventArbiter: Sendable {
    public private(set) var configuration: KeyRemapConfiguration
    public private(set) var sourceOverrides: [UInt16: HardwareKeyboardSource]
    public private(set) var isGateOpen = false
    public private(set) var quarantinedUsages: Set<UInt16> = []
    public private(set) var lastReleaseReason: InputReleaseReason?

    /// Physical usages currently held down according to each source.
    private var physicalBySource: [HardwareKeyboardSource: Set<UInt16>] = [:]
    /// Usages that have been forwarded as key-down to the remote server and not yet released,
    /// paired with the exact scancodes sent when they went down (so release always matches press even across chords).
    private var remoteActiveScancodesByUsage: [UInt16: [RDPKeyboardScancode]] = [:]
    /// Ordered stack of repeat-eligible usages currently held on the server (newest last).
    private var repeatCandidates: [UInt16] = []
    public private(set) var repeatTargetUsage: UInt16?

    /// Tracks both scancode and pointer button state for `RDPKit` (including `KBDFLAGS_DOWN` on repeats).
    public var inputState = RDPInputStateTracker()

    public init(
        configuration: KeyRemapConfiguration = KeyRemapConfiguration(),
        sourceOverrides: [UInt16: HardwareKeyboardSource] = [:]
    ) {
        self.configuration = configuration
        self.sourceOverrides = sourceOverrides
    }

    public var physicallyHeldUsages: Set<UInt16> {
        physicalBySource.values.reduce(into: Set<UInt16>()) { $0.formUnion($1) }
    }

    public var remoteHeldUsages: Set<UInt16> {
        Set(remoteActiveScancodesByUsage.keys)
    }

    public func preferredSource(for usage: UInt16) -> HardwareKeyboardSource {
        sourceOverrides[usage] ?? .uiKit
    }

    /// Opens or closes the remote keyboard gate. Closing immediately releases every held key and mouse button.
    public mutating func setGate(open: Bool) -> KeyboardArbiterOutput {
        guard open != isGateOpen else {
            return .none
        }
        isGateOpen = open
        return open ? .none : releaseAll(reason: .gateClosed)
    }

    /// Updates remap configuration safely by releasing any held keys first so no key goes down as X and up as Y.
    public mutating func updateConfiguration(_ next: KeyRemapConfiguration) -> KeyboardArbiterOutput {
        guard next != configuration else {
            return .none
        }
        let released = releaseAll(reason: .configurationChanged)
        configuration = next
        return released
    }

    /// Processes a physical key transition from `UIKit` or `GCKeyboard`.
    public mutating func receive(
        usage: UInt16,
        transition: KeyTransition,
        from source: HardwareKeyboardSource
    ) -> KeyboardArbiterOutput {
        notePhysical(usage: usage, transition: transition, source: source)

        guard preferredSource(for: usage) == source else {
            if transition == .up {
                liftQuarantineIfPhysicallyReleased(usage)
            }
            return .none
        }

        if quarantinedUsages.contains(usage) {
            if transition == .up {
                liftQuarantineIfPhysicallyReleased(usage)
            }
            return .none
        }

        guard isGateOpen else {
            return .none
        }

        switch transition {
        case .down:
            // Drop duplicate physical downs; typematic repeats are generated explicitly via `repeatTick()`.
            guard remoteActiveScancodesByUsage[usage] == nil else {
                return .none
            }
            let (events, trackedScancodes) = makeKeyDownEvents(for: usage)
            guard !trackedScancodes.isEmpty else {
                return .none
            }
            remoteActiveScancodesByUsage[usage] = trackedScancodes
            let restartsRepeat = noteRepeatDown(usage)
            return KeyboardArbiterOutput(
                events: events,
                restartsRepeatTimer: restartsRepeat,
                repeatUsage: repeatTargetUsage
            )

        case .up:
            guard let activeScancodes = remoteActiveScancodesByUsage.removeValue(forKey: usage) else {
                return .none
            }
            let events = activeScancodes.reversed().map { scancode in
                inputState.keyboard(scancode: scancode, isReleased: true)
            }
            let restartsRepeat = noteRepeatUp(usage)
            return KeyboardArbiterOutput(
                events: events,
                restartsRepeatTimer: restartsRepeat,
                repeatUsage: repeatTargetUsage
            )
        }
    }

    /// Fired by the client-side repeat timer while a key remains held.
    public mutating func repeatTick() -> [RDPSlowPathInputEvent] {
        guard isGateOpen,
              configuration.repeatPreset.isEnabled,
              let usage = repeatTargetUsage,
              let scancodes = remoteActiveScancodesByUsage[usage],
              let primaryScancode = scancodes.last
        else {
            repeatTargetUsage = nil
            return []
        }
        return [inputState.keyboard(scancode: primaryScancode, isReleased: false)]
    }

    /// Releases every held remote key and pointer button immediately, quarantining still-held physical keys.
    public mutating func releaseAll(reason: InputReleaseReason) -> KeyboardArbiterOutput {
        lastReleaseReason = reason
        quarantinedUsages.formUnion(physicallyHeldUsages)
        remoteActiveScancodesByUsage.removeAll(keepingCapacity: true)
        repeatCandidates.removeAll(keepingCapacity: true)
        repeatTargetUsage = nil
        let releaseEvents = inputState.releasePressedInputs()
        return KeyboardArbiterOutput(
            events: releaseEvents,
            restartsRepeatTimer: true,
            repeatUsage: nil
        )
    }

    /// Called when a physical keyboard disconnects; clears its physical state and releases remote keys.
    public mutating func sourceDisconnected(_ source: HardwareKeyboardSource) -> KeyboardArbiterOutput {
        let output = releaseAll(reason: .keyboardDisconnected)
        physicalBySource[source] = nil
        quarantinedUsages.formIntersection(physicallyHeldUsages)
        return output
    }

    /// Reconciles physical state against an authoritative snapshot (e.g. `GCKeyboard` on foreground return)
    /// so keys released while another app was active are immediately un-quarantined.
    public mutating func reconcilePhysicalSnapshot(_ currentlyHeldUsages: Set<UInt16>) {
        for source in HardwareKeyboardSource.allCases {
            physicalBySource[source] = physicalBySource[source]?.intersection(currentlyHeldUsages)
        }
        quarantinedUsages.formIntersection(currentlyHeldUsages)
    }

    // MARK: - Private Helpers

    private mutating func notePhysical(
        usage: UInt16,
        transition: KeyTransition,
        source: HardwareKeyboardSource
    ) {
        switch transition {
        case .down:
            physicalBySource[source, default: []].insert(usage)
        case .up:
            physicalBySource[source]?.remove(usage)
        }
    }

    private mutating func liftQuarantineIfPhysicallyReleased(_ usage: UInt16) {
        if !physicallyHeldUsages.contains(usage) {
            quarantinedUsages.remove(usage)
        }
    }

    private func isOptionHeldOnRemote() -> Bool {
        inputState.isScancodePressed(WindowsScancode.leftAlt)
            || inputState.isScancodePressed(WindowsScancode.rightAlt)
    }

    private mutating func makeKeyDownEvents(
        for usage: UInt16
    ) -> (events: [RDPSlowPathInputEvent], trackedScancodes: [RDPKeyboardScancode]) {
        // Option + ` -> Win + Tab (Task View) when enabled: temporarily release Alt, press Win+Tab.
        if configuration.optionGraveSendsWinTab,
           usage == HIDKeyboardUsage.graveAccent,
           isOptionHeldOnRemote()
        {
            var events: [RDPSlowPathInputEvent] = []
            if inputState.isScancodePressed(WindowsScancode.leftAlt) {
                events.append(inputState.keyboard(scancode: WindowsScancode.leftAlt, isReleased: true))
            }
            if inputState.isScancodePressed(WindowsScancode.rightAlt) {
                events.append(inputState.keyboard(scancode: WindowsScancode.rightAlt, isReleased: true))
            }
            events.append(inputState.keyboard(scancode: WindowsScancode.leftWin, isReleased: false))
            events.append(inputState.keyboard(scancode: WindowsScancode.tab, isReleased: false))
            return (events, [WindowsScancode.leftWin, WindowsScancode.tab])
        }

        // Option + Tab -> Alt + Tab: Left/Right Option already maps to Left/Right Alt (0x38),
        // and even if future modifier rules change, ensure Alt is down before Tab when Option is physically held.
        if configuration.optionTabSendsAltTab,
           usage == HIDKeyboardUsage.tab,
           (physicallyHeldUsages.contains(HIDKeyboardUsage.leftAlt) || physicallyHeldUsages.contains(HIDKeyboardUsage.rightAlt)),
           !isOptionHeldOnRemote()
        {
            let events = [
                inputState.keyboard(scancode: WindowsScancode.leftAlt, isReleased: false),
                inputState.keyboard(scancode: WindowsScancode.tab, isReleased: false),
            ]
            return (events, [WindowsScancode.leftAlt, WindowsScancode.tab])
        }

        guard let scancode = configuration.mappedScancode(for: usage) else {
            return ([], [])
        }
        return ([inputState.keyboard(scancode: scancode, isReleased: false)], [scancode])
    }

    private mutating func noteRepeatDown(_ usage: UInt16) -> Bool {
        // Caps Lock remapped to Escape becomes repeatable only if target isn't a lock/modifier;
        // standard lock keys & modifiers never repeat.
        guard HIDKeyboardUsage.repeatsWhenHeld(usage) else {
            return false
        }
        repeatCandidates.removeAll { $0 == usage }
        repeatCandidates.append(usage)
        repeatTargetUsage = configuration.repeatPreset.isEnabled ? repeatCandidates.last : nil
        return true
    }

    private mutating func noteRepeatUp(_ usage: UInt16) -> Bool {
        guard repeatCandidates.contains(usage) else {
            return false
        }
        let wasTarget = repeatTargetUsage == usage
        repeatCandidates.removeAll { $0 == usage }
        guard wasTarget else {
            return false
        }
        repeatTargetUsage = configuration.repeatPreset.isEnabled ? repeatCandidates.last : nil
        return true
    }
}
