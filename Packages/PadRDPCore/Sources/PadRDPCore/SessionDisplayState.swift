import Foundation

public enum SessionActivity: Sendable {
    case active, inactive, background
}

/// The session, not the lifetime of a particular UIView, owns the latest decoded picture.
public struct SessionDisplayState<Frame: Sendable>: Sendable {
    public enum SurfaceAction: Sendable { case none, clear, restore }

    public private(set) var isActive = false
    public private(set) var canPresent = false
    private var latest: Frame?
    private var needsKeyframe = false

    public init() {}

    public var visibleFrame: Frame? { canPresent ? latest : nil }

    public mutating func receive(_ frame: Frame) {
        latest = frame
        if canPresent { needsKeyframe = false }
    }

    /// Inactive can mean a foreground system overlay, or the way back from background.
    /// Change input focus immediately but leave the surface in its previous state.
    @discardableResult
    public mutating func setActivity(_ activity: SessionActivity) -> SurfaceAction {
        isActive = activity == .active
        switch activity {
        case .inactive:
            return .none
        case .background:
            guard canPresent else { return .none }
            canPresent = false
            needsKeyframe = false
            return .clear
        case .active:
            guard !canPresent else { return .none }
            canPresent = true
            guard latest != nil else { return .none }
            needsKeyframe = true
            return .restore
        }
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
