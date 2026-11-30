import CoreGraphics
import Foundation

/// How the radial ring was summoned in the current session.
public enum InvocationMode: String, Codable, Equatable, Sendable {
    /// Hold modifier key, glide to sector, release to launch.
    case holdModifier
    /// Press shortcut once to keep the ring pinned for click or keyboard navigation.
    case shortcutPinned
}

/// Lifecycle phase of the radial ring overlay.
public enum RingLifecyclePhase: Equatable, Sendable {
    case hidden
    case expanding(InvocationMode)
    case open(InvocationMode)
    case collapsing
}

/// Dual-context state of the ring's center hub (safe cancel, app-quit vortex, or file AirDrop).
public enum CenterHubState: Equatable, Sendable {
    case idle
    case safeCancelZone
    case appQuitVortex(slotID: UUID, isInsideCriticalZone: Bool)
    case appDissolving(slotID: UUID)
    case externalFileAirDrop(isInsideDropZone: Bool)
}

/// Tracks a dragged sector card with 0.5pt sub-pixel debouncing to prevent jitter-induced redraws.
public struct CardDragState: Equatable, Sendable {
    public let slotID: UUID
    public let isRunningApplication: Bool
    public private(set) var rawOffset: CGSize
    public private(set) var displayOffset: CGSize

    public init(
        slotID: UUID,
        isRunningApplication: Bool,
        initialOffset: CGSize = .zero
    ) {
        self.slotID = slotID
        self.isRunningApplication = isRunningApplication
        self.rawOffset = initialOffset
        self.displayOffset = initialOffset
    }

    /// Applies sub-pixel debounce; returns `true` only when visible `displayOffset` advances by at least `threshold`.
    @discardableResult
    public mutating func registerTranslation(
        _ newOffset: CGSize,
        threshold: CGFloat = InteractionState.subPixelDebounceThreshold
    ) -> Bool {
        rawOffset = newOffset
        let dx = newOffset.width - displayOffset.width
        let dy = newOffset.height - displayOffset.height
        if hypot(dx, dy) >= threshold || (newOffset == .zero && displayOffset != .zero) {
            displayOffset = newOffset
            return true
        }
        return false
    }
}

/// Pure value-type state machine managing hover, center cancel zone, drag debounce, and center hub context.
public struct InteractionState: Equatable, Sendable {
    /// Minimum Euclidean delta (in points) before updating a dragged card's rendered offset.
    public static let subPixelDebounceThreshold: CGFloat = 0.5
    /// Inner radius (`< 60pt`) where cursor hover clears for safe cancellation and running-app vortex triggers critical pull.
    public static let centerCriticalRadius: CGFloat = 60.0
    /// Center drop radius (`< 80pt`) for external Finder file AirDrop sharing.
    public static let airDropDropZoneRadius: CGFloat = 80.0

    public var phase: RingLifecyclePhase
    public private(set) var hoveredSlotID: UUID?
    public private(set) var activeCardDrag: CardDragState?
    public private(set) var centerHubState: CenterHubState

    public init(
        phase: RingLifecyclePhase = .hidden,
        hoveredSlotID: UUID? = nil,
        activeCardDrag: CardDragState? = nil,
        centerHubState: CenterHubState = .idle
    ) {
        self.phase = phase
        self.hoveredSlotID = hoveredSlotID
        self.activeCardDrag = activeCardDrag
        self.centerHubState = centerHubState
    }

    /// Updates pointer hover state while enforcing DESIGN.md §2.1 safe cancellation in center (`< 60pt`) and outside outer ring.
    public mutating func updatePointerHover(
        candidateSlotID: UUID?,
        distanceFromCenter: CGFloat,
        outerCancelRadius: CGFloat? = nil
    ) {
        guard activeCardDrag == nil else { return }
        if case .externalFileAirDrop = centerHubState { return }
        if case .appDissolving = centerHubState { return }

        let isInsideCenterBlank = distanceFromCenter < Self.centerCriticalRadius
        let isOutsideRing = outerCancelRadius.map { distanceFromCenter > $0 } ?? false

        if isInsideCenterBlank || isOutsideRing {
            hoveredSlotID = nil
            centerHubState = .safeCancelZone
        } else {
            hoveredSlotID = candidateSlotID
            centerHubState = .idle
        }
    }

    /// Explicitly selects a slot via keyboard navigation (arrows, Tab, digits 1–9, or shortcut letter).
    public mutating func selectSlotByKeyboard(_ slotID: UUID?) {
        guard activeCardDrag == nil else { return }
        hoveredSlotID = slotID
        if slotID != nil, centerHubState == .safeCancelZone {
            centerHubState = .idle
        }
    }

    /// Starts dragging a preset sector card. Only running applications summon the center quit vortex.
    public mutating func beginCardDrag(slotID: UUID, isRunningApplication: Bool) {
        hoveredSlotID = slotID
        activeCardDrag = CardDragState(slotID: slotID, isRunningApplication: isRunningApplication)
        if isRunningApplication {
            centerHubState = .appQuitVortex(slotID: slotID, isInsideCriticalZone: false)
        } else {
            centerHubState = .idle
        }
    }

    /// Updates card drag offset with 0.5pt sub-pixel debounce and tracks critical vortex entry (`< 60pt`).
    /// - Returns: A tuple indicating `(didCommitDisplayOffset, didEnterCriticalZoneTransition)`.
    @discardableResult
    public mutating func updateCardDrag(
        translation: CGSize,
        cardDistanceFromRingCenter: CGFloat
    ) -> (didUpdateOffset: Bool, didCrossCriticalBoundary: Bool) {
        guard var drag = activeCardDrag else {
            return (false, false)
        }

        let didUpdateOffset = drag.registerTranslation(translation)
        activeCardDrag = drag

        guard drag.isRunningApplication else {
            return (didUpdateOffset, false)
        }

        let isNowCritical = cardDistanceFromRingCenter < Self.centerCriticalRadius
        let wasCritical: Bool
        if case .appQuitVortex(_, let previous) = centerHubState {
            wasCritical = previous
        } else {
            wasCritical = false
        }

        centerHubState = .appQuitVortex(slotID: drag.slotID, isInsideCriticalZone: isNowCritical)
        return (didUpdateOffset, isNowCritical != wasCritical)
    }

    /// Completes a card drag; transitions to `.appDissolving` if a running app was released inside `< 60pt` vortex.
    public mutating func endCardDrag(releasedDistanceFromCenter: CGFloat) -> Bool {
        guard let drag = activeCardDrag else { return false }
        activeCardDrag = nil

        if drag.isRunningApplication && releasedDistanceFromCenter < Self.centerCriticalRadius {
            hoveredSlotID = nil
            centerHubState = .appDissolving(slotID: drag.slotID)
            return true
        }

        centerHubState = .idle
        return false
    }

    /// Clears the dissolving state once the 0.8s particle animation finishes and restores the preset slot.
    public mutating func finishAppDissolve() {
        if case .appDissolving = centerHubState {
            centerHubState = .idle
        }
    }

    /// Updates external Finder file drag state, activating pulsing AirDrop indicator inside `< 80pt` radius.
    public mutating func updateExternalFileDrag(isDraggingFiles: Bool, distanceFromCenter: CGFloat? = nil) {
        guard activeCardDrag == nil else { return }
        if isDraggingFiles {
            hoveredSlotID = nil
            let insideDropZone = distanceFromCenter.map { $0 < Self.airDropDropZoneRadius } ?? false
            centerHubState = .externalFileAirDrop(isInsideDropZone: insideDropZone)
        } else if case .externalFileAirDrop = centerHubState {
            centerHubState = .idle
        }
    }

    /// Resets transient interaction state when the radial ring closes.
    public mutating func reset() {
        phase = .hidden
        hoveredSlotID = nil
        activeCardDrag = nil
        centerHubState = .idle
    }
}
