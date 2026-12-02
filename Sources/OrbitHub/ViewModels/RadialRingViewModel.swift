import Foundation
import Observation
import SwiftUI

// MARK: - Animation Timing

/// Timing for the staggered spring expand/collapse and the other ring animations (DESIGN.md §2.2.1).
/// Every duration and delay is divided by the user's animation speed multiplier (`0.5x–2.0x`).
public struct RingAnimationTiming: Equatable, Sendable {
    public static let baseStaggerInterval: TimeInterval = 0.020
    /// Cards fade in during the first 14 % of their travel to hide stacked-shadow artifacts.
    public static let fadeInFraction: Double = 0.14
    public static let baseExpandDuration: TimeInterval = 0.46
    public static let expandBounce: Double = 0.24
    public static let baseCollapseDuration: TimeInterval = 0.28
    public static let baseSelectionDuration: TimeInterval = 0.22
    public static let baseSpringBackDuration: TimeInterval = 0.38
    public static let baseDissolveDuration: TimeInterval = 0.8
    public static let baseReappearDuration: TimeInterval = 0.32

    public let speedMultiplier: Double

    public init(speedMultiplier: Double = 1.0) {
        self.speedMultiplier = AppPreferences.clampAnimationSpeed(speedMultiplier)
    }

    public var staggerInterval: TimeInterval { Self.baseStaggerInterval / speedMultiplier }
    public var expandDuration: TimeInterval { Self.baseExpandDuration / speedMultiplier }
    public var collapseDuration: TimeInterval { Self.baseCollapseDuration / speedMultiplier }
    public var dissolveDuration: TimeInterval { Self.baseDissolveDuration / speedMultiplier }
    public var reappearDuration: TimeInterval { Self.baseReappearDuration / speedMultiplier }

    /// Expansion runs along the arc in slot order: slot 1 first.
    public func expandDelay(forIndex index: Int) -> TimeInterval {
        Double(max(0, index)) * staggerInterval
    }

    /// Collapse runs in reverse slot order: the last slot retracts first.
    public func collapseDelay(forIndex index: Int, slotCount: Int) -> TimeInterval {
        Double(max(0, slotCount - 1 - index)) * staggerInterval
    }

    public func expandTotalDuration(slotCount: Int) -> TimeInterval {
        Double(max(0, slotCount - 1)) * staggerInterval + expandDuration
    }

    public func collapseTotalDuration(slotCount: Int) -> TimeInterval {
        Double(max(0, slotCount - 1)) * staggerInterval + collapseDuration
    }

    public func expandAnimation(forIndex index: Int) -> Animation {
        .spring(duration: expandDuration, bounce: Self.expandBounce).delay(expandDelay(forIndex: index))
    }

    public func collapseAnimation(forIndex index: Int, slotCount: Int) -> Animation {
        .spring(duration: collapseDuration, bounce: 0).delay(collapseDelay(forIndex: index, slotCount: slotCount))
    }

    public var selectionAnimation: Animation {
        .spring(duration: Self.baseSelectionDuration / speedMultiplier, bounce: 0.32)
    }

    public var springBackAnimation: Animation {
        .spring(duration: Self.baseSpringBackDuration / speedMultiplier, bounce: 0.3)
    }

    public var reappearAnimation: Animation {
        .easeOut(duration: reappearDuration)
    }
}

// MARK: - Radial Ring View Model

/// Drives the radial ring: staggered expand/collapse, pointer hover with safe-cancel zones, damped card drags,
/// the running-app quit vortex and dissolve, external file AirDrop state, and haptic feedback.
///
/// Side effects (launching, quitting, AirDrop) are delegated through the `on…` callbacks so the same model
/// can power both the live overlay and a side-effect-free preview.
@MainActor
@Observable
public final class RadialRingViewModel {
    public private(set) var slots: [LaunchSlot]
    public private(set) var preferences: AppPreferences
    public private(set) var layout: RingLayout
    public private(set) var timing: RingAnimationTiming
    public private(set) var interaction = InteractionState()
    public private(set) var dissolveEffect: DissolveEffect?
    /// Card hidden while its dissolve particles play; it fades back in at its home slot afterwards.
    public private(set) var hiddenSlotID: UUID?
    /// Extra geometry scale for hosts smaller than the full panel (e.g. a small preview window).
    /// Folded into the layout instead of a view scale so Liquid Glass stays aligned with the cards.
    public private(set) var viewportScale: CGFloat = 1
    /// `false` turns card drags off (used by the Settings preview, where nothing may be quit).
    @ObservationIgnored public var allowsCardDragging: Bool = true
    /// Slot highlighted whenever the pointer is not over a card (used by the Settings preview to mirror the
    /// slot selected in the list). The live overlay leaves it `nil`.
    @ObservationIgnored public var restingHighlightSlotID: UUID?

    /// Called when a card is clicked (or otherwise activated) while the ring accepts input.
    @ObservationIgnored public var onLaunchRequested: ((LaunchSlot) -> Void)?
    /// Called when a running-app card is released inside the center vortex.
    @ObservationIgnored public var onQuitRequested: ((LaunchSlot) -> Void)?
    /// Called with Finder file URLs dropped inside the `< 80pt` AirDrop zone.
    @ObservationIgnored public var onFilesDropped: (([URL]) -> Void)?
    /// Called when the user cancels the ring via `Esc` or clicking a blank safe-cancel area.
    @ObservationIgnored public var onCancelRequested: (() -> Void)?

    @ObservationIgnored private let launchExecutor: LaunchExecutor?
    @ObservationIgnored private let haptics: HapticService
    @ObservationIgnored private var phaseTask: Task<Void, Never>?
    @ObservationIgnored private var dissolveTask: Task<Void, Never>?
    @ObservationIgnored private var collapseCompletion: (() -> Void)?

    public init(
        slots: [LaunchSlot],
        preferences: AppPreferences,
        launchExecutor: LaunchExecutor? = nil,
        haptics: HapticService? = nil
    ) {
        self.slots = slots
        self.preferences = preferences
        self.layout = RingLayout(slotCount: slots.count, cardSize: preferences.cardSize)
        self.timing = RingAnimationTiming(speedMultiplier: preferences.animationSpeedMultiplier)
        self.launchExecutor = launchExecutor
        self.haptics = haptics ?? HapticService()
        self.haptics.isEnabled = preferences.enableHapticFeedback
    }

    // MARK: Configuration

    public func update(slots newSlots: [LaunchSlot], preferences newPreferences: AppPreferences) {
        slots = newSlots
        preferences = newPreferences
        rebuildLayout()
        timing = RingAnimationTiming(speedMultiplier: newPreferences.animationSpeedMultiplier)
        haptics.isEnabled = newPreferences.enableHapticFeedback

        if let hovered = interaction.hoveredSlotID, !newSlots.contains(where: { $0.id == hovered }) {
            interaction.selectSlotByKeyboard(nil)
        }
    }

    /// Shrinks the ring geometry to fit a smaller host; values are clamped to `0.4...1`.
    public func setViewportScale(_ scale: CGFloat) {
        let clamped = min(1, max(0.4, scale.isFinite ? scale : 1))
        guard abs(clamped - viewportScale) > 0.001 else { return }
        viewportScale = clamped
        rebuildLayout()
    }

    /// Scales the ring geometry so the full ring panel fits inside `area`.
    public func fitViewport(in area: CGSize) {
        guard area.width > 0, area.height > 0 else { return }
        let fullSide = RingLayout.panelSide(slotCount: slots.count, cardScale: preferences.cardSize.scaleFactor)
        setViewportScale(min(area.width, area.height) / fullSide)
    }

    private func rebuildLayout() {
        layout = RingLayout(slotCount: slots.count, cardScale: preferences.cardSize.scaleFactor * viewportScale)
    }

    // MARK: Derived State

    /// Target state for every card's arc travel; per-card staggered animations interpolate toward it.
    public var cardsAreExtended: Bool {
        switch interaction.phase {
        case .expanding, .open:
            return true
        case .hidden, .collapsing:
            return false
        }
    }

    public var acceptsPointerInput: Bool { cardsAreExtended }

    public var invocationMode: InvocationMode? {
        switch interaction.phase {
        case .expanding(let mode), .open(let mode):
            return mode
        case .hidden, .collapsing:
            return nil
        }
    }

    public var isVisibleOrAnimating: Bool {
        interaction.phase != .hidden
    }

    public var acceptsKeyboardInput: Bool {
        cardsAreExtended && interaction.activeCardDrag == nil && dissolveEffect == nil
    }

    public var hoveredSlot: LaunchSlot? {
        interaction.hoveredSlotID.flatMap(slot(withID:))
    }

    public func slot(withID id: UUID) -> LaunchSlot? {
        slots.first { $0.id == id }
    }

    public func isRunning(_ slot: LaunchSlot) -> Bool {
        launchExecutor?.isRunning(slot) ?? false
    }

    public func showsRunningIndicator(for slot: LaunchSlot) -> Bool {
        preferences.showRunningAppIndicator && isRunning(slot)
    }

    public func cardAnimation(forIndex index: Int) -> Animation {
        if case .collapsing = interaction.phase {
            return timing.collapseAnimation(forIndex: index, slotCount: slots.count)
        }
        return timing.expandAnimation(forIndex: index)
    }

    public func dragOffset(for slotID: UUID) -> CGSize {
        guard let drag = interaction.activeCardDrag, drag.slotID == slotID else { return .zero }
        return drag.displayOffset
    }

    public func isShaking(_ slotID: UUID) -> Bool {
        if case .appQuitVortex(let id, true) = interaction.centerHubState {
            return id == slotID
        }
        return false
    }

    /// Text shown in the center capsule: the highlighted slot's name, or a hint for the active center context.
    public var centerCaption: String? {
        switch interaction.centerHubState {
        case .appQuitVortex(let id, let isCritical):
            let name = slot(withID: id)?.displayName ?? ""
            return L10n.tr(isCritical ? "ring.hint.release_to_quit" : "ring.hint.drag_to_quit", name)
        case .appDissolving:
            return nil
        case .externalFileAirDrop(let isInside):
            return L10n.tr(isInside ? "ring.hint.release_to_airdrop" : "ring.hint.drag_to_airdrop")
        case .idle, .safeCancelZone:
            return hoveredSlot?.displayName
        }
    }

    // MARK: Lifecycle

    /// Starts the staggered spring expansion along the arc (slot 1 first, `20ms` apart at `1.0x`).
    public func expand(mode: InvocationMode = .shortcutPinned) {
        switch interaction.phase {
        case .expanding, .open:
            return
        case .hidden, .collapsing:
            break
        }

        phaseTask?.cancel()
        collapseCompletion = nil
        interaction.phase = .expanding(mode)

        let duration = timing.expandTotalDuration(slotCount: slots.count)
        phaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            if case .expanding(let activeMode) = self.interaction.phase {
                self.interaction.phase = .open(activeMode)
            }
        }
    }

    /// Retracts the cards in reverse order and calls `completion` once the last card has settled.
    public func collapse(completion: (() -> Void)? = nil) {
        switch interaction.phase {
        case .hidden:
            completion?()
            return
        case .collapsing:
            if let completion {
                let previous = collapseCompletion
                collapseCompletion = { previous?(); completion() }
            }
            return
        case .expanding, .open:
            break
        }

        phaseTask?.cancel()
        dissolveTask?.cancel()
        dissolveTask = nil
        dissolveEffect = nil
        hiddenSlotID = nil
        if interaction.activeCardDrag != nil {
            withAnimation(timing.springBackAnimation) {
                _ = interaction.endCardDrag(releasedDistanceFromCenter: .infinity)
            }
        }
        interaction.selectSlotByKeyboard(nil)
        interaction.phase = .collapsing
        collapseCompletion = completion

        let duration = timing.collapseTotalDuration(slotCount: slots.count)
        phaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            self.interaction.reset()
            let finished = self.collapseCompletion
            self.collapseCompletion = nil
            finished?()
        }
    }

    /// Collapses (if needed) and plays the expansion again.
    public func replay() {
        collapse { [weak self] in
            self?.expand()
        }
    }

    // MARK: Pointer Hover

    /// Updates hover from a pointer position relative to the ring center, with safe-cancel zones and a selection tick.
    public func updatePointer(offsetFromCenter offset: CGSize) {
        guard acceptsPointerInput else { return }
        let candidate = layout.slotIndex(atOffset: offset).flatMap { index in
            slots.indices.contains(index) ? slots[index].id : nil
        }
        var next = interaction
        next.updatePointerHover(
            candidateSlotID: candidate,
            distanceFromCenter: hypot(offset.width, offset.height),
            outerCancelRadius: layout.outerHoverRadius
        )
        guard next != interaction else { return }
        let previous = interaction.hoveredSlotID
        interaction = next
        if let current = next.hoveredSlotID, current != previous {
            haptics.perform(.selectionTick)
        }
    }

    public func pointerExited() {
        guard acceptsPointerInput else { return }
        var next = interaction
        next.updatePointerHover(
            candidateSlotID: nil,
            distanceFromCenter: .infinity,
            outerCancelRadius: layout.outerHoverRadius
        )
        if let restingID = restingHighlightSlotID, slots.contains(where: { $0.id == restingID }) {
            next.selectSlotByKeyboard(restingID)
        }
        if next != interaction {
            interaction = next
        }
    }

    /// Highlights a slot without pointer input (Settings list selection, right-click target).
    /// Unknown IDs clear the highlight; ignored while the ring is collapsed.
    public func highlightSlot(_ slotID: UUID?) {
        guard cardsAreExtended else { return }
        let validID = slotID.flatMap { id in slots.contains { $0.id == id } ? id : nil }
        var next = interaction
        next.selectSlotByKeyboard(validID)
        if next != interaction {
            interaction = next
        }
    }

    /// Slot whose card lies under `offset` (between the `< 60pt` center zone and the outer ring), if any.
    public func slot(atOffset offset: CGSize) -> LaunchSlot? {
        guard !isBlankArea(offsetFromCenter: offset),
              let index = layout.slotIndex(atOffset: offset),
              slots.indices.contains(index) else {
            return nil
        }
        return slots[index]
    }

    /// Converts a hold-modifier session into a pinned session, so releasing the modifier no longer launches
    /// or closes anything (used while the right-click menu is open).
    /// - Returns: `true` when the mode actually changed.
    @discardableResult
    public func pinToShortcutMode() -> Bool {
        switch interaction.phase {
        case .expanding(.holdModifier):
            interaction.phase = .expanding(.shortcutPinned)
            return true
        case .open(.holdModifier):
            interaction.phase = .open(.shortcutPinned)
            return true
        case .hidden, .collapsing, .expanding(.shortcutPinned), .open(.shortcutPinned):
            return false
        }
    }

    public func activate(slotID: UUID) {
        guard acceptsPointerInput, let slot = slot(withID: slotID) else { return }
        onLaunchRequested?(slot)
    }

    /// Returns `true` when `offset` falls inside the `< 60pt` center blank zone, outside the outer ring, or in the empty back arc.
    public func isBlankArea(offsetFromCenter offset: CGSize) -> Bool {
        let distance = hypot(offset.width, offset.height)
        if distance < InteractionState.centerCriticalRadius || distance > layout.outerHoverRadius {
            return true
        }
        return layout.slotIndex(atOffset: offset) == nil
    }

    /// Requests safe cancellation when the user clicks a blank area of the overlay.
    public func cancelFromBlankArea() {
        guard acceptsPointerInput, interaction.activeCardDrag == nil else { return }
        if case .externalFileAirDrop = interaction.centerHubState { return }
        if case .appDissolving = interaction.centerHubState { return }
        onCancelRequested?()
    }

    /// Evaluates which slot (if any) should launch when the hold-summon modifier key is released.
    /// Returns `nil` inside the safe-cancel zone (`< 60pt` center or outside the ring) or during an active drag/dissolve.
    public func resolveHoldModifierRelease() -> LaunchSlot? {
        guard invocationMode == .holdModifier else { return nil }
        guard interaction.activeCardDrag == nil else { return nil }
        if case .appDissolving = interaction.centerHubState { return nil }
        if interaction.centerHubState == .safeCancelZone { return nil }
        return hoveredSlot
    }

    // MARK: Keyboard Navigation

    /// Dispatches a parsed keyboard command while the overlay is open (`DESIGN.md` §2.1).
    @discardableResult
    public func handleKeyboardCommand(_ command: RingKeyboardCommand) -> Bool {
        switch command {
        case .cancel:
            guard isVisibleOrAnimating else { return false }
            onCancelRequested?()
            return true
        case .confirmSelection:
            return confirmCurrentSelection()
        case .stepSelection(let delta):
            return stepSelection(delta: delta)
        case .activateNumber(let number):
            return activateSlot(atOneBasedNumber: number)
        case .selectLetter(let letter):
            return selectNextSlot(matchingLetter: letter)
        }
    }

    /// Cycles selection clockwise (`delta > 0`) or counter-clockwise (`delta < 0`) with wrap-around.
    @discardableResult
    public func stepSelection(delta: Int) -> Bool {
        guard acceptsKeyboardInput, !slots.isEmpty, delta != 0 else { return false }
        let count = slots.count
        let nextIndex: Int
        if let currentID = interaction.hoveredSlotID,
           let currentIndex = slots.firstIndex(where: { $0.id == currentID }) {
            let step = delta % count
            nextIndex = (currentIndex + step + count) % count
        } else {
            nextIndex = delta > 0 ? 0 : count - 1
        }
        interaction.selectSlotByKeyboard(slots[nextIndex].id)
        haptics.perform(.selectionTick)
        return true
    }

    /// Directly launches the 1-based slot number (`1...9`) when that slot exists.
    @discardableResult
    public func activateSlot(atOneBasedNumber number: Int) -> Bool {
        guard acceptsKeyboardInput, number >= 1, number <= slots.count else { return false }
        let slot = slots[number - 1]
        interaction.selectSlotByKeyboard(slot.id)
        onLaunchRequested?(slot)
        return true
    }

    /// Highlights the next slot matching `rawLetter` (cycling through duplicates when pressed repeatedly).
    @discardableResult
    public func selectNextSlot(matchingLetter rawLetter: String) -> Bool {
        guard acceptsKeyboardInput, !slots.isEmpty else { return false }
        let targetLetter = rawLetter.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !targetLetter.isEmpty else { return false }

        let matchingIndices = slots.indices.filter { slots[$0].effectiveShortcutLetter == targetLetter }
        guard !matchingIndices.isEmpty else { return false }

        let chosenIndex: Int
        if let currentID = interaction.hoveredSlotID,
           let currentSlotIndex = slots.firstIndex(where: { $0.id == currentID }),
           let matchPosition = matchingIndices.firstIndex(of: currentSlotIndex) {
            chosenIndex = matchingIndices[(matchPosition + 1) % matchingIndices.count]
        } else {
            chosenIndex = matchingIndices[0]
        }

        interaction.selectSlotByKeyboard(slots[chosenIndex].id)
        haptics.perform(.selectionTick)
        return true
    }

    /// Launches the currently highlighted slot (triggered by Return / Enter in pinned mode).
    @discardableResult
    public func confirmCurrentSelection() -> Bool {
        guard acceptsKeyboardInput,
              interaction.centerHubState != .safeCancelZone,
              let slot = hoveredSlot else {
            return false
        }
        onLaunchRequested?(slot)
        return true
    }

    // MARK: Card Drag

    public func updateCardDrag(slotID: UUID, translation: CGSize) {
        guard acceptsPointerInput,
              allowsCardDragging,
              hiddenSlotID != slotID,
              let index = slots.firstIndex(where: { $0.id == slotID }) else { return }

        let startedNewDrag = (interaction.activeCardDrag == nil)
        var next = interaction
        if startedNewDrag {
            next.beginCardDrag(slotID: slotID, isRunningApplication: isRunning(slots[index]))
        }
        guard let drag = next.activeCardDrag, drag.slotID == slotID else { return }

        let damped = RadialDragDamping.apply(
            translation: translation,
            slotIndex: index,
            layout: layout,
            allowsInwardTravel: drag.isRunningApplication
        )
        let result = next.updateCardDrag(
            translation: damped,
            cardDistanceFromRingCenter: cardDistanceFromCenter(index: index, offset: damped)
        )
        guard startedNewDrag || result.didUpdateOffset || result.didCrossCriticalBoundary else { return }
        interaction = next
        if result.didCrossCriticalBoundary,
           case .appQuitVortex(_, true) = interaction.centerHubState {
            haptics.perform(.criticalZoneEntry)
        }
    }

    public func endCardDrag(slotID: UUID) {
        guard let drag = interaction.activeCardDrag,
              drag.slotID == slotID,
              let index = slots.firstIndex(where: { $0.id == slotID }) else { return }

        let releaseOffset = drag.displayOffset
        let distance = cardDistanceFromCenter(index: index, offset: releaseOffset)
        let willDissolve = drag.isRunningApplication && distance < InteractionState.centerCriticalRadius

        if willDissolve {
            // Hide the card instantly where it was released; the particles take over from that point.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                hiddenSlotID = slotID
                _ = interaction.endCardDrag(releasedDistanceFromCenter: distance)
            }
            let home = layout.cardCenterOffset(forSlot: index)
            startDissolve(
                slot: slots[index],
                origin: CGSize(width: home.width + releaseOffset.width, height: home.height + releaseOffset.height)
            )
        } else {
            withAnimation(timing.springBackAnimation) {
                _ = interaction.endCardDrag(releasedDistanceFromCenter: distance)
            }
        }
    }

    private func cardDistanceFromCenter(index: Int, offset: CGSize) -> CGFloat {
        let home = layout.cardCenterOffset(forSlot: index)
        return hypot(home.width + offset.width, home.height + offset.height)
    }

    private func startDissolve(slot: LaunchSlot, origin: CGSize) {
        dissolveTask?.cancel()
        let duration = timing.dissolveDuration
        dissolveEffect = DissolveEffect(
            slotID: slot.id,
            origin: origin,
            startDate: Date(),
            duration: duration,
            spread: layout.cardBoxSize.width * 0.55
        )
        haptics.perform(.dissolveCommit)
        onQuitRequested?(slot)

        dissolveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            self.finishDissolve()
        }
    }

    private func finishDissolve() {
        interaction.finishAppDissolve()
        dissolveEffect = nil
        withAnimation(timing.reappearAnimation) {
            hiddenSlotID = nil
        }
    }

    // MARK: External File Drag

    public func isInsideAirDropZone(offsetFromCenter offset: CGSize) -> Bool {
        hypot(offset.width, offset.height) < InteractionState.airDropDropZoneRadius
    }

    public func updateExternalFileDrag(offsetFromCenter offset: CGSize) {
        var next = interaction
        next.updateExternalFileDrag(isDraggingFiles: true, distanceFromCenter: hypot(offset.width, offset.height))
        if next != interaction {
            interaction = next
        }
    }

    public func endExternalFileDrag() {
        var next = interaction
        next.updateExternalFileDrag(isDraggingFiles: false)
        if next != interaction {
            interaction = next
        }
    }

    public func deliverDroppedFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        onFilesDropped?(urls)
    }
}
