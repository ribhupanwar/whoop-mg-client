import XCTest
@testable import Strap

final class HealthspanParticleTests: XCTestCase {
    func testDeterministicFieldDriftsOutwardAcrossIndependentLifetimes() {
        let field = HealthspanOrbParticle.field
        XCTAssertEqual(field, HealthspanOrbParticle.makeField(seed: 0x8C42C0DE))
        XCTAssertEqual(HealthspanOrbParticle.makeField(seed: 42), HealthspanOrbParticle.makeField(seed: 42))
        XCTAssertNotEqual(field, HealthspanOrbParticle.makeField(seed: 42))
        XCTAssertEqual(field.count, 360)
        let first = field[0]
        let initialTime = (1.15 - first.phase) * first.period
        let early = first.position(at: initialTime)
        let later = first.position(at: initialTime + first.period * 0.5)
        XCTAssertGreaterThan(later.radius, early.radius)
        XCTAssertNotEqual(early.angle, later.angle)
        XCTAssertEqual(first.position(at: initialTime + first.period * 0.85).opacity, 0, accuracy: 0.00001)
        XCTAssertNotEqual(first.period, field[1].period)
    }

    func testOrganicMembraneIsBoundedAndChangesContinuously() {
        for frame in 0..<240 {
            let t = Double(frame) / 30
            for index in 0..<96 {
                let angle = Double(index) * 2 * .pi / 96
                let radius = HealthspanParticleField.membrane(angle, elapsed: t)
                XCTAssertGreaterThanOrEqual(radius, 0.85)
                XCTAssertLessThanOrEqual(radius, 1.15)
                XCTAssertLessThan(abs(radius - HealthspanParticleField.membrane(angle, elapsed: t + 1 / 30.0)), 0.01)
            }
        }
        XCTAssertNotEqual(HealthspanParticleField.membrane(0.5, elapsed: 0),
                          HealthspanParticleField.membrane(0.5, elapsed: 4))
    }

    func testParticleBrightnessRemainsFiniteAndBoundedThroughLifetimes() {
        for particle in HealthspanOrbParticle.field {
            for index in 0...48 {
                let elapsed = (Double(index) / 24) * particle.period
                let position = particle.position(at: elapsed)
                XCTAssertTrue(position.angle.isFinite)
                XCTAssertTrue(position.radius.isFinite)
                XCTAssertTrue(position.opacity.isFinite)
                XCTAssertGreaterThanOrEqual(position.opacity, 0)
                XCTAssertLessThanOrEqual(position.opacity, 1)
                XCTAssertGreaterThanOrEqual(position.radius, particle.startRadius)
                XCTAssertLessThanOrEqual(position.radius, 1)
            }
        }
    }

    func testParticleSamplingPerformance() {
        let field = HealthspanOrbParticle.field
        measure {
            var opacity = 0.0
            for frame in 0..<120 {
                for particle in field {
                    opacity += particle.position(at: Double(frame) / 60).opacity
                }
            }
            XCTAssertGreaterThan(opacity, 0)
        }
    }

    func testAnimationIsDisabledWhenEitherAccessibilityOrPowerRequiresIt() {
        XCTAssertTrue(HealthspanParticleField.animates(reduceMotion: false, active: true, visible: true, lowPower: false))
        XCTAssertFalse(HealthspanParticleField.animates(reduceMotion: true, active: true, visible: true, lowPower: false))
        XCTAssertFalse(HealthspanParticleField.animates(reduceMotion: false, active: false, visible: true, lowPower: false))
        XCTAssertFalse(HealthspanParticleField.animates(reduceMotion: false, active: true, visible: false, lowPower: false))
        XCTAssertFalse(HealthspanParticleField.animates(reduceMotion: false, active: true, visible: true, lowPower: true))
    }

    func testOrbArtworkRetainsDarkCenterAndBrightOuterShell() {
        XCTAssertEqual(HealthspanOrbArt.shellRadiusRatio * 2, 0.842, accuracy: 0.001)
        XCTAssertLessThan(HealthspanOrbArt.shellBrightness(radius: 0.35), 0.2)
        XCTAssertGreaterThan(HealthspanOrbArt.shellBrightness(radius: 0.9), 0.7)
        var minimum = Double.infinity
        var maximum = -Double.infinity
        for second in 0...20 {
            for sample in 0..<96 {
                let value = HealthspanOrbArt.membrane(Double(sample) * 2 * .pi / 96,
                                                      elapsed: Double(second))
                minimum = min(minimum, value)
                maximum = max(maximum, value)
            }
        }
        XCTAssertGreaterThanOrEqual(minimum, 0.949)
        XCTAssertLessThanOrEqual(maximum, 1.051)
    }
}
