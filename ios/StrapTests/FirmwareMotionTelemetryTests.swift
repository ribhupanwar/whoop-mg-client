import XCTest
@testable import Strap

final class FirmwareMotionTelemetryTests: XCTestCase {
    private func sample(
        _ unix: Int,
        gx: Double = 0.0,
        gy: Double = 0.0,
        gz: Double = 1.0,
        dyn: Double = 0.01,
        steps: Int = 0,
        cadence: Int = 0,
        gait: Int = 0,
        optQ: Int = 210,
        spectralBin: Int = 0,
        swOverride: UInt8 = 0,
        psnrA: Int = 18,
        psnrB: Int = 20,
        status0: Int = 0x0000,
        status1: Int = 0x0001,
        status2: Int = 0x0002
    ) -> V18Sample {
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F
        inner[1] = 18
        inner[32] = UInt8(optQ)
        inner[56] = swOverride
        inner[97] = UInt8(spectralBin)
        inner[98] = 64
        inner[99] = 80
        let aux = V18AuxiliaryDiagnostics(inner: inner)
        return V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0
            ),
            heartRate: 62,
            rrIntervalsMS: [950],
            dynamicAccelG: dyn,
            gravityXG: gx,
            gravityYG: gy,
            gravityZG: gz,
            stepCounter: steps,
            stepCadence: cadence,
            activityClass: gait,
            skinTempC: 34.1,
            psnrB: psnrB,
            psnrA: psnrA,
            statusWord: status0,
            statusWord1: status1,
            statusWord2: status2,
            auxiliaryDiagnostics: aux
        )
    }

    func testV18AuxiliaryExposesSpectralPeakOpticalQualityAndStepProvenance() throws {
        let s = sample(1_000, optQ: 198, spectralBin: 160, swOverride: 0x10)
        XCTAssertEqual(s.opticalQualityRaw, 198)
        XCTAssertEqual(s.spectralPeakBinRaw, 160)
        XCTAssertEqual(try XCTUnwrap(s.spectralPeakCPM), 160.0 * 25.0 / 2048.0 * 60.0, accuracy: 1e-6)
        XCTAssertEqual(s.stepSourceProvenance, .softwareMLP)

        let zeroSpectral = sample(1_001, spectralBin: 0, swOverride: 0)
        XCTAssertNil(zeroSpectral.spectralPeakCPM)
        XCTAssertEqual(zeroSpectral.stepSourceProvenance, .hardwareEDMP)
    }

    func testV22Tag6AccelerationScalingAndPeakJerk() throws {
        let xs = [Int16](repeating: 0, count: 25)
        let ys = [Int16](repeating: 0, count: 25)
        let zs = (0..<25).map { $0 % 2 == 0 ? Int16(4096) : Int16(5120) }
        let tag6 = Gen5V22Record.Tag6WireFields(
            prefixHalfwordRaw: 0,
            prefixByteRaw: 0,
            accelerationAxesRaw: [xs, ys, zs],
            axisActivityCountersRaw: [1, 2, 3],
            suffixByteRaw: 0,
            suffixHalfwordRaw: 0,
            opaqueTail: [0, 0]
        )
        let meanG = try XCTUnwrap(tag6.meanGravityG)
        XCTAssertEqual(meanG.z, (1.0 * 13.0 + 1.25 * 12.0) / 25.0, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(tag6.dynamicAccelPeakJerkG), 0.25, accuracy: 1e-4)
    }

    func testOrientationTransitionsSuppressTimestampGaps() {
        let firstRun = (0..<5).map { sample($0, gx: 0.0, gy: 0.0, gz: 1.0) }
        let secondRun = (0..<6).map { sample(10 + $0, gx: 0.5, gy: 0.5, gz: 0.7) }
        let gapped = FirmwareMotionTelemetry.analyze(firstRun + secondRun)
        XCTAssertEqual(gapped.orientation.validGravitySeconds, 11)
        XCTAssertEqual(gapped.orientation.stationaryFlatSeconds, 5)
        XCTAssertEqual(gapped.orientation.evaluableFiveSecondPairs, 1)
        XCTAssertEqual(gapped.orientation.orientationChange5sCount, 0)

        let contiguous = firstRun + (0..<6).map { sample(5 + $0, gx: 0.35, gy: 0.0, gz: 0.93) }
        let shifted = FirmwareMotionTelemetry.analyze(contiguous)
        XCTAssertGreaterThan(shifted.orientation.orientationChange5sCount, 0)
    }

    func testStepProvenanceAndOpticalSaturationSummary() throws {
        let rows = [
            sample(100, steps: 10, gait: 1, swOverride: 0, spectralBin: 100, psnrA: -128),
            sample(101, steps: 22, gait: 1, swOverride: 0, spectralBin: 120, status0: 0x1000),
            sample(102, steps: 30, gait: 0, swOverride: 0x10, spectralBin: 0, psnrA: 14),
        ]
        let summary = FirmwareMotionTelemetry.analyze(rows)
        XCTAssertEqual(summary.steps.totalStepDelta, 20)
        XCTAssertEqual(summary.steps.hardwareEDMPStepDelta, 12)
        XCTAssertEqual(summary.steps.softwareMLPOverrideStepDelta, 8)
        XCTAssertEqual(summary.steps.walkGaitSeconds, 2)
        XCTAssertEqual(summary.optical.saturatedSeconds, 1)
        XCTAssertEqual(summary.optical.validPSNRASeconds, 2)
        XCTAssertEqual(try XCTUnwrap(summary.optical.medianPSNRA), 16.0, accuracy: 1e-4)
        XCTAssertEqual(summary.optical.nonzeroSpectralPeakSeconds, 2)
        XCTAssertEqual(try XCTUnwrap(summary.optical.medianSpectralPeakCPM), 110.0 * 0.732421875, accuracy: 1e-4)
    }
}
