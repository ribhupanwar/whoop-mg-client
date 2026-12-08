import SwiftUI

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
            let radialBias = pow(depth, 0.72)
            return Self(angle: angle + 0.16 * sin(4 * angle), phase: next(),
                        period: 7 + 13 * next(), drift: (next() - 0.5) * 0.44,
                        startRadius: 0.40 + 0.42 * radialBias,
                        size: (index.isMultiple(of: 14) ? 2.6 : 0.6) + depth * 1.25)
        }
    }

    func position(at elapsed: Double) -> (angle: Double, radius: Double, opacity: Double) {
        let lifetime = phase + elapsed / period
        let progress = lifetime - floor(lifetime)
        // Ease radial travel into a luminous outer shell instead of a hard rim.
        let eased = 1 - pow(1 - progress, 1.8)
        let radius = startRadius + (0.98 - startRadius) * eased
        let fade = min(1, min(progress * 5, (1 - progress) * 4.5))
        return (angle + drift * progress + 0.06 * sin(4 * progress + phase * 6),
                radius, fade * (0.38 + radius * 0.62))
    }
}

struct HealthspanParticleField: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var epoch = Date()
    var accent: Color = Color(hex: 0x6ADCF0)

    static func animates(reduceMotion: Bool, active: Bool, visible: Bool, lowPower: Bool) -> Bool {
        !reduceMotion && active && visible && !lowPower
    }

    // Independent decorative membrane, not a physiological score.
    // Bounded radius and continuous time; never invent a pace-of-aging input.
    static func membrane(_ angle: Double, elapsed: Double) -> Double {
        let t = elapsed
        return 1 + 0.028 * sin(5 * angle - t * 0.72)
            + 0.020 * cos(7 * angle + t * 0.51)
            + 0.014 * sin(3 * angle + t * 0.34)
            + 0.009 * sin(9 * angle - t * 0.43)
            + 0.006 * cos(11 * angle + t * 0.29)
    }

    var body: some View {
        GeometryReader { proxy in
            if Self.animates(reduceMotion: reduceMotion || StrapMotion.capturingFixture, active: scenePhase == .active,
                             visible: visible, lowPower: lowPower), proxy.size.width >= 80 {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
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
            let cyan = accent
            let base = diameter * 0.448 * (1 + 0.009 * sin(elapsed * 0.68))
            func membrane(_ angle: Double) -> Double {
                Self.membrane(angle, elapsed: elapsed)
            }
            func point(angle: Double, radius: Double) -> CGPoint {
                CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            }

            var edge = Path()
            let steps = 120
            for index in 0..<steps {
                let angle = Double(index) * 2 * .pi / Double(steps)
                let position = point(angle: angle, radius: base * membrane(angle))
                if index == 0 { edge.move(to: position) } else { edge.addLine(to: position) }
            }
            edge.closeSubpath()

            let scale = diameter / 300
            // Soft outer atmosphere outside the organic rim.
            context.drawLayer { halo in
                halo.addFilter(.blur(radius: 10 * scale))
                halo.stroke(edge, with: .color(cyan.opacity(0.26)), lineWidth: 7 * scale)
            }
            // Volumetric dark-to-teal-to-cyan shell.
            context.fill(edge, with: .radialGradient(
                Gradient(stops: [.init(color: Color(hex: 0x03080B), location: 0.0),
                                 .init(color: Color(hex: 0x051117), location: 0.42),
                                 .init(color: Color(hex: 0x0D3D4E), location: 0.68),
                                 .init(color: Color(hex: 0x22829A), location: 0.89),
                                 .init(color: Color(hex: 0x45B9CE), location: 0.96),
                                 .init(color: Color(hex: 0x1B6C82), location: 1.0)]),
                center: center, startRadius: 0, endRadius: base * 1.04))

            var clipped = context
            clipped.clip(to: edge)

            // Slow drifting volumetric caustics inside the translucent shell.
            clipped.drawLayer { caustics in
                caustics.addFilter(.blur(radius: max(4, 22 * scale)))
                for lobe in 0..<4 {
                    let a = Double(lobe) * (.pi / 2) + elapsed * (lobe.isMultiple(of: 2) ? 0.14 : -0.11)
                    let lobeCenter = point(angle: a, radius: base * 0.78)
                    let r = base * (0.34 + 0.06 * sin(elapsed * 0.5 + Double(lobe)))
                    let rect = CGRect(x: lobeCenter.x - r, y: lobeCenter.y - r, width: r * 2, height: r * 2)
                    caustics.fill(Path(ellipseIn: rect), with: .color(cyan.opacity(0.16)))
                }
            }

            var dust = Array(repeating: Path(), count: 5)
            var softOrbs = Path()
            for particle in HealthspanOrbParticle.field {
                let state = particle.position(at: elapsed)
                let location = point(angle: state.angle, radius: base * membrane(state.angle) * state.radius)
                let dot = particle.size * scale
                // Suppress particles directly behind the central metric numeral.
                let centerMask = min(1.0, max(0.0, (state.radius - 0.36) / 0.24))
                let shell = (0.35 + 0.65 * state.radius * state.radius) * centerMask
                let level = min(4, Int(state.opacity * shell * 6))
                guard level > 0 else { continue }
                dust[level].addEllipse(in: CGRect(x: location.x - dot / 2, y: location.y - dot / 2,
                                                  width: dot, height: dot))
                if particle.size > 2.2 && level >= 2 {
                    let glow = dot * 2.1
                    softOrbs.addEllipse(in: CGRect(x: location.x - glow / 2, y: location.y - glow / 2,
                                                   width: glow, height: glow))
                }
            }
            clipped.drawLayer { glow in
                glow.addFilter(.blur(radius: max(0.6, 1.8 * scale)))
                glow.fill(softOrbs, with: .color(cyan.opacity(0.50)))
            }
            for level in 1..<dust.count {
                clipped.fill(dust[level], with: .color(Color.white.opacity(Double(level) * 0.12).opacity(0.9)))
                clipped.fill(dust[level], with: .color(cyan.opacity(Double(level) * 0.20)))
            }
            // Refined ice-cyan rim highlight without harsh bloom.
            context.stroke(edge, with: .linearGradient(
                Gradient(colors: [Color(hex: 0x9CEEFE).opacity(0.75), Color(hex: 0x4581BB).opacity(0.18), cyan.opacity(0.65)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)), lineWidth: max(0.6, 1.0 * scale))
        }
    }
}
