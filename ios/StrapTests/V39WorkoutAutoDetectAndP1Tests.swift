import XCTest
@testable import Strap

final class V39WorkoutAutoDetectAndP1Tests: XCTestCase {
    private func synthCurl(count: Int = 120) -> ([Double], [Double], [Double], [Double], [Double], [Double]) {
        let ax = (0..<count).map { 0.1 + 0.35 * sin(2.0 * .pi * Double($0) / 30.0) }
        let ay = (0..<count).map { 0.2 + 0.55 * sin(2.0 * .pi * Double($0) / 30.0) }
        let az = (0..<count).map { 0.85 + 0.25 * cos(2.0 * .pi * Double($0) / 30.0) }
        let gx = (0..<count).map { 40.0 * cos(2.0 * .pi * Double($0) / 30.0) }
        let gy = (0..<count).map { 15.0 * sin(2.0 * .pi * Double($0) / 30.0) }
        let gz = (0..<count).map { 10.0 * cos(2.0 * .pi * Double($0) / 30.0) }
        return (ax, ay, az, gx, gy, gz)
    }

    func testEmptyAllowedReturnsUnknownAcrossClassifiers() {
        let (ax, ay, az, gx, gy, gz) = synthCurl()
        let empty = Set<GymExerciseIntelligence.ExerciseKind>()
        XCTAssertEqual(GymExerciseIntelligence.classifyWindow(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, allowedExercises: empty).exercise, .unknown)
        XCTAssertEqual(GymExerciseIntelligence.classifyShadow70D(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, allowedExercises: empty).exercise, .unknown)
        XCTAssertEqual(GymExerciseIntelligence.classifyCanonicalShadow56D(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, allowedExercises: empty).exercise, .unknown)
        XCTAssertEqual(GymExerciseIntelligence.classifyHierarchicalShadow65D(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, allowedExercises: empty).exercise, .unknown)
    }

    func testUnrestrictedParityMatchesNilAllowed() {
        let (ax, ay, az, gx, gy, gz) = synthCurl()
        let w1 = GymExerciseIntelligence.classifyWindow(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz)
        let w2 = GymExerciseIntelligence.classifyWindow(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, allowedExercises: nil)
        XCTAssertEqual(w1.exercise, w2.exercise)
        XCTAssertEqual(w1.confidence, w2.confidence, accuracy: 1e-12)

        let s1 = GymExerciseIntelligence.classifyShadow70D(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz)
        let s2 = GymExerciseIntelligence.classifyShadow70D(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, allowedExercises: nil)
        XCTAssertEqual(s1.exercise, s2.exercise)
        XCTAssertEqual(s1.confidence, s2.confidence, accuracy: 1e-12)
    }

    func testRestrictedOffAndEmptyFailClosed() {
        let (ax, ay, az, gx, gy, gz) = synthCurl(count: 400)
        XCTAssertTrue(GymExerciseIntelligence.analyzeSession(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, sampleRateHz: 50.0, autoDetectionMode: .off).sets.isEmpty)
        XCTAssertTrue(GymExerciseIntelligence.analyzeSession(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, sampleRateHz: 50.0, autoDetectionMode: .restricted, allowedExercises: nil).sets.isEmpty)
        XCTAssertTrue(GymExerciseIntelligence.analyzeSession(ax: ax, ay: ay, az: az, gxDPS: gx, gyDPS: gy, gzDPS: gz, sampleRateHz: 50.0, autoDetectionMode: .restricted, allowedExercises: []).sets.isEmpty)
    }

    func testWorkSetRIRAndPerSideSemantics() {
        XCTAssertEqual(WorkSet.repsInReserve(forRPE: 10), 0)
        XCTAssertEqual(WorkSet.repsInReserve(forRPE: 8), 2)
        XCTAssertNil(WorkSet.repsInReserve(forRPE: 0))
        XCTAssertNil(WorkSet.repsInReserve(forRPE: 11))

        let bilateral = WorkSet(reps: 10, loadKG: 20, rpe: 8, perSide: false)
        XCTAssertEqual(bilateral.repsInReserve, 2)
        XCTAssertEqual(bilateral.volumeKG, 200)

        let unilateral = WorkSet(reps: 10, loadKG: 20, rpe: 9, perSide: true)
        XCTAssertEqual(unilateral.effectiveReps, 20)
        XCTAssertEqual(unilateral.volumeKG, 400)

        let badRPE = WorkSet(reps: 10, loadKG: 20, rpe: 12)
        XCTAssertNil(badRPE.volumeKG)
        XCTAssertNil(ManualSetTotals.calculate([badRPE]))
    }

    func testRestCountdownEmitsMilestonesOnce() {
        var timer = WorkoutRestCountdown(targetSeconds: 20)
        var events: [WorkoutRestCountdown.Event] = []
        for _ in 0..<25 {
            events.append(contentsOf: timer.tick(elapsedSeconds: 1))
        }
        XCTAssertEqual(events, [.warning15s, .countdown(3), .countdown(2), .countdown(1), .complete])
        XCTAssertTrue(timer.isCompleted)
    }
}
