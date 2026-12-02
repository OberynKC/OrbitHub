import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Overlay Geometry Helpers

/// Pure coordinate and screen-clamping helpers shared by `OverlayPanelController` and unit tests.
public enum OverlayPanelGeometry {
    /// Computes an extra geometry scale factor so the ring fits within `screenFrame` with comfortable margins.
    public static func viewportScale(
        fullPanelSide: CGFloat,
        screenFrame: CGRect,
        margin: CGFloat = 24
    ) -> CGFloat {
        guard fullPanelSide > 0 else { return 1 }
        let availableWidth = max(120, screenFrame.width - margin * 2)
        let availableHeight = max(120, screenFrame.height - margin * 2)
        let maxSide = min(availableWidth, availableHeight)
        guard fullPanelSide > maxSide else { return 1 }
        return min(1, max(0.4, maxSide / fullPanelSide))
    }

    /// Calculates the AppKit screen frame for a square overlay panel anchored at the cursor or screen center,
    /// clamped to remain completely inside `screenFrame`.
    public static func panelFrame(
        side: CGFloat,
        cursorLocation: CGPoint,
        screenFrame: CGRect,
        anchorAtScreenCenter: Bool
    ) -> CGRect {
        let clampedSide = max(1, side)
        let desiredCenter = anchorAtScreenCenter
            ? CGPoint(x: screenFrame.midX, y: screenFrame.midY)
            : cursorLocation

        var originX = desiredCenter.x - clampedSide / 2
        var originY = desiredCenter.y - clampedSide / 2

        if clampedSide <= screenFrame.width {
            originX = min(max(originX, screenFrame.minX), screenFrame.maxX - clampedSide)
        } else {
            originX = screenFrame.midX - clampedSide / 2
        }

        if clampedSide <= screenFrame.height {
            originY = min(max(originY, screenFrame.minY), screenFrame.maxY - clampedSide)
        } else {
            originY = screenFrame.midY - clampedSide / 2
        }

        return CGRect(x: originX.rounded(), y: originY.rounded(), width: clampedSide, height: clampedSide)
    }

    /// Converts an AppKit y-up point inside the panel's content view into a y-down offset from the ring center.
    public static func ringOffsetFromAppKitPoint(_ pointInView: CGPoint, viewBounds: CGRect) -> CGSize {
        CGSize(
            width: pointInView.x - viewBounds.midX,
            height: viewBounds.midY - pointInView.y
        )
    }

    /// Converts an AppKit y-up global screen point (`NSEvent.mouseLocation`) into a y-down offset from the panel center.
    public static func ringOffsetFromScreenPoint(_ screenPoint: CGPoint, panelFrame: CGRect) -> CGSize {
        ringOffsetFromAppKitPoint(screenPoint, viewBounds: panelFrame)
    }
}

// MARK: - Cross-Space Borderless Overlay Panel

/// Transparent, non-activating `NSPanel` configured to float across all macOS Spaces and full-screen apps.
final class OverlayPanel: NSPanel {
    var onCancelOperation: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancelOperation?()
    }
}

// MARK: - AppKit Dragging Destination & Hover Tracking Container

/// Hosts `RadialRingView` inside `OverlayPanel`, handling AppKit `NSDraggingDestination` for external Finder
/// files and `.activeAlways` pointer tracking so hover works reliably while the panel is non-activating.
@MainActor
final class OverlayDropContainerView: NSView {
    private let viewModel: RadialRingViewModel
    private let airDropService: AirDropService
    private let hostingView: NSHostingView<RadialRingView>
    private var trackingArea: NSTrackingArea?
    private var cachedDragSequenceNumber: Int?
    private var cachedDragHasValidFiles = false

    init(viewModel: RadialRingViewModel, airDropService: AirDropService) {
        self.viewModel = viewModel
        self.airDropService = airDropService
        self.hostingView = NSHostingView(rootView: RadialRingView(
            viewModel: viewModel,
            enablesSwiftUIHover: false,
            enablesSwiftUIFileDrop: false
        ))

        let side = viewModel.layout.panelSide
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        hostingView.sizingOptions = []
        hostingView.frame = bounds
        hostingView.autoresizingMask = [.width, .height]
        addSubview(hostingView)

        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let offset = OverlayPanelGeometry.ringOffsetFromAppKitPoint(localPoint, viewBounds: bounds)
        viewModel.updatePointer(offsetFromCenter: offset)
    }

    override func mouseExited(with event: NSEvent) {
        viewModel.pointerExited()
    }

    // MARK: NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard hasValidDraggedFiles(for: sender) else { return [] }
        let offset = dragOffset(for: sender)
        viewModel.updateExternalFileDrag(offsetFromCenter: offset)
        // Return `.copy` on enter so AppKit continues delivering `draggingUpdated` as the cursor approaches center.
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard hasValidDraggedFiles(for: sender) else {
            viewModel.endExternalFileDrag()
            return []
        }
        let offset = dragOffset(for: sender)
        viewModel.updateExternalFileDrag(offsetFromCenter: offset)
        return viewModel.isInsideAirDropZone(offsetFromCenter: offset) ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        resetCachedDragState()
        viewModel.endExternalFileDrag()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        resetCachedDragState()
        viewModel.endExternalFileDrag()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard hasValidDraggedFiles(for: sender) else { return false }
        return viewModel.isInsideAirDropZone(offsetFromCenter: dragOffset(for: sender))
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let offset = dragOffset(for: sender)
        let urls = airDropService.extractFileURLs(from: sender.draggingPasteboard)
        let isInside = viewModel.isInsideAirDropZone(offsetFromCenter: offset)
        resetCachedDragState()
        viewModel.endExternalFileDrag()

        guard isInside, !urls.isEmpty else { return false }
        viewModel.deliverDroppedFiles(urls)
        return true
    }

    private func hasValidDraggedFiles(for sender: any NSDraggingInfo) -> Bool {
        let sequence = sender.draggingSequenceNumber
        if cachedDragSequenceNumber != sequence {
            cachedDragSequenceNumber = sequence
            cachedDragHasValidFiles = !airDropService.extractFileURLs(from: sender.draggingPasteboard).isEmpty
        }
        return cachedDragHasValidFiles
    }

    private func resetCachedDragState() {
        cachedDragSequenceNumber = nil
        cachedDragHasValidFiles = false
    }

    private func dragOffset(for sender: any NSDraggingInfo) -> CGSize {
        let localPoint = convert(sender.draggingLocation, from: nil)
        return OverlayPanelGeometry.ringOffsetFromAppKitPoint(localPoint, viewBounds: bounds)
    }
}

// MARK: - Overlay Panel Controller

/// Coordinates the live radial overlay: cross-Space `NSPanel` placement, hover tracking, safe cancel with
/// previous-app focus restoration, target launching, running-app center quit, Finder file AirDrop, and the
/// card right-click menu.
@MainActor
public final class OverlayPanelController {
    public let viewModel: RadialRingViewModel
    public var onVisibilityChanged: ((_ isOpen: Bool, _ mode: InvocationMode?) -> Void)?
    /// Called with the action chosen from a card's right-click menu. For `.remove` the ring stays open and is
    /// refreshed from `SlotStore` afterwards; for every other action the ring closes first.
    public var onSlotContextAction: ((SlotContextAction, LaunchSlot) -> Void)?

    private let slotStore: SlotStore
    private let launchExecutor: LaunchExecutor
    private let airDropService: AirDropService
    private let panel: OverlayPanel
    private let containerView: OverlayDropContainerView

    private var previousFrontmostApplication: NSRunningApplication?
    private var globalMouseMoveMonitor: Any?
    private var globalMouseDownMonitor: Any?
    private var localKeyDownMonitor: Any?
    private var localRightMouseDownMonitor: Any?
    private var activeContextMenu: SectorCardContextMenu?

    public init(
        slotStore: SlotStore,
        launchExecutor: LaunchExecutor,
        airDropService: AirDropService = AirDropService(),
        haptics: HapticService? = nil
    ) {
        self.slotStore = slotStore
        self.launchExecutor = launchExecutor
        self.airDropService = airDropService
        self.viewModel = RadialRingViewModel(
            slots: slotStore.slots,
            preferences: slotStore.preferences,
            launchExecutor: launchExecutor,
            haptics: haptics
        )

        let side = viewModel.layout.panelSide
        let initialFrame = NSRect(x: 0, y: 0, width: side, height: side)
        self.panel = OverlayPanel(contentRect: initialFrame)
        self.containerView = OverlayDropContainerView(viewModel: viewModel, airDropService: airDropService)
        self.panel.contentView = containerView

        bindCallbacks()
    }

    public var isVisible: Bool {
        panel.isVisible && viewModel.cardsAreExtended
    }

    /// Refreshes slots and preferences from `SlotStore` without interrupting an idle hidden state.
    public func syncFromStore() {
        viewModel.update(slots: slotStore.slots, preferences: slotStore.preferences)
    }

    /// Presents the radial ring overlay in `.holdModifier` or `.shortcutPinned` mode.
    public func present(mode: InvocationMode) {
        syncFromStore()
        launchExecutor.refreshRunningApplications()

        if !panel.isVisible {
            capturePreviousFrontmostApplication()
        }

        let cursorLocation = NSEvent.mouseLocation
        let targetScreen = Self.screen(containing: cursorLocation) ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let fullSide = RingLayout.panelSide(
            slotCount: viewModel.slots.count,
            cardScale: viewModel.preferences.cardSize.scaleFactor
        )
        let scale = OverlayPanelGeometry.viewportScale(fullPanelSide: fullSide, screenFrame: visibleFrame)
        viewModel.setViewportScale(scale)

        let panelSide = viewModel.layout.panelSide
        let frame = OverlayPanelGeometry.panelFrame(
            side: panelSide,
            cursorLocation: cursorLocation,
            screenFrame: visibleFrame,
            anchorAtScreenCenter: viewModel.preferences.anchorRingAtScreenCenter
        )

        panel.setFrame(frame, display: true)
        containerView.frame = NSRect(origin: .zero, size: frame.size)

        panel.orderFrontRegardless()
        if mode == .shortcutPinned {
            panel.makeKey()
        }

        viewModel.expand(mode: mode)

        // Sync initial cursor position so a centered ring starts cleanly in the `< 60pt` safe cancel zone.
        let initialOffset = OverlayPanelGeometry.ringOffsetFromScreenPoint(cursorLocation, panelFrame: frame)
        viewModel.updatePointer(offsetFromCenter: initialOffset)

        installOpenMonitors()
        onVisibilityChanged?(true, mode)
    }

    /// Toggles pinned mode (`⌥Space`): closes cleanly if open, otherwise opens in `.shortcutPinned`.
    public func togglePinned() {
        if isVisible {
            dismiss(restorePreviousApplication: true)
        } else {
            present(mode: .shortcutPinned)
        }
    }

    /// Completes a hold-modifier gesture: launches the hovered sector or safely cancels if in a blank zone.
    public func handleHoldModifierReleased() {
        guard viewModel.invocationMode == .holdModifier else { return }

        if let targetSlot = viewModel.resolveHoldModifierRelease() {
            launchAndDismiss(targetSlot)
            return
        }

        // If a running app is mid-dissolve in the center vortex, keep the ring visible until dissolve finishes.
        if case .appDissolving = viewModel.interaction.centerHubState {
            return
        }

        dismiss(restorePreviousApplication: true)
    }

    /// Routes keyboard navigation, direct digit activation, letter lookup, Enter, and Esc.
    @discardableResult
    public func handleKeyboardCommand(_ command: RingKeyboardCommand) -> Bool {
        viewModel.handleKeyboardCommand(command)
    }

    /// Collapses the ring in reverse slot order, hides the panel, and optionally restores focus to the prior app.
    public func dismiss(restorePreviousApplication: Bool) {
        guard viewModel.isVisibleOrAnimating || panel.isVisible else { return }

        removeOpenMonitors()
        onVisibilityChanged?(false, nil)

        if restorePreviousApplication {
            restorePreviousApplicationFocus()
        }

        viewModel.collapse { [weak self] in
            guard let self else { return }
            guard !self.viewModel.cardsAreExtended else { return }
            self.panel.orderOut(nil)
            self.previousFrontmostApplication = nil
        }
    }

    // MARK: - Private Wiring

    private func bindCallbacks() {
        viewModel.onLaunchRequested = { [weak self] slot in
            self?.launchAndDismiss(slot)
        }

        viewModel.onQuitRequested = { [weak self] slot in
            self?.quitRunningApplication(slot)
        }

        viewModel.onFilesDropped = { [weak self] urls in
            self?.deliverAirDrop(urls)
        }

        viewModel.onCancelRequested = { [weak self] in
            self?.dismiss(restorePreviousApplication: true)
        }

        panel.onCancelOperation = { [weak self] in
            self?.dismiss(restorePreviousApplication: true)
        }
    }

    private func launchAndDismiss(_ slot: LaunchSlot) {
        dismiss(restorePreviousApplication: false)
        Task { @MainActor [launchExecutor] in
            try? await launchExecutor.execute(slot)
        }
    }

    private func quitRunningApplication(_ slot: LaunchSlot) {
        // Keep the ring open while the 0.8s particle dissolve plays, the card fades back in, and the dot turns off.
        Task { @MainActor [launchExecutor] in
            _ = await launchExecutor.quitRunningApplication(for: slot)
        }
    }

    private func deliverAirDrop(_ urls: [URL]) {
        let result = airDropService.sendViaAirDrop(urls)
        if case .started = result {
            dismiss(restorePreviousApplication: false)
        }
    }

    private func handlePanelKeyDown(_ event: NSEvent) -> Bool {
        guard let mode = viewModel.invocationMode else { return false }
        let modifiers = ShortcutModifiers(nsEventFlags: event.modifierFlags)
        let parsed = RingKeyboardParser.parse(
            keyCode: event.keyCode,
            modifiers: modifiers,
            characters: event.charactersIgnoringModifiers,
            isAutoRepeat: event.isARepeat,
            allowNavigationCommands: mode == .shortcutPinned
        )
        if let command = parsed.command {
            handleKeyboardCommand(command)
        }
        return parsed.shouldConsume
    }

    // MARK: - Focus Management

    private func capturePreviousFrontmostApplication() {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != NSRunningApplication.current.processIdentifier else {
            return
        }
        previousFrontmostApplication = frontmost
    }

    private func restorePreviousApplicationFocus() {
        guard let app = previousFrontmostApplication, !app.isTerminated else { return }
        if NSApp.isActive {
            NSApp.yieldActivation(to: app)
        }
        _ = app.activate()
    }

    // MARK: - Open-State Event Monitors

    private func installOpenMonitors() {
        removeOpenMonitors()

        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                let offset = OverlayPanelGeometry.ringOffsetFromScreenPoint(
                    NSEvent.mouseLocation,
                    panelFrame: self.panel.frame
                )
                self.viewModel.updatePointer(offsetFromCenter: offset)
            }
        }

        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                if !self.panel.frame.contains(NSEvent.mouseLocation) {
                    // User clicked outside the overlay onto another window; dismiss without stealing focus back.
                    self.dismiss(restorePreviousApplication: false)
                }
            }
        }

        localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            return self.handlePanelKeyDown(event) ? nil : event
        }

        localRightMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible, event.window === self.panel else { return event }
            return self.presentSlotContextMenu(for: event) ? nil : event
        }
    }

    private func removeOpenMonitors() {
        if let monitor = globalMouseMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMoveMonitor = nil
        }
        if let monitor = globalMouseDownMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseDownMonitor = nil
        }
        if let monitor = localKeyDownMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyDownMonitor = nil
        }
        if let monitor = localRightMouseDownMonitor {
            NSEvent.removeMonitor(monitor)
            localRightMouseDownMonitor = nil
        }
    }

    // MARK: - Card Right-Click Menu

    /// Shows the right-click menu for the card under the pointer.
    /// - Returns: `true` when a menu was shown (the click landed on a card).
    @discardableResult
    private func presentSlotContextMenu(for event: NSEvent) -> Bool {
        let localPoint = containerView.convert(event.locationInWindow, from: nil)
        let offset = OverlayPanelGeometry.ringOffsetFromAppKitPoint(localPoint, viewBounds: containerView.bounds)
        guard viewModel.acceptsKeyboardInput, let slot = viewModel.slot(atOffset: offset) else {
            return false
        }

        if viewModel.pinToShortcutMode() {
            // Releasing the hold modifier while the menu is open must neither launch a slot nor close the ring.
            onVisibilityChanged?(true, .shortcutPinned)
            panel.makeKey()
        }
        viewModel.highlightSlot(slot.id)

        let contextMenu = SectorCardContextMenu(
            slot: slot,
            canRemove: viewModel.slots.count > LaunchSlot.minSlotCount
        ) { [weak self] action in
            self?.performContextAction(action, on: slot)
        }
        activeContextMenu = contextMenu
        contextMenu.menu.popUp(positioning: nil, at: localPoint, in: containerView)
        return true
    }

    private func performContextAction(_ action: SlotContextAction, on slot: LaunchSlot) {
        activeContextMenu = nil
        switch action {
        case .remove:
            onSlotContextAction?(.remove, slot)
            syncFromStore()
        case .edit, .replaceTarget, .openSettings:
            dismiss(restorePreviousApplication: false)
            onSlotContextAction?(action, slot)
        }
    }

    private static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }
}
