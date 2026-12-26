import Foundation
import RDPKit

/// Match the physical modifiers before Command/Ctrl remapping. Targets always name Windows keys.
public enum ShortcutModifier: String, Codable, CaseIterable, Sendable {
    case control, alt, shift, command

    public func label(isTarget: Bool) -> String {
        switch self {
        case .control: "Ctrl"
        case .alt: isTarget ? "Alt" : "Option"
        case .shift: "Shift"
        case .command: isTarget ? "Win" : "⌘"
        }
    }

    init?(usage: UInt16) {
        switch usage {
        case HIDKeyboardUsage.leftControl, HIDKeyboardUsage.rightControl: self = .control
        case HIDKeyboardUsage.leftAlt, HIDKeyboardUsage.rightAlt: self = .alt
        case HIDKeyboardUsage.leftShift, HIDKeyboardUsage.rightShift: self = .shift
        case HIDKeyboardUsage.leftGUI, HIDKeyboardUsage.rightGUI: self = .command
        default: return nil
        }
    }

    var scancodes: (left: RDPKeyboardScancode, right: RDPKeyboardScancode) {
        switch self {
        case .control: (WindowsScancode.leftControl, WindowsScancode.rightControl)
        case .alt: (WindowsScancode.leftAlt, WindowsScancode.rightAlt)
        case .shift: (WindowsScancode.leftShift, WindowsScancode.rightShift)
        case .command: (WindowsScancode.leftWin, WindowsScancode.rightWin)
        }
    }
}

public struct KeyChord: Codable, Hashable, Sendable {
    public var usage: UInt16
    public var modifiers: Set<ShortcutModifier>

    public init(_ usage: UInt16, modifiers: Set<ShortcutModifier> = []) {
        self.usage = usage
        self.modifiers = modifiers
    }

    public func label(isTarget: Bool) -> String {
        let names = ShortcutModifier.allCases.filter(modifiers.contains).map { $0.label(isTarget: isTarget) }
        return (names + [Self.keyName(usage)]).joined(separator: "+")
    }

    // The editor and the arbiter share the same validated list. Standalone modifiers stay live.
    public static let availableKeys = (HIDKeyboardUsage.keyA ... UInt16(0x73)).filter {
        HIDKeyboardUsage.scancode(for: $0) != nil
    }

    public static func keyName(_ usage: UInt16) -> String {
        switch usage {
        case 0x04 ... 0x1D: return String(UnicodeScalar(UInt8(65 + usage - 0x04)))
        case 0x1E ... 0x27: return String((usage - 0x1D) % 10)
        case 0x28 ... 0x39:
            return ["Enter", "Esc", "Backspace", "Tab", "Space", "-", "=", "[", "]", "\\", "#", ";", "'", "`", ",", ".", "/", "Caps Lock"][Int(usage - 0x28)]
        case 0x3A ... 0x45: return "F\(usage - 0x39)"
        case 0x46 ... 0x52:
            return ["Print Screen", "Scroll Lock", "Pause", "Insert", "Home", "Page Up", "Delete", "End", "Page Down", "→", "←", "↓", "↑"][Int(usage - 0x46)]
        case 0x53 ... 0x63:
            return "小键盘 " + ["Num Lock", "/", "*", "-", "+", "Enter", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "."][Int(usage - 0x53)]
        case 0x64: return "ISO \\"
        case 0x65: return "Menu"
        case 0x67: return "小键盘 ="
        case 0x68 ... 0x73: return "F\(usage - 0x68 + 13)"
        default: return "HID \(usage)"
        }
    }
}

public struct KeyMapping: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var source: KeyChord
    public var target: KeyChord

    public init(source: KeyChord, target: KeyChord) {
        id = UUID()
        self.source = source
        self.target = target
    }

    public var label: String {
        "\(source.label(isTarget: false)) → \(target.label(isTarget: true))"
    }

    public func canSave(in mappings: [KeyMapping]) -> Bool {
        KeyChord.availableKeys.contains(source.usage) && KeyChord.availableKeys.contains(target.usage)
            && !mappings.contains { $0.id != id && $0.source == source }
    }
}
