import SwiftUI

/// Visual tokens derived from the proportions visible in WHOOP's public
/// Healthspan marketing image. These are STRAP drawing parameters, not assets.
enum HealthspanOrbArt {
    static let shellRadiusRatio = 0.421
    static let detailMaxDiameter: Double = 385
    static let emerald: UInt32 = 0x39EAC0

    static func shellBrightness(radius: Double) -> Double {
        let depth = min(1, max(0, radius))
        return 0.13 + 0.87 * depth * depth * depth
    }

    static func membrane(_ angle: Double, elapsed: Double) -> Double {
        1 + 0.022 * sin(3 * angle - elapsed * 0.82)
            + 0.015 * cos(5 * angle + elapsed * 0.57)
            + 0.008 * sin(2 * angle + elapsed * 0.31)
            + 0.006 * sin(8 * angle - elapsed * 0.47)
    }
}

struct HealthspanOrbParticle: Equatable {
    let angle: Double
    let phase: Double
    let period: Double
    let drift: Double
    let startRadius: Double
    let size: Double

    static let field = makeField(seed: 0x8C42C0DE)

    static func makeField(seed: UInt64) -> [Self] {
        var state = seed
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 40) / 16_777_216
        }
        return (0..<360).map { index in
            let angle = next() * 2 * .pi
            let depth = next()
            return Self(angle: angle + 0.21 * sin(3 * angle), phase: next(),
                        period: 6 + 12 * next(), drift: (next() - 0.5) * 0.52,
                        startRadius: 0.29 + 0.41 * depth,
                        size: (index.isMultiple(of: 9) ? 3.2 : 0.65) + depth * 1.4)
        }
    }

    func position(at elapsed: Double) -> (angle: Double, radius: Double, opacity: Double) {
        let lifetime = phase + elapsed / period
        let progress = lifetime - floor(lifetime)
        // Ease radial travel into a luminous outer shell instead of a hard rim.
        let eased = 1 - pow(1 - progress, 1.7)
        let radius = startRadius + (0.985 - startRadius) * eased
        let envelope = min(1, max(0, min(progress * 6, (1 - progress) * 5)))
        let fade = envelope * envelope * (3 - 2 * envelope)
        // Smooth independent brightness modulation prevents simultaneous flashing.
        let twinkle = 0.84 + 0.16 * sin(2 * .pi * progress + phase * 6)
        return (angle + drift * progress + 0.08 * sin(4 * progress + phase * 6),
                radius, fade * twinkle * (0.43 + radius * 0.57))
    }
}

struct HealthspanParticleField: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var epoch = Date()
    var ready = true

    static func animates(reduceMotion: Bool, active: Bool, visible: Bool, lowPower: Bool) -> Bool {
        !reduceMotion && active && visible && !lowPower
    }

    // Independent decorative membrane, not a physiological score.
    // Bounded radius and continuous time; never invent a pace-of-aging input.
    static func membrane(_ angle: Double, elapsed: Double) -> Double {
        HealthspanOrbArt.membrane(angle, elapsed: elapsed)
    }

    var body: some View {
        GeometryReader { proxy in
            if Self.animates(reduceMotion: reduceMotion || StrapMotion.capturingFixture, active: scenePhase == .active,
                             visible: visible, lowPower: lowPower), proxy.size.width >= 150 {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    canvas(elapsed: max(0, timeline.date.timeIntervalSince(epoch)))
                }
            } else {
                canvas(elapsed: 0)
            }
        }
        .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
        .onDisappear { visible = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private func canvas(elapsed: Double) -> some View {
        Canvas(opaque: false, rendersAsynchronously: true) { context, size in
            let diameter = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let jade = Color(hex: ready ? HealthspanOrbArt.emerald : 0x559A8B)
            let base = diameter * HealthspanOrbArt.shellRadiusRatio * (1 + 0.007 * sin(elapsed * 0.62))
            func membrane(_ angle: Double) -> Double {
                Self.membrane(angle, elapsed: elapsed)
            }
            func point(angle: Double, radius: Double) -> CGPoint {
                CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            }

            var edge = Path()
            for index in 0..<96 {
                let angle = Double(index) * 2 * .pi / 96
                let position = point(angle: angle, radius: base * membrane(angle))
                if index == 0 { edge.move(to: position) } else { edge.addLine(to: position) }
            }
            edge.closeSubpath()
            // Diffuse halo outside the membrane; clip only the inner particles.
            let scale = diameter / 300
            context.drawLayer { halo in
                halo.addFilter(.blur(radius: 12 * scale))
                halo.stroke(edge, with: .color(jade.opacity(0.29)), lineWidth: 12 * scale)
            }
            context.drawLayer { halo in
                halo.addFilter(.blur(radius: 3.5 * scale))
                halo.stroke(edge, with: .color(jade.opacity(0.24)), lineWidth: 3 * scale)
            }
            context.fill(edge, with: .radialGradient(
                Gradient(stops: [.init(color: Color(hex: 0x030907), location: 0.0),
                                 .init(color: Color(hex: 0x04110D), location: 0.47),
                                 .init(color: Color(hex: 0x082920), location: 0.72),
                                 .init(color: Color(hex: 0x0E5040), location: 0.92),
                                 .init(color: Color(hex: 0x104F41), location: 1)]),
                center: center, startRadius: 0, endRadius: base))
            var clipped = context
            clipped.clip(to: edge)
            var dust = Array(repeating: Path(), count: 5)
            var glows = Path()
            var sparks = Path()
            for particle in HealthspanOrbParticle.field {
                let state = particle.position(at: elapsed)
                let location = point(angle: state.angle, radius: base * membrane(state.angle) * state.radius)
                let dot = particle.size * scale
                let shell = HealthspanOrbArt.shellBrightness(radius: state.radius)
                let level = min(4, Int(state.opacity * shell * 6))
                guard level > 0 else { continue }
                dust[level].addEllipse(in: CGRect(x: location.x - dot / 2, y: location.y - dot / 2,
                                                  width: dot, height: dot))
                if particle.size > 2.9 && level >= 2 {
                    let glow = dot * 2.4
                    glows.addEllipse(in: CGRect(x: location.x - glow / 2, y: location.y - glow / 2,
                                                width: glow, height: glow))
                    if level >= 3 {
                        let spark = max(0.5, dot * 0.32)
                        sparks.addEllipse(in: CGRect(x: location.x - spark / 2, y: location.y - spark / 2,
                                                     width: spark, height: spark))
                    }
                }
            }
            clipped.drawLayer { glow in
                glow.addFilter(.blur(radius: max(0.5, 2 * scale)))
                glow.fill(glows, with: .color(jade.opacity(0.72)))
            }
            for level in 1..<dust.count {
                clipped.fill(dust[level], with: .color(jade.opacity(Double(level) * 0.24)))
            }
            clipped.fill(sparks, with: .color(Color(hex: 0xA9FFE8).opacity(0.8)))
            // Thin rim, with the depth carried by the annular particle field.
            context.stroke(edge, with: .linearGradient(
                Gradient(colors: [jade.opacity(0.64), Color(hex: 0x2D957E).opacity(0.24), jade.opacity(0.59)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)), lineWidth: max(0.35, 0.6 * scale))
        }
    }
}
