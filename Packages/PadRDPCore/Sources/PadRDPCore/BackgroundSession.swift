import Foundation

public enum BackgroundPolicy: String, Codable, CaseIterable, Sendable {
    case keep, resume, disconnect
}

/// The OS can suspend the process at any time. Never depend on a timer firing
/// in the background, or infer a dead TCP connection from an idle desktop.
public struct BackgroundSession: Sendable {
    public enum Action: Equatable, Sendable {
        case none, disconnect, waitForForeground, reconnect
    }

    private enum State: Sendable {
        case foreground
        case background
        case waiting
        case checking(until: ContinuousClock.Instant)
    }

    private let policy: BackgroundPolicy
    private var state = State.foreground

    public init(policy: BackgroundPolicy = .keep) {
        self.policy = policy
    }

    public mutating func activity(_ activity: SessionActivity, now: ContinuousClock.Instant = .now) -> Action {
        switch (activity, state) {
        case (.background, .foreground), (.background, .checking):
            state = .background
            return policy == .disconnect ? .disconnect : .none
        case (.active, .waiting):
            state = .foreground
            return .reconnect
        case (.active, .background):
            // A suspended socket may only report its failure after the app wakes.
            state = .checking(until: now.advanced(by: .seconds(40)))
            return .none
        default:
            return .none
        }
    }

    public mutating func ended(
        wasConnected: Bool, transient: Bool, active: Bool, now: ContinuousClock.Instant = .now
    ) -> Action {
        let previous = state
        state = .foreground
        guard policy == .resume, wasConnected, transient else { return .none }
        switch previous {
        case .background: break
        case .checking(let deadline) where now < deadline: break
        default: return .none
        }
        if active { return .reconnect }
        state = .waiting
        return .waitForForeground
    }
}
