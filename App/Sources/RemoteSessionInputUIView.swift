import GameController
import PadRDPCore
import RDPKit
import UIKit

/// Hardware keyboard, indirect pointer (Bluetooth mouse / Magic Keyboard trackpad), and touch capture surface.
///
/// Crucial architectural rule:
/// This view intentionally DOES NOT conform to `UIKeyInput` or `UITextInput`.
/// As a pure `UIResponder`, iPadOS delivers physical key transitions directly to `pressesBegan`/`pressesEnded`
/// without invoking the local iPadOS Chinese/English IME, candidate bar, or autocorrect buffer.
@MainActor
final class RemoteSessionInputUIView: UIView, UIGestureRecognizerDelegate {
    weak var controller: RemoteSessionController? {
        didSet {
            if controller == nil { detachMouseInputs() }
        }
    }
    weak var videoView: RemoteDesktopVideoUIView?

    /// Dedicated hidden text proxy activated ONLY when the user manually taps "软键盘" on the floating bar.
    private let softKeyboardField = UITextField(frame: CGRect(x: -100, y: -100, width: 10, height: 10))
    private var pointerButtons = PointerButtonRouter()
    private var isTrackingTouch = false
    private var mouseInputs: [ObjectIdentifier: GCControllerButtonInput] = [:]
    private var lastScrollTranslation: CGPoint = .zero
    private var lastTwoFingerPanTranslation: CGPoint = .zero

    // Owned and populated by this main-actor view. The bag can unregister its own
    // tokens in deinit without exposing mutable state outside the actor.
    private final class InputObservers {
        var tokens: [any NSObjectProtocol] = []

        deinit {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
        }
    }

    private let observers = InputObservers()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        configureGestures()
        configureSoftKeyboardProxy()
        configureGameControllerKeyboard()
        observeMouseChanges()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var canBecomeFirstResponder: Bool {
        true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            refreshMouseInputs()
            controller?.restoreHardwareFocus()
        } else {
            detachMouseInputs()
            if controller?.inputView === self {
                controller?.releaseAllInputs(reason: .focusLost)
            }
        }
    }

    override func resignFirstResponder() -> Bool {
        if controller?.inputView === self {
            controller?.releaseAllInputs(reason: .focusLost)
        }
        return super.resignFirstResponder()
    }

    func requestHardwareFocus() {
        if softKeyboardField.isFirstResponder {
            softKeyboardField.resignFirstResponder()
        }
        if !isFirstResponder {
            _ = becomeFirstResponder()
        }
        reconcileGCKeyboardSnapshot()
        refreshMouseInputs()
    }

    func setSoftwareKeyboardVisible(_ visible: Bool) {
        if visible {
            controller?.releaseAllInputs(reason: .gateClosed)
            softKeyboardField.text = " "
            _ = softKeyboardField.becomeFirstResponder()
        } else {
            if softKeyboardField.isFirstResponder {
                softKeyboardField.resignFirstResponder()
            }
            _ = becomeFirstResponder()
        }
    }

    // MARK: - Physical Keyboard (UIResponder Primary Path)

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        // UIKit batches presses in a Set. Resolve modifiers before matching the main key.
        for press in presses.sorted(by: { Self.pressOrder($0) < Self.pressOrder($1) }) {
            if let usage = Self.hidUsage(from: press),
               HIDKeyboardUsage.scancode(for: usage) != nil
            {
                controller?.handleHardwareKey(usage: usage, transition: .down, source: .uiKit)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Digital keys do not emit repeat transitions through `pressesChanged`; consume mapped usages
        // without treating analog force changes as key repeats.
        var unhandled: Set<UIPress> = []
        for press in presses {
            if let usage = Self.hidUsage(from: press),
               HIDKeyboardUsage.scancode(for: usage) != nil
            {
                continue
            }
            unhandled.insert(press)
        }
        if !unhandled.isEmpty {
            super.pressesChanged(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses.sorted(by: { Self.pressOrder($0) > Self.pressOrder($1) }) {
            if let usage = Self.hidUsage(from: press),
               HIDKeyboardUsage.scancode(for: usage) != nil
            {
                controller?.handleHardwareKey(usage: usage, transition: .up, source: .uiKit)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        controller?.releaseAllInputs(reason: .pressesCancelled)
        var unhandled: Set<UIPress> = []
        for press in presses {
            if let usage = Self.hidUsage(from: press),
               HIDKeyboardUsage.scancode(for: usage) != nil
            {
                continue
            }
            unhandled.insert(press)
        }
        if !unhandled.isEmpty {
            super.pressesCancelled(unhandled, with: event)
        }
    }

    private static func pressOrder(_ press: UIPress) -> (Int, UInt16) {
        let usage = hidUsage(from: press) ?? 0
        return (HIDKeyboardUsage.isModifier(usage) ? 0 : 1, usage)
    }

    private static func hidUsage(from press: UIPress) -> UInt16? {
        guard let raw = press.key?.keyCode.rawValue,
              raw >= 0,
              raw <= Int(UInt16.max)
        else {
            return nil
        }
        return UInt16(raw)
    }

    // MARK: - GCKeyboard Physical State & Reconciliation

    private func configureGameControllerKeyboard() {
        attachCoalescedGCKeyboard()

        let connectToken = NotificationCenter.default.addObserver(
            forName: .GCKeyboardDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.attachCoalescedGCKeyboard()
            }
        }

        let disconnectToken = NotificationCenter.default.addObserver(
            forName: .GCKeyboardDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.controller?.handleKeyboardDisconnected(source: .gameController)
            }
        }

        observers.tokens.append(contentsOf: [connectToken, disconnectToken])
    }

    private func attachCoalescedGCKeyboard() {
        guard let keyboardInput = GCKeyboard.coalesced?.keyboardInput else {
            return
        }
        keyboardInput.keyChangedHandler = { [weak self] _, _, keyCode, pressed in
            let raw = keyCode.rawValue
            guard raw >= 0, raw <= Int(UInt16.max) else {
                return
            }
            let usage = UInt16(raw)
            Task { @MainActor [weak self] in
                self?.controller?.handleHardwareKey(
                    usage: usage,
                    transition: pressed ? .down : .up,
                    source: .gameController
                )
            }
        }
    }

    func reconcileGCKeyboardSnapshot() {
        guard let keyboardInput = GCKeyboard.coalesced?.keyboardInput else {
            return
        }
        var held = Set<UInt16>()
        for usage in UInt16(0x04) ... UInt16(0xE7) {
            let code = GCKeyCode(rawValue: CFIndex(usage))
            if keyboardInput.button(forKeyCode: code)?.isPressed == true {
                held.insert(usage)
            }
        }
        controller?.reconcilePhysicalKeyboardSnapshot(held)
    }

    // MARK: - Physical Mouse Side Buttons

    private func observeMouseChanges() {
        let center = NotificationCenter.default
        for name in [Notification.Name.GCMouseDidConnect, .GCMouseDidDisconnect] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let removed = note.name == .GCMouseDidDisconnect
                    ? (note.object as? GCMouse).map(ObjectIdentifier.init) : nil
                MainActor.assumeIsolated {
                    self?.refreshMouseInputs(excluding: removed)
                }
            }
            observers.tokens.append(token)
        }
        for name in [UIWindow.didResignKeyNotification, UIWindow.didBecomeKeyNotification] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let id = (note.object as? UIWindow).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, ObjectIdentifier(window) == id,
                          self.controller?.inputView === self else { return }
                    if name == UIWindow.didResignKeyNotification {
                        self.controller?.releaseAllInputs(reason: .focusLost)
                    } else {
                        self.controller?.restoreHardwareFocus()
                    }
                }
            }
            observers.tokens.append(token)
        }
    }

    private func refreshMouseInputs(excluding removed: ObjectIdentifier? = nil) {
        guard window != nil, controller?.inputView === self else { return }
        var inputs: [ObjectIdentifier: GCControllerButtonInput] = [:]
        var bindings: [ObjectIdentifier: RDPPointerButton] = [:]
        for mouse in GCMouse.mice() where ObjectIdentifier(mouse) != removed {
            guard let auxiliary = mouse.mouseInput?.auxiliaryButtons, !auxiliary.isEmpty else { continue }
            // Serialize physical edges with UIKit and focus changes, without a Task per edge.
            mouse.handlerQueue = .main
            for (input, button) in zip(auxiliary, PointerButtonRouter.auxiliaryButtons) {
                let id = ObjectIdentifier(input)
                inputs[id] = input
                bindings[id] = button
                if mouseInputs[id] == nil {
                    input.pressedChangedHandler = { @Sendable [weak self] _, _, pressed in
                        MainActor.assumeIsolated {
                            self?.handleAuxiliaryButton(id, pressed: pressed)
                        }
                    }
                }
            }
        }
        for (id, input) in mouseInputs where inputs[id] == nil {
            input.pressedChangedHandler = nil
        }
        mouseInputs = inputs
        let changes = pointerButtons.bindAuxiliary(bindings, mouseDisconnected: removed != nil)
        sendButtonChanges(changes, at: nil)
    }

    private func handleAuxiliaryButton(_ id: ObjectIdentifier, pressed: Bool) {
        guard let controller, controller.inputView === self else { return }
        if pressed {
            guard controller.acceptsRemoteInput, isFirstResponder, window?.isKeyWindow == true else { return }
        }
        sendButtonChanges(pointerButtons.updateAuxiliary(id, pressed: pressed), at: nil)
    }

    func detachMouseInputs() {
        for input in mouseInputs.values { input.pressedChangedHandler = nil }
        mouseInputs.removeAll()
        pointerButtons = PointerButtonRouter()
        isTrackingTouch = false
    }

    func resetPointerButtons() {
        pointerButtons.reset()
        isTrackingTouch = false
    }

    // MARK: - Mouse / Trackpad / Direct Touch Pointer

    private func configureGestures() {
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)

        // Indirect mouse wheel & two-finger trackpad scrolling
        let wheelScroll = UIPanGestureRecognizer(target: self, action: #selector(handleWheelScroll(_:)))
        wheelScroll.allowedTouchTypes = []
        wheelScroll.allowedScrollTypesMask = .all
        wheelScroll.delegate = self
        addGestureRecognizer(wheelScroll)

        // Direct screen two-finger touch scrolling
        let twoFingerScroll = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerTouchScroll(_:)))
        twoFingerScroll.minimumNumberOfTouches = 2
        twoFingerScroll.maximumNumberOfTouches = 2
        twoFingerScroll.delegate = self
        addGestureRecognizer(twoFingerScroll)

        // Direct screen two-finger tap -> Right Click
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.delegate = self
        addGestureRecognizer(twoFingerTap)
    }

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            let point = recognizer.location(in: self)
            if let remotePoint = remotePoint(for: point, clampOutside: false) {
                controller?.handlePointerMove(to: remotePoint)
            }
        default:
            break
        }
    }

    @objc private func handleWheelScroll(_ recognizer: UIPanGestureRecognizer) {
        let location = recognizer.location(in: self)
        let targetPoint = remotePoint(for: location, clampOutside: true)
        switch recognizer.state {
        case .began:
            lastScrollTranslation = .zero
            fallthrough
        case .changed:
            let translation = recognizer.translation(in: self)
            let deltaX = Double(translation.x - lastScrollTranslation.x)
            let deltaY = Double(translation.y - lastScrollTranslation.y)
            lastScrollTranslation = translation
            if let targetPoint {
                controller?.handleScroll(deltaX: deltaX, deltaY: deltaY, isPrecise: true, at: targetPoint)
            }
        default:
            lastScrollTranslation = .zero
        }
    }

    @objc private func handleTwoFingerTouchScroll(_ recognizer: UIPanGestureRecognizer) {
        let location = recognizer.location(in: self)
        let targetPoint = remotePoint(for: location, clampOutside: true)
        switch recognizer.state {
        case .began:
            releaseActiveTouchButtons(at: targetPoint)
            lastTwoFingerPanTranslation = .zero
            fallthrough
        case .changed:
            let translation = recognizer.translation(in: self)
            let deltaX = Double(translation.x - lastTwoFingerPanTranslation.x)
            let deltaY = Double(translation.y - lastTwoFingerPanTranslation.y)
            lastTwoFingerPanTranslation = translation
            if let targetPoint {
                controller?.handleScroll(deltaX: deltaX, deltaY: deltaY, isPrecise: true, at: targetPoint)
            }
        default:
            lastTwoFingerPanTranslation = .zero
        }
    }

    @objc private func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else {
            return
        }
        let location = recognizer.location(in: self)
        guard let targetPoint = remotePoint(for: location, clampOutside: false) else {
            return
        }
        releaseActiveTouchButtons(at: targetPoint)
        controller?.handlePointerMove(to: targetPoint)
        controller?.handlePointerButton(.right, isDown: true, at: targetPoint)
        controller?.handlePointerButton(.right, isDown: false, at: targetPoint)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard controller?.acceptsRemoteInput == true else { return }
        if !softKeyboardField.isFirstResponder, !isFirstResponder {
            _ = becomeFirstResponder()
        }
        // Ignore single-finger click initiation if multi-touch gesture is starting
        if (event?.allTouches?.count ?? touches.count) > 1, event?.buttonMask.isEmpty != false {
            releaseActiveTouchButtons(at: nil)
            return
        }
        guard let touch = touches.first else {
            return
        }
        let localPoint = touch.location(in: self)
        guard let remote = remotePoint(for: localPoint, clampOutside: false) else {
            return
        }
        controller?.handlePointerMove(to: remote)
        isTrackingTouch = true
        updateTouchButtons(touch, mask: event?.buttonMask ?? [], at: remote)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else {
            return
        }
        let localPoint = touch.location(in: self)
        guard let remote = remotePoint(for: localPoint, clampOutside: true) else {
            return
        }
        if isTrackingTouch, let event, !event.buttonMask.isEmpty {
            updateTouchButtons(touch, mask: event.buttonMask, at: remote)
        }
        controller?.handlePointerMove(to: remote)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let localPoint = touches.first?.location(in: self)
        let remote = localPoint.flatMap { remotePoint(for: $0, clampOutside: true) }
        if let remote {
            controller?.handlePointerMove(to: remote)
        }
        releaseActiveTouchButtons(at: remote)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let localPoint = touches.first?.location(in: self)
        let remote = localPoint.flatMap { remotePoint(for: $0, clampOutside: true) }
        releaseActiveTouchButtons(at: remote)
    }

    private func updateTouchButtons(_ touch: UITouch, mask: UIEvent.ButtonMask, at point: RDPRemotePoint) {
        let buttons = PointerButtonRouter.touchButtons(
            isIndirect: touch.type == .indirectPointer, hasMask: !mask.isEmpty
        ) { mask.contains(.button($0)) }
        sendButtonChanges(pointerButtons.updateTouch(buttons), at: point)
    }

    private func releaseActiveTouchButtons(at point: RDPRemotePoint?) {
        isTrackingTouch = false
        sendButtonChanges(pointerButtons.updateTouch([]), at: point)
    }

    private func sendButtonChanges(_ changes: [PointerButtonRouter.Transition], at point: RDPRemotePoint?) {
        guard controller?.inputView === self else { return }
        for change in changes {
            switch change {
            case let .down(button): controller?.handlePointerButton(button, isDown: true, at: point)
            case let .up(button): controller?.handlePointerButton(button, isDown: false, at: point)
            }
        }
    }

    private func remotePoint(for localPoint: CGPoint, clampOutside: Bool) -> RDPRemotePoint? {
        guard let viewport = videoView?.currentViewport else {
            return nil
        }
        return clampOutside
            ? viewport.nearestRemotePoint(from: localPoint)
            : viewport.remotePoint(from: localPoint)
    }

    // MARK: - Opt-in Software Keyboard Proxy (Emergency Touch Typing Only)

    private func configureSoftKeyboardProxy() {
        softKeyboardField.autocorrectionType = .no
        softKeyboardField.autocapitalizationType = .none
        softKeyboardField.spellCheckingType = .no
        softKeyboardField.smartQuotesType = .no
        softKeyboardField.smartDashesType = .no
        softKeyboardField.smartInsertDeleteType = .no
        softKeyboardField.keyboardType = .default
        softKeyboardField.text = " "
        softKeyboardField.addTarget(self, action: #selector(softKeyboardEditingChanged(_:)), for: .editingChanged)
        softKeyboardField.addTarget(self, action: #selector(softKeyboardEditingDidEnd(_:)), for: .editingDidEnd)
        addSubview(softKeyboardField)
    }

    @objc private func softKeyboardEditingChanged(_ sender: UITextField) {
        // Wait while local marked text (IME composition) is active
        if sender.markedTextRange != nil {
            return
        }
        let current = sender.text ?? ""
        if current.isEmpty {
            controller?.sendQuickScancodeTap(WindowsScancode.backspace)
            sender.text = " "
            return
        }
        if current.hasPrefix(" "), current.count > 1 {
            let committed = String(current.dropFirst())
            controller?.sendUnicodeString(committed)
            sender.text = " "
        } else if current != " " {
            controller?.sendUnicodeString(current)
            sender.text = " "
        }
    }

    @objc private func softKeyboardEditingDidEnd(_ sender: UITextField) {
        controller?.notifySoftwareKeyboardDismissed()
    }
}
