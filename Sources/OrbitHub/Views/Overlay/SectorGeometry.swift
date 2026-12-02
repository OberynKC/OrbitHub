import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Polar Ring Layout

/// Pure polar layout of the radial ring (DESIGN.md §2.2.1).
///
/// Angles are measured clockwise from 12 o'clock in screen space (y grows downward), so slot 1 sits
/// straight above the ring center at `0°`. Offsets are expressed relative to the ring center.
///
/// Each card is a broad, nearly square slice: concentric inner and outer arcs, and straight side edges that
/// lean `±10°` from the card's own axis toward the ring center. Because the outer edge is slightly wider than
/// one step and the side edges converge more slowly than radial lines, neighbouring cards overlap a little at
/// the outer edge and more toward the inner edge, producing the stacked fan.
public struct RingLayout: Equatable, Sendable {
    /// Inner arc radius at medium size before any automatic arc scaling.
    public static let baseInnerRadius: CGFloat = 86
    /// Outer arc radius at medium size before any automatic arc scaling.
    public static let baseOuterRadius: CGFloat = 196
    /// Chord width of the card's outer edge at medium size (slightly wider than a 30° step at the outer radius).
    public static let baseOuterWidth: CGFloat = 108
    /// Lean of each side edge relative to the card axis.
    public static let sideTiltDegrees: Double = 10
    public static let baseCornerRadius: CGFloat = 11
    /// Total fan arc beyond which the ring radius and panel grow proportionally.
    public static let maximumUnscaledArcDegrees: Double = 270
    /// Scale applied to the highlighted card.
    public static let selectedScale: CGFloat = 1.1
    /// Panel margin reserved around the outer arc for diffuse shadows and outward drag travel.
    public static let baseEdgeMargin: CGFloat = 60
    public static let baseIconPointSize: CGFloat = 40
    public static let baseLetterPointSize: CGFloat = 13

    public let slotCount: Int
    public let cardScale: CGFloat
    public let stepDegrees: Double
    public let arcScale: CGFloat
    public let innerRadius: CGFloat
    public let outerRadius: CGFloat
    public let outerWidth: CGFloat
    public let cornerRadius: CGFloat
    /// Axis-aligned bounding box of an upright card (axis pointing to 12 o'clock).
    public let cardBoxSize: CGSize
    /// Distance from the ring center to the center of a card's bounding box.
    public let cardBoxCenterDistance: CGFloat

    public init(slotCount: Int, cardScale: CGFloat = 1.0) {
        let count = min(max(slotCount, LaunchSlot.minSlotCount), LaunchSlot.maxSlotCount)
        let step = Self.stepDegrees(forSlotCount: count)
        let arc = Self.arcScale(forSlotCount: count, stepDegrees: step)
        let clampedCardScale = max(0.5, cardScale)
        let total = clampedCardScale * arc
        let inner = Self.baseInnerRadius * total
        let outer = Self.baseOuterRadius * total
        let width = Self.baseOuterWidth * total
        let tilt = Angle.degrees(Self.sideTiltDegrees)
        let corner = SectorShape.clampedCornerRadius(
            Self.baseCornerRadius * total,
            innerRadius: inner,
            outerRadius: outer,
            outerWidth: width,
            sideTilt: tilt
        )

        self.slotCount = count
        self.cardScale = clampedCardScale
        self.stepDegrees = step
        self.arcScale = arc
        self.innerRadius = inner
        self.outerRadius = outer
        self.outerWidth = width
        self.cornerRadius = corner

        // Measure the upright card with the ring center at the origin (screen space, y down).
        let bounds = SectorShape.makeCGPath(
            innerRadius: inner,
            outerRadius: outer,
            outerWidth: width,
            sideTilt: tilt,
            cornerRadius: corner,
            ringCenter: .zero
        ).boundingBoxOfPath
        self.cardBoxSize = CGSize(width: bounds.width, height: bounds.height)
        self.cardBoxCenterDistance = -bounds.midY
    }

    public init(slotCount: Int, cardSize: CardSizePreset) {
        self.init(slotCount: slotCount, cardScale: cardSize.scaleFactor)
    }

    /// Step angle between neighbouring slots: `30°` for up to 6 slots, `28°` for 7–8, `26°` for 9–12.
    public static func stepDegrees(forSlotCount count: Int) -> Double {
        switch count {
        case ...6:
            return 30
        case 7...8:
            return 28
        default:
            return 26
        }
    }

    /// Proportional enlargement applied once `count × step` exceeds `270°` (11 and 12 slots).
    public static func arcScale(forSlotCount count: Int, stepDegrees: Double) -> CGFloat {
        let totalArc = Double(count) * stepDegrees
        return CGFloat(max(1.0, totalArc / maximumUnscaledArcDegrees))
    }

    // MARK: Derived Metrics

    public var totalScale: CGFloat { cardScale * arcScale }
    public var sideTilt: Angle { .degrees(Self.sideTiltDegrees) }
    public var radialDepth: CGFloat { outerRadius - innerRadius }

    /// Half of the angle subtended by the card's outer edge; above `stepDegrees / 2` the outer edges overlap.
    public var outerHalfAngleDegrees: Double {
        asin(Double(min(1, outerWidth / 2 / outerRadius))) * 180 / .pi
    }

    /// Square panel edge that fits the fully expanded ring, a highlighted card, and its shadow.
    public var panelSide: CGFloat {
        ceil(2 * (outerRadius * Self.selectedScale + Self.baseEdgeMargin * totalScale))
    }

    /// Computes `panelSide` directly from `slotCount` and `cardScale` without constructing path geometry.
    public static func panelSide(slotCount: Int, cardScale: CGFloat = 1.0) -> CGFloat {
        let count = min(max(slotCount, LaunchSlot.minSlotCount), LaunchSlot.maxSlotCount)
        let step = stepDegrees(forSlotCount: count)
        let total = max(0.5, cardScale) * arcScale(forSlotCount: count, stepDegrees: step)
        let outer = baseOuterRadius * total
        return ceil(2 * (outer * selectedScale + baseEdgeMargin * total))
    }

    /// Pointer distance beyond which hover clears for safe cancellation (DESIGN.md §2.1).
    public var outerHoverRadius: CGFloat {
        outerRadius * Self.selectedScale + 18 * totalScale
    }

    public var iconPointSize: CGFloat { (Self.baseIconPointSize * totalScale).rounded() }
    public var letterPointSize: CGFloat { Self.baseLetterPointSize * totalScale }
    public var iconCenterRadius: CGFloat { innerRadius + radialDepth * 0.60 }
    public var letterCenterRadius: CGFloat { innerRadius + radialDepth * 0.27 }
    public var indicatorCenterRadius: CGFloat { innerRadius + 8 * totalScale }
    public var indicatorDiameter: CGFloat { 4.5 * totalScale }

    public var cardShape: SectorShape {
        SectorShape(
            innerRadius: innerRadius,
            outerRadius: outerRadius,
            outerWidth: outerWidth,
            sideTilt: sideTilt,
            cornerRadius: cornerRadius
        )
    }

    /// Vertical offset from the card box center to a point on the card axis at radius `radius` (positive = toward the ring center).
    public func contentOffsetY(forRadius radius: CGFloat) -> CGFloat {
        (outerRadius - radius) - cardBoxSize.height / 2
    }

    // MARK: Slot Placement

    public func centerAngle(forSlot index: Int) -> Angle {
        .degrees(Double(index) * stepDegrees)
    }

    public func cardCenterOffset(forSlot index: Int) -> CGSize {
        Self.polarOffset(angle: centerAngle(forSlot: index), distance: cardBoxCenterDistance)
    }

    /// Converts a clockwise-from-top angle and distance into a screen-space offset from the ring center.
    public static func polarOffset(angle: Angle, distance: CGFloat) -> CGSize {
        CGSize(
            width: distance * CGFloat(sin(angle.radians)),
            height: -distance * CGFloat(cos(angle.radians))
        )
    }

    /// Clockwise-from-top angle of a screen-space offset, normalized to `[0°, 360°)`.
    public static func clockwiseAngle(of offset: CGSize) -> Angle {
        var radians = atan2(Double(offset.width), Double(-offset.height))
        if radians < 0 {
            radians += 2 * .pi
        }
        return .radians(radians)
    }

    /// Smallest absolute difference between two angles, in degrees (`0...180`).
    public static func angularDistanceDegrees(_ lhs: Angle, _ rhs: Angle) -> Double {
        let raw = abs(lhs.degrees - rhs.degrees).truncatingRemainder(dividingBy: 360)
        return raw > 180 ? 360 - raw : raw
    }

    /// Slot whose axis is angularly nearest to `offset`, within half a step; `nil` in the empty back arc.
    public func slotIndex(atOffset offset: CGSize) -> Int? {
        guard hypot(offset.width, offset.height) > 0.001 else { return nil }
        let pointerAngle = Self.clockwiseAngle(of: offset)

        var best: (index: Int, distance: Double)?
        for index in 0..<slotCount {
            let distance = Self.angularDistanceDegrees(pointerAngle, centerAngle(forSlot: index))
            if distance <= stepDegrees / 2, distance < (best?.distance ?? .infinity) {
                best = (index, distance)
            }
        }
        return best?.index
    }
}

// MARK: - Sector Card Shape

/// Card slice bounded by concentric inner/outer arcs and two straight side edges leaning `±sideTilt` from the
/// card axis, with every corner rounded by a fillet circle tangent to both the arc and the side edge.
///
/// A fillet of radius `r` has its center on the circle of radius `R ∓ r` (outer / inner arc) and on the side edge
/// moved `r` inward. With the edge written as `n · p = d` (outward unit normal `n` at angle `−tilt`), the center's
/// polar angle is `π/2 − tilt − arcsin((d − r) / (R ∓ r))`.
public struct SectorShape: Shape {
    public var innerRadius: CGFloat
    public var outerRadius: CGFloat
    public var outerWidth: CGFloat
    public var sideTilt: Angle
    public var cornerRadius: CGFloat

    public init(innerRadius: CGFloat, outerRadius: CGFloat, outerWidth: CGFloat, sideTilt: Angle, cornerRadius: CGFloat) {
        self.innerRadius = innerRadius
        self.outerRadius = outerRadius
        self.outerWidth = outerWidth
        self.sideTilt = sideTilt
        self.cornerRadius = cornerRadius
    }

    /// Draws the card upright inside `rect`, with the ring center located `outerRadius` below the rect's top edge.
    public func path(in rect: CGRect) -> Path {
        let ringCenter = CGPoint(x: rect.midX, y: rect.minY + outerRadius)
        return Path(Self.makeCGPath(
            innerRadius: innerRadius,
            outerRadius: outerRadius,
            outerWidth: outerWidth,
            sideTilt: sideTilt,
            cornerRadius: cornerRadius,
            ringCenter: ringCenter
        ))
    }

    /// Signed distance `d` from the ring center to the right side edge (`n · p = d`).
    /// The edge passes through the outer arc's chord end at height `outerRadius` and leans inward by `sideTilt`.
    public static func sideEdgeOffset(outerRadius: CGFloat, outerWidth: CGFloat, sideTilt: Angle) -> CGFloat {
        let tau = sideTilt.radians
        let xAtOrigin = outerWidth / 2 - outerRadius * CGFloat(tan(tau))
        return xAtOrigin * CGFloat(cos(tau))
    }

    /// Polar angle (math space, counterclockwise from +x) of a fillet center for the right side edge.
    static func filletCenterAngle(edgeOffset d: CGFloat, centerRadius rho: CGFloat, cornerRadius r: CGFloat, sideTilt: Angle) -> Double? {
        let ratio = Double((d - r) / rho)
        guard rho > 0, abs(ratio) <= 1 else { return nil }
        return .pi / 2 - sideTilt.radians - asin(ratio)
    }

    /// Largest corner radius (up to `requested`) whose fillets fit inside the card without crossing its axis.
    public static func clampedCornerRadius(
        _ requested: CGFloat,
        innerRadius: CGFloat,
        outerRadius: CGFloat,
        outerWidth: CGFloat,
        sideTilt: Angle
    ) -> CGFloat {
        let d = sideEdgeOffset(outerRadius: outerRadius, outerWidth: outerWidth, sideTilt: sideTilt)
        guard outerRadius > innerRadius, innerRadius > 0, outerWidth > 0, d < innerRadius else { return 0 }

        var r = max(0, min(requested, (outerRadius - innerRadius) * 0.4))
        // Shrink until every fillet center stays on its own side of the axis (angle below 90°).
        while r > 0.5 {
            if let outer = filletCenterAngle(edgeOffset: d, centerRadius: outerRadius - r, cornerRadius: r, sideTilt: sideTilt),
               let inner = filletCenterAngle(edgeOffset: d, centerRadius: innerRadius + r, cornerRadius: r, sideTilt: sideTilt),
               outer < .pi / 2 - 0.02, inner < .pi / 2 - 0.02 {
                return r
            }
            r *= 0.8
        }
        return 0
    }

    /// Builds the card in y-up math coordinates around the origin, then flips it into y-down screen space at `ringCenter`.
    public static func makeCGPath(
        innerRadius ri: CGFloat,
        outerRadius ro: CGFloat,
        outerWidth: CGFloat,
        sideTilt: Angle,
        cornerRadius: CGFloat,
        ringCenter: CGPoint
    ) -> CGPath {
        let tau = sideTilt.radians
        let d = sideEdgeOffset(outerRadius: ro, outerWidth: outerWidth, sideTilt: sideTilt)
        let r = clampedCornerRadius(cornerRadius, innerRadius: ri, outerRadius: ro, outerWidth: outerWidth, sideTilt: sideTilt)

        // Outward unit normals of the right and left side edges.
        let rightNormal = CGPoint(x: CGFloat(cos(tau)), y: CGFloat(-sin(tau)))
        let leftNormal = CGPoint(x: -rightNormal.x, y: rightNormal.y)
        let rightNormalAngle = -tau
        let leftNormalAngle = Double.pi + tau

        func polar(_ radius: CGFloat, _ angle: Double) -> CGPoint {
            CGPoint(x: radius * CGFloat(cos(angle)), y: radius * CGFloat(sin(angle)))
        }
        func mirror(_ angle: Double) -> Double { .pi - angle }
        func offset(_ point: CGPoint, by normal: CGPoint, _ distance: CGFloat) -> CGPoint {
            CGPoint(x: point.x + normal.x * distance, y: point.y + normal.y * distance)
        }

        let path = CGMutablePath()
        if r <= 0.01 {
            // Sharp corners: intersections of each side edge (n · p = d) with the two arcs.
            let outerRight = rightNormalAngle + acos(Double(d / ro))
            let innerRight = rightNormalAngle + acos(Double(d / ri))
            path.move(to: polar(ri, innerRight))
            path.addLine(to: polar(ro, outerRight))
            path.addArc(center: .zero, radius: ro, startAngle: outerRight, endAngle: mirror(outerRight), clockwise: false)
            path.addLine(to: polar(ri, mirror(innerRight)))
            path.addArc(center: .zero, radius: ri, startAngle: mirror(innerRight), endAngle: innerRight, clockwise: true)
            path.closeSubpath()
        } else {
            let outerAngle = filletCenterAngle(edgeOffset: d, centerRadius: ro - r, cornerRadius: r, sideTilt: sideTilt) ?? .pi / 2
            let innerAngle = filletCenterAngle(edgeOffset: d, centerRadius: ri + r, cornerRadius: r, sideTilt: sideTilt) ?? .pi / 2
            let outerRightCenter = polar(ro - r, outerAngle)
            let innerRightCenter = polar(ri + r, innerAngle)
            let outerLeftCenter = polar(ro - r, mirror(outerAngle))
            let innerLeftCenter = polar(ri + r, mirror(innerAngle))

            // Right side edge, travelling outward between its two tangent points.
            path.move(to: offset(innerRightCenter, by: rightNormal, r))
            path.addLine(to: offset(outerRightCenter, by: rightNormal, r))
            // Outer-right fillet → outer arc → outer-left fillet (counterclockwise in math space).
            path.addArc(center: outerRightCenter, radius: r, startAngle: rightNormalAngle, endAngle: outerAngle, clockwise: false)
            path.addArc(center: .zero, radius: ro, startAngle: outerAngle, endAngle: mirror(outerAngle), clockwise: false)
            path.addArc(center: outerLeftCenter, radius: r, startAngle: mirror(outerAngle), endAngle: leftNormalAngle, clockwise: false)
            // Left side edge, travelling inward.
            path.addLine(to: offset(innerLeftCenter, by: leftNormal, r))
            // Inner-left fillet → inner arc (clockwise) → inner-right fillet.
            path.addArc(center: innerLeftCenter, radius: r, startAngle: leftNormalAngle, endAngle: mirror(innerAngle) + .pi, clockwise: false)
            path.addArc(center: .zero, radius: ri, startAngle: mirror(innerAngle), endAngle: innerAngle, clockwise: true)
            path.addArc(center: innerRightCenter, radius: r, startAngle: innerAngle + .pi, endAngle: rightNormalAngle + 2 * .pi, clockwise: false)
            path.closeSubpath()
        }

        var flipToScreen = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: ringCenter.x, ty: ringCenter.y)
        return path.copy(using: &flipToScreen) ?? path
    }
}

// MARK: - Radial Edge Damping

/// Splits a card drag into tangential and radial components relative to the card axis (DESIGN.md §2.4).
///
/// Tangential travel is free. Outward radial travel is linearly damped and capped so the card cannot leave the
/// ring edge. Inward travel is free for running applications (they may be thrown into the center vortex) and is
/// damped like outward travel for every other card, signalling that the center does not accept it.
public enum RadialDragDamping {
    public static let dampingFactor: CGFloat = 0.32
    public static let baseMaximumDampedTravel: CGFloat = 28

    public static func apply(
        translation: CGSize,
        axisAngle: Angle,
        allowsInwardTravel: Bool,
        maximumInwardTravel: CGFloat,
        maximumDampedTravel: CGFloat,
        dampingFactor: CGFloat = dampingFactor
    ) -> CGSize {
        let ux = CGFloat(sin(axisAngle.radians))
        let uy = CGFloat(-cos(axisAngle.radians))
        let radial = translation.width * ux + translation.height * uy
        let tangentialX = translation.width - radial * ux
        let tangentialY = translation.height - radial * uy

        let dampedRadial: CGFloat
        if radial >= 0 {
            dampedRadial = min(radial * dampingFactor, maximumDampedTravel)
        } else if allowsInwardTravel {
            dampedRadial = max(radial, -maximumInwardTravel)
        } else {
            dampedRadial = max(radial * dampingFactor, -maximumDampedTravel)
        }

        return CGSize(width: tangentialX + dampedRadial * ux, height: tangentialY + dampedRadial * uy)
    }

    /// Applies damping for the card at `slotIndex`; inward travel stops once the card centroid reaches the ring center.
    public static func apply(
        translation: CGSize,
        slotIndex: Int,
        layout: RingLayout,
        allowsInwardTravel: Bool
    ) -> CGSize {
        apply(
            translation: translation,
            axisAngle: layout.centerAngle(forSlot: slotIndex),
            allowsInwardTravel: allowsInwardTravel,
            maximumInwardTravel: layout.cardBoxCenterDistance,
            maximumDampedTravel: baseMaximumDampedTravel * layout.totalScale
        )
    }
}
