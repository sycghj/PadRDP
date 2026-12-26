import Foundation

/// The session, not the lifetime of a particular UIView, owns the latest decoded picture.
public struct SessionDisplayState<Frame: Sendable>: Sendable {
    public private(set) var isActive = false
    private var latest: Frame?
    private var needsKeyframe = false

    public init() {}

    public var visibleFrame: Frame? { isActive ? latest : nil }

    public mutating func receive(_ frame: Frame) {
        latest = frame
        if isActive { needsKeyframe = false }
    }

    /// Scene and application notifications can describe the same transition.
    @discardableResult
    public mutating func setActive(_ active: Bool) -> Bool {
        guard active != isActive else { return false }
        isActive = active
        needsKeyframe = active && latest != nil
        return true
    }

    /// Consume once, even if Display Control becomes ready after the app resumes.
    public mutating func takeRefreshRequest(manual: Bool = false) -> Bool {
        guard isActive, latest != nil, manual || needsKeyframe else { return false }
        needsKeyframe = false
        return true
    }

    public mutating func clear() {
        latest = nil
        needsKeyframe = false
    }
}

/// Fraction of available travel, so resizing and folding never put the grip off screen.
public struct SessionToolbarPlacement: Equatable, Sendable {
    private var x: CGFloat = 0.5
    private var y: CGFloat = 0

    public init() {}

    public func moved(by delta: CGSize, in area: CGSize, bar: CGSize) -> Self {
        var result = self
        if area.width > bar.width {
            result.x = min(1, max(0, x + delta.width / (area.width - bar.width)))
        }
        if area.height > bar.height {
            result.y = min(1, max(0, y + delta.height / (area.height - bar.height)))
        }
        return result
    }

    public func center(in area: CGSize, bar: CGSize) -> CGPoint {
        CGPoint(
            x: area.width / 2 + (x - 0.5) * max(0, area.width - bar.width),
            y: area.height / 2 + (y - 0.5) * max(0, area.height - bar.height)
        )
    }
}
