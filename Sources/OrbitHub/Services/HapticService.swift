import AppKit
import Foundation

/// Trackpad feedback moments defined in DESIGN.md §2.2.4.
public enum HapticEvent: CaseIterable, Sendable {
    /// Pointer glides onto a different sector card.
    case selectionTick
    /// A dragged running-app card enters the `< 60pt` center vortex.
    case criticalZoneEntry
    /// A running-app card was released inside the vortex and starts dissolving.
    case dissolveCommit

    public var pattern: NSHapticFeedbackManager.FeedbackPattern {
        switch self {
        case .selectionTick:
            return .alignment
        case .criticalZoneEntry:
            return .levelChange
        case .dissolveCommit:
            return .generic
        }
    }

    /// Minimum spacing between two events of the same kind; rapid sweeps across cards are thinned out.
    public var minimumInterval: TimeInterval {
        switch self {
        case .selectionTick:
            return 0.025
        case .criticalZoneEntry, .dissolveCommit:
            return 0
        }
    }
}

/// Abstraction over the system haptic performer so feedback can be verified in unit tests.
@MainActor
public protocol HapticFeedbackPerforming: AnyObject {
    func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern)
}

@MainActor
final class SystemHapticPerformer: HapticFeedbackPerforming {
    func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

/// Delivers trackpad haptic feedback, honouring the user's on/off preference and per-event throttling.
@MainActor
public final class HapticService {
    public var isEnabled: Bool

    private let performer: any HapticFeedbackPerforming
    private let clock: () -> TimeInterval
    private var lastPerformedAt: [HapticEvent: TimeInterval] = [:]

    public init(
        isEnabled: Bool = true,
        performer: (any HapticFeedbackPerforming)? = nil,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.isEnabled = isEnabled
        self.performer = performer ?? SystemHapticPerformer()
        self.clock = clock
    }

    /// Performs `event` unless haptics are disabled or the same event fired within its minimum interval.
    /// - Returns: `true` when feedback was actually sent to the performer.
    @discardableResult
    public func perform(_ event: HapticEvent) -> Bool {
        guard isEnabled else { return false }
        let now = clock()
        if let last = lastPerformedAt[event], now - last < event.minimumInterval {
            return false
        }
        lastPerformedAt[event] = now
        performer.perform(event.pattern)
        return true
    }
}
