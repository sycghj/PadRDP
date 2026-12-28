import RDPKit

/// UIKit reports a button mask per touch. GameController reports individual edges,
/// sometimes for the very same click. Choose one source per side button, not a timer.
public struct PointerButtonRouter: Sendable {
    public enum Transition: Equatable, Sendable {
        case down(RDPPointerButton)
        case up(RDPPointerButton)
    }

    public static let auxiliaryButtons: [RDPPointerButton] = [.extended1, .extended2]
    private static let numberedButtons: [RDPPointerButton] = [.left, .right, .middle] + auxiliaryButtons

    /// UIEvent.ButtonMask.button(_:) uses one-based numbers. A nonempty mask with
    /// only unsupported buttons must never turn into a primary click.
    public static func touchButtons(
        isIndirect: Bool, hasMask: Bool, contains: (Int) -> Bool
    ) -> Set<RDPPointerButton> {
        guard isIndirect, hasMask else { return [.left] }
        var buttons = Set<RDPPointerButton>()
        for (index, button) in numberedButtons.enumerated() where contains(index + 1) {
            buttons.insert(button)
        }
        return buttons
    }

    private var touch: Set<RDPPointerButton> = []
    private var bindings: [ObjectIdentifier: RDPPointerButton] = [:]
    private var held: Set<ObjectIdentifier> = []

    public init() {}

    private var pressed: Set<RDPPointerButton> {
        touch.union(held.compactMap { bindings[$0] })
    }

    public mutating func updateTouch(_ buttons: Set<RDPPointerButton>) -> [Transition] {
        let next = buttons.subtracting(bindings.values)
        guard touch != next else { return [] }
        let previous = pressed
        touch = next
        return changes(from: previous)
    }

    /// Input identities distinguish two mice holding the same XBUTTON. Never synthesize
    /// a down from an old UIKit mask when an auxiliary input disappears.
    public mutating func bindAuxiliary(
        _ inputs: [ObjectIdentifier: RDPPointerButton], mouseDisconnected: Bool = false
    ) -> [Transition] {
        let previous = pressed
        held = held.filter { bindings[$0] == inputs[$0] }
        bindings = inputs
        touch.subtract(inputs.values)
        if mouseDisconnected { touch.subtract(Self.auxiliaryButtons) }
        return changes(from: previous)
    }

    public mutating func updateAuxiliary(_ id: ObjectIdentifier, pressed isDown: Bool) -> [Transition] {
        guard bindings[id] != nil, held.contains(id) != isDown else { return [] }
        let previous = pressed
        if isDown { held.insert(id) } else { held.remove(id) }
        return changes(from: previous)
    }

    /// The session's shared RDPInputStateTracker sends the actual releases on focus loss.
    public mutating func reset() {
        held.removeAll()
        touch.removeAll()
    }

    private func changes(from previous: Set<RDPPointerButton>) -> [Transition] {
        let next = pressed
        guard previous != next else { return [] }
        let released = RDPPointerButton.allCases.filter { previous.contains($0) && !next.contains($0) }
        let added = RDPPointerButton.allCases.filter { next.contains($0) && !previous.contains($0) }
        return released.map(Transition.up) + added.map(Transition.down)
    }
}

extension RDPInputStateTracker {
    /// GC buttons have no absolute coordinates. Prefer the latest hover/drag position
    /// and fall back to the viewport center only before the first pointer event.
    public mutating func buttonTransition(
        _ button: RDPPointerButton, isDown: Bool, at point: RDPRemotePoint?, fallback: RDPRemotePoint? = nil
    ) -> RDPSlowPathInputEvent? {
        guard isPointerButtonPressed(button) != isDown else { return nil }
        return pointerButton(button, isDown: isDown, at: point ?? lastPointerPoint ?? fallback)
    }
}
