import Foundation
import RDPKit

/// How the physical Command (⌘) key on an Apple/Bluetooth keyboard maps to Windows.
public enum CommandKeyRole: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Default PC mapping: ⌘ -> Windows Key, Control -> Control.
    case windowsKey
    /// Mac muscle-memory mapping: ⌘ -> Control (so ⌘C/⌘V/⌘Z work as Ctrl+C/V/Z on Windows).
    case control
    /// Swap ⌘ and Control: ⌘ -> Control, Control -> Windows Key.
    case swapWithControl

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .windowsKey:
            "⌘ 映射为 Win 键（标准 PC 布局）"
        case .control:
            "⌘ 映射为 Ctrl（Mac 快捷键习惯 ⌘C/⌘V）"
        case .swapWithControl:
            "⌘ 与 Ctrl 互换（⌘→Ctrl，Ctrl→Win）"
        }
    }
}

/// How the physical Caps Lock key maps to Windows.
public enum CapsLockKeyRole: String, Codable, CaseIterable, Sendable, Identifiable {
    case capsLock
    case escape
    case leftControl

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .capsLock:
            "保持 Caps Lock（需在 iPad 设置关闭大写锁定切语言）"
        case .escape:
            "映射为 Esc（推荐：Vim / 清空小狼毫候选框极顺手）"
        case .leftControl:
            "映射为左 Ctrl"
        }
    }
}

/// Client-side typematic repeat preset (RDP servers do not auto-repeat injected scancodes).
public enum KeyRepeatPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case fast
    case normal
    case disabled

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fast:
            "快速（延迟 300ms / 间隔 30ms）"
        case .normal:
            "标准（延迟 450ms / 间隔 45ms）"
        case .disabled:
            "关闭长按连发"
        }
    }

    public var initialDelaySeconds: TimeInterval {
        switch self {
        case .fast: 0.30
        case .normal: 0.45
        case .disabled: 0.50
        }
    }

    public var repeatIntervalSeconds: TimeInterval {
        switch self {
        case .fast: 0.030
        case .normal: 0.045
        case .disabled: 0.050
        }
    }

    public var isEnabled: Bool {
        self != .disabled
    }
}

/// Quick one-tap shortcut macros displayed on the collapsible floating toolbar.
public enum QuickMacroAction: String, Codable, CaseIterable, Sendable, Identifiable {
    case escape
    case rimeLeftShift
    case altTab
    case winKey
    case showDesktop
    case taskView
    case ctrlAltDelete

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .escape: "Esc"
        case .rimeLeftShift: "Shift(中/英)"
        case .altTab: "Alt+Tab"
        case .winKey: "Win"
        case .showDesktop: "Win+D"
        case .taskView: "Win+Tab"
        case .ctrlAltDelete: "Ctrl+Alt+Del"
        }
    }

    /// Generates an atomic tap sequence (modifiers down -> key down -> key up -> modifiers up).
    public var scancodeSequence: [(scancode: RDPKeyboardScancode, isReleased: Bool)] {
        switch self {
        case .escape:
            return Self.tap([WindowsScancode.escape])
        case .rimeLeftShift:
            return Self.tap([WindowsScancode.leftShift])
        case .altTab:
            return Self.chord(modifiers: [WindowsScancode.leftAlt], key: WindowsScancode.tab)
        case .winKey:
            return Self.tap([WindowsScancode.leftWin])
        case .showDesktop:
            return Self.chord(modifiers: [WindowsScancode.leftWin], key: WindowsScancode.keyD)
        case .taskView:
            return Self.chord(modifiers: [WindowsScancode.leftWin], key: WindowsScancode.tab)
        case .ctrlAltDelete:
            return Self.chord(
                modifiers: [WindowsScancode.leftControl, WindowsScancode.leftAlt],
                key: WindowsScancode.deleteForward
            )
        }
    }

    public var slowPathEvents: [RDPSlowPathInputEvent] {
        scancodeSequence.map { .keyboard(scancode: $0.scancode, isReleased: $0.isReleased) }
    }

    private static func tap(_ keys: [RDPKeyboardScancode]) -> [(RDPKeyboardScancode, Bool)] {
        keys.map { ($0, false) } + keys.reversed().map { ($0, true) }
    }

    private static func chord(
        modifiers: [RDPKeyboardScancode],
        key: RDPKeyboardScancode
    ) -> [(RDPKeyboardScancode, Bool)] {
        var out: [(RDPKeyboardScancode, Bool)] = []
        for mod in modifiers {
            out.append((mod, false))
        }
        out.append((key, false))
        out.append((key, true))
        for mod in modifiers.reversed() {
            out.append((mod, true))
        }
        return out
    }
}

/// Complete user-customizable keyboard remapping configuration.
public struct KeyRemapConfiguration: Codable, Equatable, Sendable {
    public var commandRole: CommandKeyRole
    public var capsLockRole: CapsLockKeyRole
    /// iPadOS intercepts Cmd+Tab at the OS level; enabling this ensures Option+Tab reliably triggers Alt+Tab on Windows.
    public var optionTabSendsAltTab: Bool
    /// Maps Option + ` (grave) to Win + Tab (Windows Task View).
    public var optionGraveSendsWinTab: Bool
    public var repeatPreset: KeyRepeatPreset
    public var toolbarMacros: [QuickMacroAction]
    // Optional storage lets synthesized Codable read v1 configurations without losing any settings.
    private var customMappings: [KeyMapping]?
    public var mappings: [KeyMapping] {
        get { customMappings ?? [] }
        set { customMappings = newValue.isEmpty ? nil : newValue }
    }

    public init(
        commandRole: CommandKeyRole = .windowsKey,
        capsLockRole: CapsLockKeyRole = .capsLock,
        optionTabSendsAltTab: Bool = true,
        optionGraveSendsWinTab: Bool = true,
        repeatPreset: KeyRepeatPreset = .fast,
        toolbarMacros: [QuickMacroAction] = [
            .escape,
            .rimeLeftShift,
            .altTab,
            .winKey,
            .showDesktop,
            .ctrlAltDelete,
        ],
        mappings: [KeyMapping] = []
    ) {
        self.commandRole = commandRole
        self.capsLockRole = capsLockRole
        self.optionTabSendsAltTab = optionTabSendsAltTab
        self.optionGraveSendsWinTab = optionGraveSendsWinTab
        self.repeatPreset = repeatPreset
        self.toolbarMacros = toolbarMacros
        self.mappings = mappings
    }

    /// Translates a single HID usage into its target Windows scancode under the active single-key remap rules.
    /// Left Shift (`0xE1` -> `0x2A`) and Right Shift (`0xE5` -> `0x36`) are always preserved verbatim for Rime / Weasel.
    public func mappedScancode(for usage: UInt16) -> RDPKeyboardScancode? {
        switch usage {
        case HIDKeyboardUsage.capsLock:
            switch capsLockRole {
            case .capsLock:
                return WindowsScancode.capsLock
            case .escape:
                return WindowsScancode.escape
            case .leftControl:
                return WindowsScancode.leftControl
            }

        case HIDKeyboardUsage.leftGUI:
            switch commandRole {
            case .windowsKey:
                return WindowsScancode.leftWin
            case .control, .swapWithControl:
                return WindowsScancode.leftControl
            }

        case HIDKeyboardUsage.rightGUI:
            switch commandRole {
            case .windowsKey:
                return WindowsScancode.rightWin
            case .control, .swapWithControl:
                return WindowsScancode.rightControl
            }

        case HIDKeyboardUsage.leftControl:
            switch commandRole {
            case .windowsKey, .control:
                return WindowsScancode.leftControl
            case .swapWithControl:
                return WindowsScancode.leftWin
            }

        case HIDKeyboardUsage.rightControl:
            switch commandRole {
            case .windowsKey, .control:
                return WindowsScancode.rightControl
            case .swapWithControl:
                return WindowsScancode.rightWin
            }

        default:
            return HIDKeyboardUsage.scancode(for: usage)
        }
    }
}

/// Persists `KeyRemapConfiguration` in `UserDefaults` so settings survive 7-day Sideloadly re-signing.
public struct KeyRemapConfigurationStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey = "padrdp.key-remap-config.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> KeyRemapConfiguration {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(KeyRemapConfiguration.self, from: data)
        else {
            return KeyRemapConfiguration()
        }
        return decoded
    }

    public func save(_ configuration: KeyRemapConfiguration) {
        guard let data = try? JSONEncoder().encode(configuration) else {
            return
        }
        defaults.set(data, forKey: storageKey)
    }
}
