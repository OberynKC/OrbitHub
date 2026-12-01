import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Effect Models

/// A running-app card dissolving into the center after being released inside the vortex.
public struct DissolveEffect: Equatable, Sendable {
    public let slotID: UUID
    /// Card centroid at release, relative to the ring center.
    public let origin: CGSize
    public let startDate: Date
    public let duration: TimeInterval
    /// Radius of the disc around `origin` from which particles are emitted (roughly the card footprint).
    public let spread: CGFloat

    public init(slotID: UUID, origin: CGSize, startDate: Date, duration: TimeInterval, spread: CGFloat) {
        self.slotID = slotID
        self.origin = origin
        self.startDate = startDate
        self.duration = duration
        self.spread = spread
    }

    public func progress(at date: Date) -> Double {
        guard duration > 0 else { return 1 }
        return min(1, max(0, date.timeIntervalSince(startDate) / duration))
    }
}

/// Integrates the vortex's animation clock so spin and inward flow speed up smoothly when the dragged card
/// enters the critical zone, without the positional jumps a plain `time × speed` product would cause.
public struct VortexClock: Equatable, Sendable {
    public static let rampDuration: TimeInterval = 0.25
    /// Extra clock speed at full intensity (`1 + gain` times faster than idle).
    public static let intensityTimeGain: Double = 0.9

    private var anchorTime: TimeInterval
    private var anchorEffectiveTime: Double
    private var fromIntensity: Double
    private var toIntensity: Double

    public init(startTime: TimeInterval = 0, intensity: Double = 0) {
        anchorTime = startTime
        anchorEffectiveTime = 0
        fromIntensity = intensity
        toIntensity = intensity
    }

    /// Intensity in `0...1`, ramping linearly over `rampDuration` after each retarget.
    public func intensity(at time: TimeInterval) -> Double {
        let fraction = min(1, max(0, time - anchorTime) / Self.rampDuration)
        return fromIntensity + (toIntensity - fromIntensity) * fraction
    }

    /// Accumulated animation time: `∫ (1 + gain · intensity) dt`.
    public func effectiveTime(at time: TimeInterval) -> Double {
        let dt = max(0, time - anchorTime)
        let ramp = Self.rampDuration
        let delta = toIntensity - fromIntensity
        let intensityIntegral: Double
        if dt <= ramp {
            intensityIntegral = fromIntensity * dt + delta * dt * dt / (2 * ramp)
        } else {
            intensityIntegral = fromIntensity * ramp + delta * ramp / 2 + toIntensity * (dt - ramp)
        }
        return anchorEffectiveTime + dt + Self.intensityTimeGain * intensityIntegral
    }

    public mutating func retarget(to target: Double, at time: TimeInterval) {
        let effective = effectiveTime(at: time)
        let current = intensity(at: time)
        anchorTime = time
        anchorEffectiveTime = effective
        fromIntensity = current
        toIntensity = min(1, max(0, target))
    }
}

// MARK: - Procedural Particle Math

/// Stateless, deterministic particle fields: every frame is a pure function of time/progress,
/// so `Canvas` needs no per-particle storage.
public enum CenterEffectsMath {
    public struct Particle: Equatable, Sendable {
        /// Position relative to the ring center.
        public var offset: CGPoint
        public var radius: CGFloat
        public var opacity: Double
        /// Palette position in `0...1`.
        public var tint: Double
    }

    public struct PulseRing: Equatable, Sendable {
        public var radius: CGFloat
        public var opacity: Double
    }

    /// SplitMix64-based hash mapped to `[0, 1)`.
    public static func unitRandom(_ index: Int, salt: UInt64) -> Double {
        var z = UInt64(truncatingIfNeeded: index) &* 0x9E37_79B9_7F4A_7C15 &+ salt &* 0xD1B5_4A32_D192_ED03
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(UInt64(1) << 53)
    }

    /// Particles spiralling clockwise into the center. `time` is the vortex's effective time.
    public static func vortexParticles(
        time: Double,
        outerRadius: CGFloat,
        intensity: Double,
        count: Int = 96
    ) -> [Particle] {
        let innerRadius: CGFloat = 3
        return (0..<count).map { index in
            let baseAngle = unitRandom(index, salt: 1) * 2 * .pi
            let phase = unitRandom(index, salt: 2)
            let cyclesPerSecond = 0.32 + unitRandom(index, salt: 3) * 0.42
            let life = (time * cyclesPerSecond + phase).truncatingRemainder(dividingBy: 1)
            let radiusFraction = pow(1 - life, 1.35)
            let radius = innerRadius + (outerRadius - innerRadius) * CGFloat(radiusFraction)
            // Twist grows toward the center to form trailing spiral arms.
            let angle = baseAngle + time * 1.4 + (1 - radiusFraction) * 2.6 * .pi
            return Particle(
                offset: CGPoint(x: radius * CGFloat(cos(angle)), y: radius * CGFloat(sin(angle))),
                radius: CGFloat(0.8 + unitRandom(index, salt: 4) * 1.6) * CGFloat(0.55 + 0.6 * radiusFraction),
                opacity: sin(.pi * life) * (0.55 + 0.4 * intensity),
                tint: unitRandom(index, salt: 5)
            )
        }
    }

    /// Golden-orange particles converging from the released card toward the center over `progress` `0 → 1`.
    public static func dissolveParticles(
        progress: Double,
        origin: CGSize,
        spread: CGFloat,
        count: Int = 72
    ) -> [Particle] {
        let p = min(1, max(0, progress))
        return (0..<count).map { index in
            let delay = unitRandom(index, salt: 11) * 0.28
            let local = min(1, max(0, (p - delay) / (1 - delay)))
            let eased = local * local * (3 - 2 * local)

            let jitterAngle = unitRandom(index, salt: 12) * 2 * .pi
            let jitterRadius = CGFloat(sqrt(unitRandom(index, salt: 13))) * spread
            let start = CGPoint(
                x: origin.width + jitterRadius * CGFloat(cos(jitterAngle)),
                y: origin.height + jitterRadius * CGFloat(sin(jitterAngle))
            )
            let endAngle = unitRandom(index, salt: 14) * 2 * .pi
            let endRadius = CGFloat(unitRandom(index, salt: 15)) * 4
            let end = CGPoint(x: endRadius * CGFloat(cos(endAngle)), y: endRadius * CGFloat(sin(endAngle)))

            let linear = CGPoint(
                x: start.x + (end.x - start.x) * CGFloat(eased),
                y: start.y + (end.y - start.y) * CGFloat(eased)
            )
            // Clockwise swirl around the center that peaks mid-flight.
            let swirl = (0.9 + unitRandom(index, salt: 16) * 0.8) * eased * (1 - eased * 0.3)
            let cosS = CGFloat(cos(swirl))
            let sinS = CGFloat(sin(swirl))
            let rotated = CGPoint(x: linear.x * cosS - linear.y * sinS, y: linear.x * sinS + linear.y * cosS)

            let opacity = local <= 0 ? 0 : min(1, local * 6) * (1 - pow(local, 3))
            return Particle(
                offset: rotated,
                radius: CGFloat(1.2 + unitRandom(index, salt: 17) * 2.2) * CGFloat(1 - 0.7 * eased),
                opacity: opacity,
                tint: unitRandom(index, salt: 18)
            )
        }
    }

    public static func airDropPulsePeriod(isInsideDropZone: Bool) -> TimeInterval {
        isInsideDropZone ? 1.1 : 1.8
    }

    /// Three staggered rings expanding outward to `maxRadius` and fading as they grow.
    public static func airDropRings(time: TimeInterval, isInsideDropZone: Bool, maxRadius: CGFloat) -> [PulseRing] {
        let period = airDropPulsePeriod(isInsideDropZone: isInsideDropZone)
        let peakOpacity = isInsideDropZone ? 0.75 : 0.4
        return (0..<3).map { ring in
            var fraction = (time / period + Double(ring) / 3).truncatingRemainder(dividingBy: 1)
            if fraction < 0 { fraction += 1 }
            return PulseRing(
                radius: maxRadius * CGFloat(0.28 + 0.72 * fraction),
                opacity: (1 - fraction) * peakOpacity
            )
        }
    }

    /// Breathing scale of the AirDrop core disc.
    public static func breathingScale(time: TimeInterval, isInsideDropZone: Bool) -> CGFloat {
        let period = airDropPulsePeriod(isInsideDropZone: isInsideDropZone)
        let amplitude = isInsideDropZone ? 0.08 : 0.04
        return CGFloat(1 + amplitude * sin(2 * .pi * time / period))
    }
}

// MARK: - Palette

private enum EffectPalette {
    struct RGB {
        var r: Double
        var g: Double
        var b: Double

        func mixed(with other: RGB, _ t: Double) -> RGB {
            RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
        }

        var color: Color { Color(red: r, green: g, blue: b) }
    }

    static let coolLavender = RGB(r: 0.64, g: 0.68, b: 1.0)
    static let coolIce = RGB(r: 0.86, g: 0.92, b: 1.0)
    static let warmAmber = RGB(r: 1.0, g: 0.62, b: 0.22)
    static let warmGold = RGB(r: 1.0, g: 0.80, b: 0.38)
    static let dissolveGold = RGB(r: 1.0, g: 0.80, b: 0.32)
    static let dissolveOrange = RGB(r: 1.0, g: 0.50, b: 0.12)

    /// Vortex particles drift from cool lavender (idle) to warm amber inside the critical zone.
    static func vortex(tint: Double, warmth: Double) -> Color {
        let cool = coolLavender.mixed(with: coolIce, tint)
        let warm = warmAmber.mixed(with: warmGold, tint)
        return cool.mixed(with: warm, warmth).color
    }

    static func dissolve(tint: Double) -> Color {
        dissolveGold.mixed(with: dissolveOrange, tint).color
    }
}

// MARK: - Center Effects Container

/// Center hub effects: gravity vortex for running-app cards, golden particle dissolve, and AirDrop pulse.
struct CenterEffectsView: View {
    let hubState: CenterHubState
    let dissolve: DissolveEffect?

    var body: some View {
        ZStack {
            if case .appQuitVortex(_, let isCritical) = hubState {
                GravityVortexView(isCritical: isCritical, criticalRadius: InteractionState.centerCriticalRadius)
                    .transition(.opacity.combined(with: .scale(scale: 0.5)))
            }
            if let dissolve {
                ParticleDissolveView(effect: dissolve)
                    .transition(.opacity)
            }
            if case .externalFileAirDrop(let isInside) = hubState {
                AirDropPulseView(isInsideDropZone: isInside, dropZoneRadius: InteractionState.airDropDropZoneRadius)
                    .transition(.opacity.combined(with: .scale(scale: 0.7)))
            }
        }
        .animation(.easeOut(duration: 0.22), value: hubState)
        .animation(.easeOut(duration: 0.18), value: dissolve)
        .allowsHitTesting(false)
    }
}

// MARK: - Gravity Vortex

struct GravityVortexView: View {
    let isCritical: Bool
    let criticalRadius: CGFloat

    // Stored as `State` directly: the `@State` attribute is a macro whose plugin ships only with Xcode.
    private let clock: State<VortexClock>

    init(isCritical: Bool, criticalRadius: CGFloat) {
        self.isCritical = isCritical
        self.criticalRadius = criticalRadius
        clock = State(initialValue: VortexClock(
            startTime: Date().timeIntervalSinceReferenceDate,
            intensity: isCritical ? 1 : 0
        ))
    }

    var body: some View {
        TimelineView(.animation) { context in
            Canvas { ctx, size in
                let now = context.date.timeIntervalSinceReferenceDate
                let vortexClock = clock.wrappedValue
                draw(in: &ctx, size: size, time: vortexClock.effectiveTime(at: now), intensity: vortexClock.intensity(at: now))
            }
        }
        .onChange(of: isCritical) { _, newValue in
            clock.wrappedValue.retarget(to: newValue ? 1 : 0, at: Date().timeIntervalSinceReferenceDate)
        }
    }

    private func draw(in ctx: inout GraphicsContext, size: CGSize, time: Double, intensity: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outer = criticalRadius * 1.2

        // Gravity well: a dark radial falloff that reads as depth on both light and dark desktops.
        let wellRect = CGRect(x: center.x - outer * 1.1, y: center.y - outer * 1.1, width: outer * 2.2, height: outer * 2.2)
        ctx.fill(
            Path(ellipseIn: wellRect),
            with: .radialGradient(
                Gradient(colors: [
                    .black.opacity(0.42 + 0.14 * intensity),
                    .black.opacity(0.16),
                    .clear
                ]),
                center: center,
                startRadius: 0,
                endRadius: outer * 1.1
            )
        )

        // Critical boundary: a slowly marching dashed circle at the `< 60pt` threshold.
        let boundary = CGRect(
            x: center.x - criticalRadius,
            y: center.y - criticalRadius,
            width: criticalRadius * 2,
            height: criticalRadius * 2
        )
        ctx.stroke(
            Path(ellipseIn: boundary),
            with: .color(EffectPalette.vortex(tint: 0.5, warmth: intensity).opacity(0.28 + 0.4 * intensity)),
            style: StrokeStyle(lineWidth: 1 + intensity, dash: [3, 5], dashPhase: CGFloat(time * 14))
        )

        // Three trailing spiral arms.
        for arm in 0..<3 {
            var armPath = Path()
            let base = Double(arm) * 2 * .pi / 3 + time * 1.4
            for step in 0...24 {
                let s = Double(step) / 24
                let radius = outer * CGFloat(1 - s * 0.92)
                let angle = base + s * 2.4 * .pi
                let point = CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle)))
                if step == 0 { armPath.move(to: point) } else { armPath.addLine(to: point) }
            }
            ctx.stroke(
                armPath,
                with: .color(EffectPalette.vortex(tint: 0.3, warmth: intensity).opacity(0.14 + 0.16 * intensity)),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
            )
        }

        // Particles.
        var particleLayer = ctx
        particleLayer.blendMode = .plusLighter
        for particle in CenterEffectsMath.vortexParticles(time: time, outerRadius: outer, intensity: intensity) {
            let rect = CGRect(
                x: center.x + particle.offset.x - particle.radius,
                y: center.y + particle.offset.y - particle.radius,
                width: particle.radius * 2,
                height: particle.radius * 2
            )
            particleLayer.fill(
                Path(ellipseIn: rect),
                with: .color(EffectPalette.vortex(tint: particle.tint, warmth: intensity).opacity(particle.opacity))
            )
        }

        // Core glow intensifies inside the critical zone.
        let coreRadius = 10 + 8 * CGFloat(intensity)
        particleLayer.fill(
            Path(ellipseIn: CGRect(x: center.x - coreRadius, y: center.y - coreRadius, width: coreRadius * 2, height: coreRadius * 2)),
            with: .radialGradient(
                Gradient(colors: [EffectPalette.vortex(tint: 0.8, warmth: intensity).opacity(0.55 + 0.35 * intensity), .clear]),
                center: center,
                startRadius: 0,
                endRadius: coreRadius
            )
        )
    }
}

// MARK: - Particle Dissolve

struct ParticleDissolveView: View {
    let effect: DissolveEffect

    var body: some View {
        TimelineView(.animation) { context in
            Canvas { ctx, size in
                let progress = effect.progress(at: context.date)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                ctx.blendMode = .plusLighter

                // Afterglow where the card was released, fading during the first 35 %.
                let ghostOpacity = max(0, 1 - progress / 0.35) * 0.5
                if ghostOpacity > 0 {
                    let ghostCenter = CGPoint(x: center.x + effect.origin.width, y: center.y + effect.origin.height)
                    let ghostRadius = effect.spread * 1.4
                    ctx.fill(
                        Path(ellipseIn: CGRect(
                            x: ghostCenter.x - ghostRadius,
                            y: ghostCenter.y - ghostRadius,
                            width: ghostRadius * 2,
                            height: ghostRadius * 2
                        )),
                        with: .radialGradient(
                            Gradient(colors: [EffectPalette.dissolve(tint: 0.2).opacity(ghostOpacity), .clear]),
                            center: ghostCenter,
                            startRadius: 0,
                            endRadius: ghostRadius
                        )
                    )
                }

                for particle in CenterEffectsMath.dissolveParticles(
                    progress: progress,
                    origin: effect.origin,
                    spread: effect.spread
                ) where particle.opacity > 0.001 {
                    let rect = CGRect(
                        x: center.x + particle.offset.x - particle.radius,
                        y: center.y + particle.offset.y - particle.radius,
                        width: particle.radius * 2,
                        height: particle.radius * 2
                    )
                    ctx.fill(Path(ellipseIn: rect), with: .color(EffectPalette.dissolve(tint: particle.tint).opacity(particle.opacity)))
                }

                // Center flash as the particles arrive (peaks near 88 % progress).
                let flash = max(0, 1 - abs(progress - 0.88) / 0.14)
                if flash > 0 {
                    let flashRadius: CGFloat = 26
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: center.x - flashRadius, y: center.y - flashRadius, width: flashRadius * 2, height: flashRadius * 2)),
                        with: .radialGradient(
                            Gradient(colors: [EffectPalette.dissolve(tint: 0.4).opacity(0.7 * flash), .clear]),
                            center: center,
                            startRadius: 0,
                            endRadius: flashRadius
                        )
                    )
                }
            }
        }
    }
}

// MARK: - AirDrop Pulse

struct AirDropPulseView: View {
    let isInsideDropZone: Bool
    let dropZoneRadius: CGFloat

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let tint = isInsideDropZone ? Color.accentColor : Color(white: 0.55)
            ZStack {
                Canvas { ctx, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let zone = CGRect(
                        x: center.x - dropZoneRadius,
                        y: center.y - dropZoneRadius,
                        width: dropZoneRadius * 2,
                        height: dropZoneRadius * 2
                    )
                    ctx.fill(Path(ellipseIn: zone), with: .color(tint.opacity(isInsideDropZone ? 0.14 : 0.06)))
                    ctx.stroke(
                        Path(ellipseIn: zone),
                        with: .color(tint.opacity(isInsideDropZone ? 0.7 : 0.4)),
                        style: StrokeStyle(lineWidth: isInsideDropZone ? 1.6 : 1, dash: isInsideDropZone ? [] : [4, 4])
                    )
                    for ring in CenterEffectsMath.airDropRings(time: t, isInsideDropZone: isInsideDropZone, maxRadius: dropZoneRadius) {
                        let rect = CGRect(x: center.x - ring.radius, y: center.y - ring.radius, width: ring.radius * 2, height: ring.radius * 2)
                        ctx.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(ring.opacity)), lineWidth: 1.5)
                    }
                }

                Circle()
                    .fill(tint.opacity(isInsideDropZone ? 1 : 0.7))
                    .frame(width: 46, height: 46)
                    .overlay(
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                    )
                    .shadow(color: tint.opacity(isInsideDropZone ? 0.6 : 0), radius: 12)
                    .scaleEffect(CenterEffectsMath.breathingScale(time: t, isInsideDropZone: isInsideDropZone))
            }
        }
    }
}
