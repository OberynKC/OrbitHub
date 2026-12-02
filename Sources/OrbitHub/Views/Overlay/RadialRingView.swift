import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Radial Ring View

/// The radial ring: sector cards travelling along the arc, center effects, and the center caption capsule.
/// The view fills a square of `layout.panelSide` points with the ring center in the middle.
struct RadialRingView: View {
    static let coordinateSpaceName = "OrbitHub.RadialRing"

    let viewModel: RadialRingViewModel
    /// Enabled in standalone SwiftUI hosts; disabled in `OverlayPanelController` where AppKit's `.activeAlways`
    /// tracking area and global mouse monitor own pointer hover.
    var enablesSwiftUIHover: Bool = true
    /// Enabled in standalone SwiftUI hosts (such as the preview window); disabled in `OverlayPanelController`
    /// where the AppKit `NSDraggingDestination` container owns external file drops.
    var enablesSwiftUIFileDrop: Bool = true

    var body: some View {
        let localization = AppLocalization.shared
        let _ = localization.revision
        let layout = viewModel.layout
        let side = layout.panelSide
        let center = CGPoint(x: side / 2, y: side / 2)

        ZStack {
            // Blank-area safe cancel: clicking the center blank zone, empty back arc, or outer margin dismisses the ring.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.cancelFromBlankArea()
                }

            CenterEffectsView(
                hubState: viewModel.interaction.centerHubState,
                dissolve: viewModel.dissolveEffect
            )

            ForEach(Array(viewModel.slots.enumerated()), id: \.element.id) { index, slot in
                card(index: index, slot: slot, layout: layout)
            }

            if let caption = viewModel.centerCaption {
                CenterCaptionCapsule(
                    text: caption,
                    material: viewModel.preferences.surfaceMaterial,
                    maxWidth: layout.innerRadius * 1.6
                )
                // Placed by layout rather than `.offset`: Liquid Glass surfaces must not ride on render transforms.
                .position(x: center.x, y: center.y + captionOffsetY)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                .zIndex(3000)
                .allowsHitTesting(false)
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .coordinateSpace(.named(Self.coordinateSpaceName))
        .allowsHitTesting(viewModel.acceptsPointerInput)
        .modifier(ConditionalContinuousHoverModifier(
            isEnabled: enablesSwiftUIHover,
            viewModel: viewModel,
            center: center
        ))
        .modifier(ConditionalFileDropModifier(
            isEnabled: enablesSwiftUIFileDrop,
            viewModel: viewModel,
            center: center
        ))
        .animation(viewModel.timing.selectionAnimation, value: viewModel.interaction.hoveredSlotID)
        .animation(viewModel.timing.selectionAnimation, value: viewModel.centerCaption)
        .environment(\.locale, localization.resolved.locale)
    }

    /// The AirDrop core disc occupies the center, so its caption sits just below it.
    private var captionOffsetY: CGFloat {
        if case .externalFileAirDrop = viewModel.interaction.centerHubState {
            return 42
        }
        return 0
    }

    @ViewBuilder
    private func card(index: Int, slot: LaunchSlot, layout: RingLayout) -> some View {
        let isDragged = viewModel.interaction.activeCardDrag?.slotID == slot.id
        let isSelected = viewModel.interaction.hoveredSlotID == slot.id
        let isHidden = viewModel.hiddenSlotID == slot.id
        let progress: Double = viewModel.cardsAreExtended ? 1 : 0
        let cardAnimation = viewModel.cardAnimation(forIndex: index)
        let dragOffset = viewModel.dragOffset(for: slot.id)

        ZStack {
            if viewModel.preferences.surfaceMaterial.effectiveMaterial == .liquidGlass {
                LiquidGlassCardSurface(
                    shape: PlacedCardShape(
                        progress: progress,
                        selectionScale: isSelected ? RingLayout.selectedScale : 1,
                        dragOffset: dragOffset,
                        index: index,
                        layout: layout,
                        isHidden: isHidden
                    )
                )
                .animation(cardAnimation, value: viewModel.cardsAreExtended)
            }

            ArcTravelCard(
                progress: progress,
                index: index,
                slot: slot,
                layout: layout,
                material: viewModel.preferences.surfaceMaterial,
                isSelected: isSelected,
                showsRunningIndicator: viewModel.showsRunningIndicator(for: slot),
                keepsContentUpright: viewModel.preferences.keepIconsAndLettersUpright,
                isShaking: viewModel.isShaking(slot.id)
            )
            .animation(cardAnimation, value: viewModel.cardsAreExtended)
            .offset(dragOffset)
            .opacity(isHidden ? 0 : 1)
            .onTapGesture {
                viewModel.activate(slotID: slot.id)
            }
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.coordinateSpaceName))
                    .onChanged { value in
                        viewModel.updateCardDrag(slotID: slot.id, translation: value.translation)
                    }
                    .onEnded { _ in
                        viewModel.endCardDrag(slotID: slot.id)
                    }
            )
        }
        // Earlier slots overlap later ones; the highlighted and dragged cards rise to the top.
        .zIndex(isDragged ? 2000 : (isSelected ? 1000 : Double(viewModel.slots.count - index)))
    }
}

// MARK: - Card Pose

/// Where a card sits for a given expansion `progress` (`0` stacked at 12 o'clock, `1` at its slot).
/// Shared by the SwiftUI-transformed card content and the pre-placed Liquid Glass outline so both always agree.
struct CardPose {
    let angle: Angle
    let distance: CGFloat
    /// Travel scale only; the selection scale is applied separately so it can animate on its own.
    let travelScale: CGFloat
    let opacity: Double

    init(progress: Double, index: Int, layout: RingLayout) {
        angle = Angle(degrees: layout.centerAngle(forSlot: index).degrees * progress)
        distance = layout.cardBoxCenterDistance * CGFloat(0.82 + 0.18 * progress)
        travelScale = CGFloat(0.88 + 0.12 * progress)
        opacity = min(1, max(0, progress / RingAnimationTiming.fadeInFraction))
    }
}

// MARK: - Arc Travel

/// Places a card along the arc for a given expansion `progress`.
/// `progress` is the animatable value, so springs interpolate along the arc rather than in a straight line,
/// and slight spring overshoot carries the card a little past its slot before it settles.
struct ArcTravelCard: View, Animatable {
    var progress: Double
    let index: Int
    let slot: LaunchSlot
    let layout: RingLayout
    let material: SurfaceMaterial
    let isSelected: Bool
    let showsRunningIndicator: Bool
    let keepsContentUpright: Bool
    let isShaking: Bool

    /// `Animatable` is not main-actor isolated; the getter and setter touch only the `Double` progress value.
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let pose = CardPose(progress: progress, index: index, layout: layout)

        SectorCardView(
            slot: slot,
            layout: layout,
            material: material,
            isSelected: isSelected,
            showsRunningIndicator: showsRunningIndicator,
            contentRotation: keepsContentUpright ? -pose.angle : .zero
        )
        .scaleEffect((isSelected ? RingLayout.selectedScale : 1) * pose.travelScale)
        .modifier(CriticalShake(isActive: isShaking, amplitude: 1.6 * layout.totalScale))
        .rotationEffect(pose.angle)
        .offset(RingLayout.polarOffset(angle: pose.angle, distance: pose.distance))
        .opacity(pose.opacity)
    }
}

// MARK: - Liquid Glass Placement

/// Card outline drawn directly at its final position, angle, and scale inside the full ring panel.
///
/// System Liquid Glass is composited outside SwiftUI's render transforms, so a glass surface that is rotated or
/// offset with `rotationEffect` / `offset` drifts away from its card. Building the transform into the path keeps the
/// glass view itself untransformed and pinned exactly under the card content.
struct PlacedCardShape: Shape {
    var progress: Double
    var selectionScale: CGFloat
    var dragOffset: CGSize
    let index: Int
    let layout: RingLayout
    let isHidden: Bool

    var animatableData: AnimatablePair<Double, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { AnimatablePair(progress, AnimatablePair(selectionScale, AnimatablePair(dragOffset.width, dragOffset.height))) }
        set {
            progress = newValue.first
            selectionScale = newValue.second.first
            dragOffset = CGSize(width: newValue.second.second.first, height: newValue.second.second.second)
        }
    }

    func path(in rect: CGRect) -> Path {
        let pose = CardPose(progress: progress, index: index, layout: layout)
        // Fully transparent cards contribute no glass, matching the content's fade-in.
        guard !isHidden, pose.opacity > 0.001 else { return Path() }

        let box = layout.cardBoxSize
        let upright = layout.cardShape.path(in: CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height))
        let polar = RingLayout.polarOffset(angle: pose.angle, distance: pose.distance)
        let scale = selectionScale * pose.travelScale
        let transform = CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(rotationAngle: CGFloat(pose.angle.radians)))
            .concatenating(CGAffineTransform(
                translationX: rect.midX + polar.width + dragOffset.width,
                y: rect.midY + polar.height + dragOffset.height
            ))
        return upright.applying(transform)
    }
}

/// Untransformed, panel-sized Liquid Glass layer clipped to one pre-placed card outline.
struct LiquidGlassCardSurface: View {
    let shape: PlacedCardShape

    var body: some View {
        Group {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(Glass.regular, in: shape)
            }
            #endif
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Center Caption

/// Floating capsule in the ring center showing the highlighted slot's full name or a context hint.
struct CenterCaptionCapsule: View {
    let text: String
    let material: SurfaceMaterial
    let maxWidth: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            // Swap names instantly; cross-fading two different names makes them overlap mid-animation.
            .animation(nil, value: text)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(material.cardForeground)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RingSurfaceBackground(shape: Capsule(), material: material, isHighlighted: false))
            .frame(maxWidth: maxWidth)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Hover & External File Drop

private struct ConditionalContinuousHoverModifier: ViewModifier {
    let isEnabled: Bool
    let viewModel: RadialRingViewModel
    let center: CGPoint

    func body(content: Content) -> some View {
        if isEnabled {
            content.onContinuousHover(coordinateSpace: .named(RadialRingView.coordinateSpaceName)) { phase in
                switch phase {
                case .active(let location):
                    viewModel.updatePointer(
                        offsetFromCenter: CGSize(width: location.x - center.x, height: location.y - center.y)
                    )
                case .ended:
                    viewModel.pointerExited()
                }
            }
        } else {
            content
        }
    }
}

private struct ConditionalFileDropModifier: ViewModifier {
    let isEnabled: Bool
    let viewModel: RadialRingViewModel
    let center: CGPoint

    func body(content: Content) -> some View {
        if isEnabled {
            content.onDrop(of: [.fileURL], delegate: RingFileDropDelegate(viewModel: viewModel, center: center))
        } else {
            content
        }
    }
}

/// Tracks Finder file drags over the ring and forwards drops inside the `< 80pt` AirDrop zone.
struct RingFileDropDelegate: DropDelegate {
    let viewModel: RadialRingViewModel
    let center: CGPoint

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        viewModel.updateExternalFileDrag(offsetFromCenter: offset(of: info))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let offset = offset(of: info)
        viewModel.updateExternalFileDrag(offsetFromCenter: offset)
        return DropProposal(operation: viewModel.isInsideAirDropZone(offsetFromCenter: offset) ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        viewModel.endExternalFileDrag()
    }

    func performDrop(info: DropInfo) -> Bool {
        let isInside = viewModel.isInsideAirDropZone(offsetFromCenter: offset(of: info))
        viewModel.endExternalFileDrag()
        guard isInside else { return false }

        let providers = info.itemProviders(for: [.fileURL])
        let model = viewModel
        Task { @MainActor in
            let urls = await FileURLProviderLoader.loadFileURLs(from: providers)
            model.deliverDroppedFiles(urls)
        }
        return true
    }

    private func offset(of info: DropInfo) -> CGSize {
        CGSize(width: info.location.x - center.x, height: info.location.y - center.y)
    }
}
