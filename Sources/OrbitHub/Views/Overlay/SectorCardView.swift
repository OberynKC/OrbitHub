import AppKit
import SwiftUI

// MARK: - Material Palette

extension SurfaceMaterial {
    /// Foreground color for shortcut letters and captions drawn on top of this material.
    var cardForeground: Color {
        switch effectiveMaterial {
        case .pureLight:
            return Color(white: 0.16)
        case .deepCharcoal:
            return Color(white: 0.94)
        case .translucentGlass, .liquidGlass:
            return .primary
        }
    }

    /// Color of the Dock-style running indicator dot.
    var runningIndicatorColor: Color {
        switch effectiveMaterial {
        case .pureLight:
            return Color(white: 0.28)
        case .deepCharcoal:
            return .white
        case .translucentGlass, .liquidGlass:
            return .primary
        }
    }
}

// MARK: - Surface Background

/// Renders one of the four surface materials (DESIGN.md §2.2.3) inside an arbitrary shape.
/// Shared by sector cards and the center caption capsule so both always match.
struct RingSurfaceBackground<S: Shape>: View {
    let shape: S
    let material: SurfaceMaterial
    let isHighlighted: Bool
    /// Sector cards set this to `false`: their Liquid Glass is drawn by a separate pre-placed layer
    /// (see `LiquidGlassCardSurface`), so only the rim is drawn here.
    var rendersLiquidGlass: Bool = true

    var body: some View {
        switch material.effectiveMaterial {
        case .translucentGlass:
            translucentGlass
        case .liquidGlass:
            liquidGlass
        case .pureLight:
            pureLight
        case .deepCharcoal:
            deepCharcoal
        }
    }

    /// System frosted material with a soft top sheen and a fine highlight rim.
    private var translucentGlass: some View {
        shape.fill(.ultraThinMaterial)
            .overlay(
                shape.fill(LinearGradient(
                    colors: [.white.opacity(0.16), .white.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                ))
            )
            .overlay(
                shape.stroke(
                    LinearGradient(
                        colors: [
                            .white.opacity(isHighlighted ? 0.95 : 0.55),
                            .white.opacity(isHighlighted ? 0.50 : 0.10)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: isHighlighted ? 2 : 0.8
                )
            )
    }

    /// Native macOS 26 Liquid Glass; earlier systems fall back to the translucent glass rendering.
    @ViewBuilder
    private var liquidGlass: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let rim = shape.stroke(.white.opacity(isHighlighted ? 0.85 : 0.22), lineWidth: isHighlighted ? 2 : 0.6)
            if rendersLiquidGlass {
                Color.clear.glassEffect(Glass.regular, in: shape).overlay(rim)
            } else {
                rim
            }
        } else {
            translucentGlass
        }
        #else
        translucentGlass
        #endif
    }

    private var pureLight: some View {
        shape.fill(Color.white)
            .overlay(
                shape.stroke(
                    isHighlighted ? Color.accentColor : Color(white: 0.80),
                    lineWidth: isHighlighted ? 2 : 1
                )
            )
    }

    /// `white: 0.22` charcoal; the highlighted state adds a soft white outer glow (`radius: 10`).
    private var deepCharcoal: some View {
        shape.fill(Color(white: 0.22))
            .overlay(
                shape.stroke(.white.opacity(isHighlighted ? 0.55 : 0.10), lineWidth: isHighlighted ? 1.6 : 0.8)
            )
            .shadow(color: .white.opacity(isHighlighted ? 0.42 : 0), radius: 10)
    }
}

// MARK: - Dual-Stage Shadow

/// Tight contact shadow plus wide diffuse shadow, masked so nothing darkens the inside of translucent cards.
///
/// Offsets are in the upright card's local frame, so after the card is rotated onto the ring the shadow always
/// falls clockwise and toward the center, onto the neighbouring card tucked underneath. That cast shadow is what
/// makes the overlapping fan read as a physical stack.
struct DualStageShadow<S: Shape>: View {
    let shape: S
    let isElevated: Bool
    let scale: CGFloat

    var body: some View {
        ZStack {
            shape.fill(Color.black)
                .shadow(
                    color: .black.opacity(isElevated ? 0.26 : 0.22),
                    radius: (isElevated ? 4 : 3) * scale,
                    x: (isElevated ? 2.5 : 2) * scale,
                    y: (isElevated ? 3 : 1.5) * scale
                )
            shape.fill(Color.black)
                .shadow(
                    color: .black.opacity(isElevated ? 0.30 : 0.16),
                    radius: (isElevated ? 22 : 12) * scale,
                    x: (isElevated ? 5 : 4) * scale,
                    y: (isElevated ? 12 : 6) * scale
                )
        }
        .mask {
            ZStack {
                Rectangle().padding(-90 * scale)
                shape.fill(Color.black).blendMode(.destinationOut)
            }
            .compositingGroup()
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Sector Card

/// A single upright sector card: material surface, dual-stage shadow, icon, shortcut letter, and running dot.
/// Rotation, arc travel, and drag offsets are applied by the ring container.
struct SectorCardView: View {
    let slot: LaunchSlot
    let layout: RingLayout
    let material: SurfaceMaterial
    let isSelected: Bool
    let showsRunningIndicator: Bool
    /// Counter-rotation applied to the icon and letter when "keep upright" is enabled.
    let contentRotation: Angle

    var body: some View {
        let shape = layout.cardShape
        let box = layout.cardBoxSize
        let iconSize = layout.iconPointSize

        ZStack {
            // Background layers are pinned to the card box: without an explicit size the ZStack shrinks to the
            // icon and letter, and the shadow and rim would be drawn inside a much smaller rectangle.
            DualStageShadow(shape: shape, isElevated: isSelected, scale: layout.totalScale)
                .frame(width: box.width, height: box.height)

            RingSurfaceBackground(shape: shape, material: material, isHighlighted: isSelected, rendersLiquidGlass: false)
                .frame(width: box.width, height: box.height)

            let icon = IconResolver.shared.icon(for: slot, pointSize: iconSize)
            Image(nsImage: icon)
                .renderingMode(icon.isTemplate ? .template : .original)
                .resizable()
                .interpolation(.high)
                .foregroundStyle(material.cardForeground)
                .frame(width: iconSize, height: iconSize)
                .rotationEffect(contentRotation)
                .offset(y: layout.contentOffsetY(forRadius: layout.iconCenterRadius))

            Text(slot.effectiveShortcutLetter)
                .font(.system(size: layout.letterPointSize, weight: .semibold, design: .rounded))
                .foregroundStyle(material.cardForeground.opacity(0.88))
                .rotationEffect(contentRotation)
                .offset(y: layout.contentOffsetY(forRadius: layout.letterCenterRadius))

            if showsRunningIndicator {
                let dotColor = material.runningIndicatorColor
                Circle()
                    .fill(dotColor.opacity(0.9))
                    .frame(width: layout.indicatorDiameter, height: layout.indicatorDiameter)
                    .shadow(color: dotColor.opacity(0.75), radius: 2.5 * layout.totalScale)
                    .offset(y: layout.contentOffsetY(forRadius: layout.indicatorCenterRadius))
                    .transition(.opacity)
            }
        }
        .frame(width: box.width, height: box.height)
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(slot.displayName)
    }
}

// MARK: - Critical Zone Shake

/// High-frequency micro-shake shown while a running app card hovers inside the quit vortex.
struct CriticalShake: ViewModifier {
    let isActive: Bool
    let amplitude: CGFloat

    func body(content: Content) -> some View {
        if isActive {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                content.offset(
                    x: amplitude * CGFloat(sin(t * 2 * .pi * 18)),
                    y: amplitude * 0.5 * CGFloat(cos(t * 2 * .pi * 23))
                )
            }
        } else {
            content
        }
    }
}

// MARK: - Right-Click Menu

/// Actions offered when right-clicking a sector card in the live ring (`DESIGN.md` §2.5).
public enum SlotContextAction: String, CaseIterable, Sendable {
    case edit
    case replaceTarget
    case remove
    case openSettings

    public var localizedTitle: String {
        switch self {
        case .edit:
            return L10n.tr("ring.menu.edit")
        case .replaceTarget:
            return L10n.tr("ring.menu.replace_target")
        case .remove:
            return L10n.tr("ring.menu.remove")
        case .openSettings:
            return L10n.tr("ring.menu.open_settings")
        }
    }
}

/// Right-click menu for one sector card. The ring controller pops it up and keeps this object alive while the
/// menu is open, because `NSMenuItem` holds its target weakly.
@MainActor
final class SectorCardContextMenu: NSObject {
    let menu: NSMenu
    private let handler: (SlotContextAction) -> Void

    init(slot: LaunchSlot, canRemove: Bool, handler: @escaping (SlotContextAction) -> Void) {
        self.menu = NSMenu(title: slot.displayName)
        self.handler = handler
        super.init()

        menu.autoenablesItems = false

        let header = NSMenuItem(title: slot.displayName, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        for action in SlotContextAction.allCases {
            if action == .openSettings {
                menu.addItem(.separator())
            }
            let item = NSMenuItem(title: action.localizedTitle, action: #selector(performAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.isEnabled = action != .remove || canRemove
            menu.addItem(item)
        }
    }

    @objc private func performAction(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let action = SlotContextAction(rawValue: rawValue) else {
            return
        }
        handler(action)
    }
}
