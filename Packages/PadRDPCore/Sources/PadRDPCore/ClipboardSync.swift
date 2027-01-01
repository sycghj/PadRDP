import Foundation
import RDPKit

public enum ClipboardMode: String, CaseIterable, Sendable {
    case off, manual, automatic
}

/// One instance per connection. Only an explicit pull or foreground automatic mode
/// can authorize replacing the system pasteboard.
public struct ClipboardSync: Sendable {
    public let mode: ClipboardMode
    public private(set) var active = false
    public private(set) var pendingPull: Int?
    private var observedCount: Int?
    private var writtenTextHash: Int?

    public init(mode: ClipboardMode, changeCount: Int? = nil) {
        self.mode = mode
        observedCount = changeCount
    }

    public mutating func setActive(_ active: Bool) {
        self.active = active && mode != .off
        if !self.active { pendingPull = nil }
    }

    public var automaticallyFetches: Bool { active && mode == .automatic }

    public mutating func beginPull(number: Int, changeCount: Int) {
        guard active, mode == .manual else { return }
        pendingPull = number
        observedCount = changeCount
    }

    public mutating func cancelPull() {
        pendingPull = nil
    }

    /// A later local copy wins over a still outstanding response.
    public mutating func acceptRemote(number: Int, changeCount: Int) -> Bool {
        guard active, automaticallyFetches || pendingPull == number else { return false }
        pendingPull = nil
        return observedCount == changeCount
    }

    public mutating func didWrite(_ text: String, changeCount: Int) {
        // UIKit can increment changeCount at the end of the run loop.
        writtenTextHash = observedCount == changeCount ? text.hashValue : nil
        observedCount = changeCount
    }

    public func needsLocalRead(changeCount: Int) -> Bool {
        automaticallyFetches && observedCount != nil && observedCount != changeCount
    }

    public mutating func takeLocalChange(_ text: String?, changeCount: Int) -> Bool {
        guard needsLocalRead(changeCount: changeCount) else { return false }
        observedCount = changeCount
        defer { writtenTextHash = nil }
        guard let text else { return false }
        return text.hashValue != writtenTextHash && Self.canShare(text)
    }

    public static func canShare(_ text: String) -> Bool {
        !text.isEmpty && !text.utf8.contains(0) && RDPClipboardLimits.canPublishUnicodeText(text)
    }

    public static func localText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
    }
}
