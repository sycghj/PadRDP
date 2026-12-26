import Foundation
@_exported import RDPKit

/// USB HID Usage Page 0x07 (Keyboard/Keypad) constants and conversion to IBM PC/AT Set 1 PS/2 scancodes.
public enum HIDKeyboardUsage {
    public static let keyA: UInt16 = 0x04
    public static let keyZ: UInt16 = 0x1D
    public static let digit1: UInt16 = 0x1E
    public static let digit0: UInt16 = 0x27

    public static let enter: UInt16 = 0x28
    public static let escape: UInt16 = 0x29
    public static let backspace: UInt16 = 0x2A
    public static let tab: UInt16 = 0x2B
    public static let space: UInt16 = 0x2C
    public static let hyphen: UInt16 = 0x2D
    public static let equalSign: UInt16 = 0x2E
    public static let openBracket: UInt16 = 0x2F
    public static let closeBracket: UInt16 = 0x30
    public static let backslash: UInt16 = 0x31
    public static let nonUSPound: UInt16 = 0x32
    public static let semicolon: UInt16 = 0x33
    public static let quote: UInt16 = 0x34
    public static let graveAccent: UInt16 = 0x35
    public static let comma: UInt16 = 0x36
    public static let period: UInt16 = 0x37
    public static let slash: UInt16 = 0x38
    public static let capsLock: UInt16 = 0x39

    public static let f1: UInt16 = 0x3A
    public static let f10: UInt16 = 0x43
    public static let f11: UInt16 = 0x44
    public static let f12: UInt16 = 0x45

    public static let printScreen: UInt16 = 0x46
    public static let scrollLock: UInt16 = 0x47
    public static let pause: UInt16 = 0x48
    public static let insert: UInt16 = 0x49
    public static let home: UInt16 = 0x4A
    public static let pageUp: UInt16 = 0x4B
    public static let deleteForward: UInt16 = 0x4C
    public static let end: UInt16 = 0x4D
    public static let pageDown: UInt16 = 0x4E
    public static let rightArrow: UInt16 = 0x4F
    public static let leftArrow: UInt16 = 0x50
    public static let downArrow: UInt16 = 0x51
    public static let upArrow: UInt16 = 0x52
    public static let numLock: UInt16 = 0x53

    public static let leftControl: UInt16 = 0xE0
    public static let leftShift: UInt16 = 0xE1
    public static let leftAlt: UInt16 = 0xE2
    public static let leftGUI: UInt16 = 0xE3
    public static let rightControl: UInt16 = 0xE4
    public static let rightShift: UInt16 = 0xE5
    public static let rightAlt: UInt16 = 0xE6
    public static let rightGUI: UInt16 = 0xE7

    public static func isModifier(_ usage: UInt16) -> Bool {
        (leftControl ... rightGUI).contains(usage)
    }

    /// Typematic repeat eligibility: excludes modifiers, lock keys, and IME mode toggle keys.
    public static func repeatsWhenHeld(_ usage: UInt16) -> Bool {
        switch usage {
        case 0x00 ... 0x03:
            false
        case capsLock, scrollLock, pause, numLock:
            false
        case 0x88, 0x8A, 0x8B:
            false
        case 0x90 ... 0x98:
            false
        case leftControl ... rightGUI:
            false
        default:
            scancode(for: usage) != nil
        }
    }

    /// Maps a USB HID Keyboard Usage (Page 0x07) to an RDP Set 1 PS/2 scancode.
    public static func scancode(for usage: UInt16) -> RDPKeyboardScancode? {
        switch usage {
        // Letters A-Z
        case 0x04: RDPKeyboardScancode(code: 0x1E) // A
        case 0x05: RDPKeyboardScancode(code: 0x30) // B
        case 0x06: RDPKeyboardScancode(code: 0x2E) // C
        case 0x07: RDPKeyboardScancode(code: 0x20) // D
        case 0x08: RDPKeyboardScancode(code: 0x12) // E
        case 0x09: RDPKeyboardScancode(code: 0x21) // F
        case 0x0A: RDPKeyboardScancode(code: 0x22) // G
        case 0x0B: RDPKeyboardScancode(code: 0x23) // H
        case 0x0C: RDPKeyboardScancode(code: 0x17) // I
        case 0x0D: RDPKeyboardScancode(code: 0x24) // J
        case 0x0E: RDPKeyboardScancode(code: 0x25) // K
        case 0x0F: RDPKeyboardScancode(code: 0x26) // L
        case 0x10: RDPKeyboardScancode(code: 0x32) // M
        case 0x11: RDPKeyboardScancode(code: 0x31) // N
        case 0x12: RDPKeyboardScancode(code: 0x18) // O
        case 0x13: RDPKeyboardScancode(code: 0x19) // P
        case 0x14: RDPKeyboardScancode(code: 0x10) // Q
        case 0x15: RDPKeyboardScancode(code: 0x13) // R
        case 0x16: RDPKeyboardScancode(code: 0x1F) // S
        case 0x17: RDPKeyboardScancode(code: 0x14) // T
        case 0x18: RDPKeyboardScancode(code: 0x16) // U
        case 0x19: RDPKeyboardScancode(code: 0x2F) // V
        case 0x1A: RDPKeyboardScancode(code: 0x11) // W
        case 0x1B: RDPKeyboardScancode(code: 0x2D) // X
        case 0x1C: RDPKeyboardScancode(code: 0x15) // Y
        case 0x1D: RDPKeyboardScancode(code: 0x2C) // Z

        // Top-row digits 1-9, 0
        case 0x1E: RDPKeyboardScancode(code: 0x02) // 1
        case 0x1F: RDPKeyboardScancode(code: 0x03) // 2
        case 0x20: RDPKeyboardScancode(code: 0x04) // 3
        case 0x21: RDPKeyboardScancode(code: 0x05) // 4
        case 0x22: RDPKeyboardScancode(code: 0x06) // 5
        case 0x23: RDPKeyboardScancode(code: 0x07) // 6
        case 0x24: RDPKeyboardScancode(code: 0x08) // 7
        case 0x25: RDPKeyboardScancode(code: 0x09) // 8
        case 0x26: RDPKeyboardScancode(code: 0x0A) // 9
        case 0x27: RDPKeyboardScancode(code: 0x0B) // 0

        // Editing & US punctuation
        case 0x28: RDPKeyboardScancode(code: 0x1C) // Enter
        case 0x29: RDPKeyboardScancode(code: 0x01) // Escape
        case 0x2A: RDPKeyboardScancode(code: 0x0E) // Backspace
        case 0x2B: RDPKeyboardScancode(code: 0x0F) // Tab
        case 0x2C: RDPKeyboardScancode(code: 0x39) // Space
        case 0x2D: RDPKeyboardScancode(code: 0x0C) // - _
        case 0x2E: RDPKeyboardScancode(code: 0x0D) // = +
        case 0x2F: RDPKeyboardScancode(code: 0x1A) // [ {
        case 0x30: RDPKeyboardScancode(code: 0x1B) // ] }
        case 0x31: RDPKeyboardScancode(code: 0x2B) // \ |
        case 0x32: RDPKeyboardScancode(code: 0x2B) // Non-US # ~
        case 0x33: RDPKeyboardScancode(code: 0x27) // ; :
        case 0x34: RDPKeyboardScancode(code: 0x28) // ' "
        case 0x35: RDPKeyboardScancode(code: 0x29) // ` ~
        case 0x36: RDPKeyboardScancode(code: 0x33) // , <
        case 0x37: RDPKeyboardScancode(code: 0x34) // . >
        case 0x38: RDPKeyboardScancode(code: 0x35) // / ?
        case 0x39: RDPKeyboardScancode(code: 0x3A) // Caps Lock

        // Function keys F1-F12
        case 0x3A ... 0x43:
            RDPKeyboardScancode(code: 0x3B + (usage - 0x3A))
        case 0x44: RDPKeyboardScancode(code: 0x57) // F11
        case 0x45: RDPKeyboardScancode(code: 0x58) // F12

        // Navigation & System cluster
        case 0x46: RDPKeyboardScancode(code: 0x37, isExtended: true) // PrintScreen
        case 0x47: RDPKeyboardScancode(code: 0x46) // ScrollLock
        // 0x48 Pause uses multi-byte E1 prefix; intentionally omitted from single-scancode fast-path
        case 0x49: RDPKeyboardScancode(code: 0x52, isExtended: true) // Insert
        case 0x4A: RDPKeyboardScancode(code: 0x47, isExtended: true) // Home
        case 0x4B: RDPKeyboardScancode(code: 0x49, isExtended: true) // PageUp
        case 0x4C: RDPKeyboardScancode(code: 0x53, isExtended: true) // Delete Forward
        case 0x4D: RDPKeyboardScancode(code: 0x4F, isExtended: true) // End
        case 0x4E: RDPKeyboardScancode(code: 0x51, isExtended: true) // PageDown
        case 0x4F: RDPKeyboardScancode(code: 0x4D, isExtended: true) // Right Arrow
        case 0x50: RDPKeyboardScancode(code: 0x4B, isExtended: true) // Left Arrow
        case 0x51: RDPKeyboardScancode(code: 0x50, isExtended: true) // Down Arrow
        case 0x52: RDPKeyboardScancode(code: 0x48, isExtended: true) // Up Arrow

        // Keypad
        case 0x53: RDPKeyboardScancode(code: 0x45) // NumLock
        case 0x54: RDPKeyboardScancode(code: 0x35, isExtended: true) // KP /
        case 0x55: RDPKeyboardScancode(code: 0x37) // KP *
        case 0x56: RDPKeyboardScancode(code: 0x4A) // KP -
        case 0x57: RDPKeyboardScancode(code: 0x4E) // KP +
        case 0x58: RDPKeyboardScancode(code: 0x1C, isExtended: true) // KP Enter
        case 0x59: RDPKeyboardScancode(code: 0x4F) // KP 1
        case 0x5A: RDPKeyboardScancode(code: 0x50) // KP 2
        case 0x5B: RDPKeyboardScancode(code: 0x51) // KP 3
        case 0x5C: RDPKeyboardScancode(code: 0x4B) // KP 4
        case 0x5D: RDPKeyboardScancode(code: 0x4C) // KP 5
        case 0x5E: RDPKeyboardScancode(code: 0x4D) // KP 6
        case 0x5F: RDPKeyboardScancode(code: 0x47) // KP 7
        case 0x60: RDPKeyboardScancode(code: 0x48) // KP 8
        case 0x61: RDPKeyboardScancode(code: 0x49) // KP 9
        case 0x62: RDPKeyboardScancode(code: 0x52) // KP 0
        case 0x63: RDPKeyboardScancode(code: 0x53) // KP .
        case 0x64: RDPKeyboardScancode(code: 0x56) // Non-US \ | (ISO 102nd key)
        case 0x65: RDPKeyboardScancode(code: 0x5D, isExtended: true) // Context Menu / Application
        case 0x67: RDPKeyboardScancode(code: 0x59) // KP =

        // F13-F24
        case 0x68 ... 0x73:
            RDPKeyboardScancode(code: 0x64 + (usage - 0x68))

        // International / JIS keys
        case 0x87: RDPKeyboardScancode(code: 0x73) // Intl1 (Ro)
        case 0x88: RDPKeyboardScancode(code: 0x70) // Intl2 (Kana)
        case 0x89: RDPKeyboardScancode(code: 0x7D) // Intl3 (Yen)
        case 0x8A: RDPKeyboardScancode(code: 0x79) // Intl4 (Convert)
        case 0x8B: RDPKeyboardScancode(code: 0x7B) // Intl5 (NonConvert)
        case 0x90: RDPKeyboardScancode(code: 0x79) // LANG1
        case 0x91: RDPKeyboardScancode(code: 0x7B) // LANG2

        // Left & Right Modifiers (distinguished accurately for Rime / Weasel Shift behavior)
        case 0xE0: RDPKeyboardScancode(code: 0x1D, isExtended: false) // Left Control
        case 0xE1: RDPKeyboardScancode(code: 0x2A, isExtended: false) // Left Shift
        case 0xE2: RDPKeyboardScancode(code: 0x38, isExtended: false) // Left Alt (Option)
        case 0xE3: RDPKeyboardScancode(code: 0x5B, isExtended: true)  // Left GUI (Win / Command)
        case 0xE4: RDPKeyboardScancode(code: 0x1D, isExtended: true)  // Right Control
        case 0xE5: RDPKeyboardScancode(code: 0x36, isExtended: false) // Right Shift (Set 1 0x36, non-extended)
        case 0xE6: RDPKeyboardScancode(code: 0x38, isExtended: true)  // Right Alt (Option)
        case 0xE7: RDPKeyboardScancode(code: 0x5C, isExtended: true)  // Right GUI (Win / Command)

        default:
            nil
        }
    }
}

/// Named common Windows scancodes for clean macro & remapping definitions.
public enum WindowsScancode {
    public static let escape = RDPKeyboardScancode(code: 0x01)
    public static let tab = RDPKeyboardScancode(code: 0x0F)
    public static let grave = RDPKeyboardScancode(code: 0x29)
    public static let enter = RDPKeyboardScancode(code: 0x1C)
    public static let backspace = RDPKeyboardScancode(code: 0x0E)
    public static let space = RDPKeyboardScancode(code: 0x39)
    public static let capsLock = RDPKeyboardScancode(code: 0x3A)
    public static let keyD = RDPKeyboardScancode(code: 0x20)
    public static let deleteForward = RDPKeyboardScancode(code: 0x53, isExtended: true)

    public static let leftControl = RDPKeyboardScancode(code: 0x1D)
    public static let rightControl = RDPKeyboardScancode(code: 0x1D, isExtended: true)
    public static let leftShift = RDPKeyboardScancode(code: 0x2A)
    public static let rightShift = RDPKeyboardScancode(code: 0x36)
    public static let leftAlt = RDPKeyboardScancode(code: 0x38)
    public static let rightAlt = RDPKeyboardScancode(code: 0x38, isExtended: true)
    public static let leftWin = RDPKeyboardScancode(code: 0x5B, isExtended: true)
    public static let rightWin = RDPKeyboardScancode(code: 0x5C, isExtended: true)
}
