import XCTest
@testable import Strap

final class V21DenseMotionEvidenceTests: XCTestCase {
    private func frame(_ second: UInt32 = 100, sequence: UInt32? = nil,
                       accelCount: UInt16 = 100, gyroCount: UInt16 = 100,
                       accelRate: UInt16 = 100, gyroRate: UInt16 = 100,
                       subsecond: UInt16 = 0, accelRail: Bool = false,
                       gyroRail: Bool = false) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 1232)
        func put16(_ value: UInt16, _ p: Int) {
            bytes[p] = UInt8(truncatingIfNeeded: value)
            bytes[p + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }
        func put32(_ value: UInt32, _ p: Int) {
            put16(UInt16(truncatingIfNeeded: value), p)
            put16(UInt16(truncatingIfNeeded: value >> 16), p + 2)
        }
        bytes[0] = 0x2B; bytes[1] = 21
        put32(sequence ?? second, 3); put32(second, 7); put16(subsecond, 11)
        bytes[13] = 4; put16(accelRate, 14); put16(accelCount, 16); bytes[18] = 3
        put16(gyroRate, 620); put16(gyroCount, 622); bytes[624] = 5; bytes[625] = 2
        for i in 0..<100 { put16(4096, 420 + 2 * i) }
        if accelRail { put16(UInt16(bitPattern: Int16.min), 20) }
        if gyroRail { put16(UInt16(bitPattern: Int16.max), 632) }
        return bytes
    }

    func testDenseAccelerationSurvivesUnavailableOrRailedGyro() throws {
        for raw in [frame(gyroCount: 0), frame(gyroRail: true), frame(gyroRate: 50), frame(gyroCount: 99)] {
            let record = try XCTUnwrap(Gen5IMUBuffer.decode(raw))
            XCTAssertTrue(record.hasNominal100HzRhythmEvidence)
            XCTAssertFalse(record.hasNominal100HzGyroEvidence)
            let row = try XCTUnwrap(NativeIMUClassifierEvidence.Second(record))
            XCTAssertEqual(row.zAngle, 90)
            XCTAssertEqual(row.magnitudeVariation, 0)
            XCTAssertNil(row.meanRotation)
        }
        let full = try XCTUnwrap(Gen5IMUBuffer.decode(frame()))
        XCTAssertTrue(full.hasNominal100HzGyroEvidence)
        XCTAssertEqual(NativeIMUClassifierEvidence.Second(full)?.meanRotation, 0)
    }

    func testDenseOrientationRejectsUnverifiedTimingAndAccelRails() throws {
        for raw in [frame(accelCount: 99), frame(accelRate: 0), frame(accelRate: 50),
                    frame(subsecond: 32768), frame(accelRail: true)] {
            let record = try XCTUnwrap(Gen5IMUBuffer.decode(raw))
            XCTAssertFalse(record.hasNominal100HzRhythmEvidence)
            XCTAssertNil(NativeIMUClassifierEvidence.Second(record))
        }
        var record = try XCTUnwrap(Gen5IMUBuffer.decode(frame()))
        record.rawMetadata = nil
        XCTAssertNil(NativeIMUClassifierEvidence.Second(record))
    }

    func testGyroRequiresIndependentCompleteMetadataAndBoundedValues() throws {
        let good = try XCTUnwrap(Gen5IMUBuffer.decode(frame()))
        let zero = Array(repeating: 0.0, count: 100)
        let impossible = Gen5IMUBuffer(version: 21, recordIndex: 100, unix: 100, rawSubsecond: 0,
            accelerationG: good.accelerationG,
            angularVelocityDPS: [Array(repeating: 3000.0, count: 100), zero, zero], rawMetadata: good.rawMetadata)
        XCTAssertFalse(impossible.hasNominal100HzGyroEvidence)
        XCTAssertNil(NativeIMUClassifierEvidence.Second(impossible)?.meanRotation)
        let ragged = Gen5IMUBuffer(version: 21, recordIndex: 100, unix: 100, rawSubsecond: 0,
            accelerationG: good.accelerationG,
            angularVelocityDPS: [zero, Array(zero.dropLast()), zero], rawMetadata: good.rawMetadata)
        XCTAssertFalse(ragged.hasNominal100HzGyroEvidence)
    }

    func testPairedReportSeparatesRotationAndPreservesConflicts() throws {
        var evidence = NativeIMUClassifierEvidence()
        for second in UInt32(100)..<400 {
            let raw = frame(second, gyroCount: second == 100 ? 100 : 0)
            evidence.ingest(try XCTUnwrap(Gen5IMUBuffer.decode(raw)))
        }
        evidence.ingest(try XCTUnwrap(Gen5IMUBuffer.decode(frame(100))))
        evidence.ingest(try XCTUnwrap(Gen5IMUBuffer.decode(frame(101, sequence: 999, gyroCount: 0))))
        let samples = (100..<400).map { second in
            V18Sample(header: BandRecordHeader(version: 18, flags: 128, recordIndex: UInt32(second),
                unix: UInt32(second), subsecQ15: 0), heartRate: 60, dynamicAccelG: 0)
        }
        let sleep = [SleepPeriod(startUnix: 100, endUnix: 399, quietFraction: 1, meanHR: 60, wakeEvents: 0)]
        let report = try XCTUnwrap(evidence.compare(samples: samples, sleep: sleep, activities: []))
        XCTAssertEqual(report.pairedSeconds, 299)
        XCTAssertEqual(report.pairedGyroSeconds, 1)
        XCTAssertEqual(report.sleepAngleWindows, 1)
        XCTAssertEqual(report.inactiveSleepWindows, 1)
        XCTAssertEqual(report.motionMeanAbsoluteDifferenceG, 0)
    }
}
