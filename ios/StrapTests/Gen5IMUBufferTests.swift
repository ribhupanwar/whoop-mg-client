import XCTest
@testable import Strap

final class Gen5IMUBufferTests: XCTestCase {
    private func fixture(type: UInt8 = 0x2F, version: UInt8 = 21) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 1232)
        bytes[0] = type; bytes[1] = version; bytes[3] = 42; bytes[7] = 99
        bytes[16] = 2; bytes[622] = 1
        bytes[21] = 0x10 // +4096 = 1 g
        bytes[22] = 0; bytes[23] = 0xF0 // -4096 = -1 g
        bytes[633] = 0x40 // +16384 = 1000 dps
        bytes[635] = 0x7F // unused stale sample must not appear
        return bytes
    }
    func testDeclaredCountsSignedAxesAndVerifiedRevision() throws {
        for type in [UInt8(0x2F), 0x2B] {
            XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(fixture(type: type, version: 18)).reason,
                           "v21_wrong_revision_18")
            let decoded = try XCTUnwrap(Gen5IMUBuffer.decode(fixture(type: type)))
            XCTAssertEqual(decoded.version, 21)
            XCTAssertEqual(decoded.recordIndex, 42); XCTAssertEqual(decoded.unix, 99)
            XCTAssertEqual(decoded.accelerationG[0], [1, -1])
            XCTAssertEqual(decoded.accelerationG[1], [0, 0])
            XCTAssertEqual(decoded.angularVelocityDPS[0], [1000])
        }
    }
    func testRawHeaderEvidencePreservesBytesWithoutChangingMotion() throws {
        for type: UInt8 in [0x2F, 0x2B] {
            var bytes = fixture(type: type)
            let original = try XCTUnwrap(Gen5IMUBuffer.decode(bytes))
            let accel: [UInt8] = [0xA1, 0x64, 0x00, 2, 0, 3, 0xB7]
            let gyro: [UInt8] = [0x64, 0, 1, 0, 5, 0xC8, 0xFF, 0x7F, 0, 0x80, 0x12, 0x34]
            bytes.replaceSubrange(13..<20, with: accel)
            bytes.replaceSubrange(620..<632, with: gyro)
            let decoded = try XCTUnwrap(Gen5IMUBuffer.decode(bytes))
            XCTAssertEqual(decoded.accelerationG, original.accelerationG)
            XCTAssertEqual(decoded.angularVelocityDPS, original.angularVelocityDPS)
            XCTAssertEqual(decoded.blockFeatures, original.blockFeatures)
            let metadata = try XCTUnwrap(decoded.rawMetadata)
            XCTAssertEqual(metadata.accelPrefix, accel)
            XCTAssertEqual(metadata.gyroPrefix, gyro)
            XCTAssertEqual(metadata.writerFixedFieldsMatch, false)
            XCTAssertEqual(NativeDeepTelemetry.Motion(decoded).rawMetadata, metadata)
            XCTAssertTrue(metadata.summary.contains("FF 7F 00 80 12 34"))
        }
    }

    func testMalformedCountsLengthsAndUnverifiedPacketRoutesRejected() throws {
        var zeroBoth = fixture(); zeroBoth[16] = 0; zeroBoth[622] = 0
        XCTAssertNil(Gen5IMUBuffer.decode(zeroBoth))

        var accelOnlyBytes = fixture(); accelOnlyBytes[622] = 0
        let accelOnly = try XCTUnwrap(Gen5IMUBuffer.decode(accelOnlyBytes))
        XCTAssertEqual(accelOnly.accelerationG[0].count, 2)
        XCTAssertEqual(accelOnly.angularVelocityDPS[0].count, 0)
        XCTAssertNil(accelOnly.blockFeatures)

        var gyroOnlyBytes = fixture(); gyroOnlyBytes[16] = 0
        let gyroOnly = try XCTUnwrap(Gen5IMUBuffer.decode(gyroOnlyBytes))
        XCTAssertEqual(gyroOnly.accelerationG[0].count, 0)
        XCTAssertEqual(gyroOnly.angularVelocityDPS[0].count, 1)
        XCTAssertNil(gyroOnly.blockFeatures)

        for count in [UInt8(101), 255] {
            var bytes = fixture(); bytes[16] = count
            XCTAssertNil(Gen5IMUBuffer.decode(bytes))
            bytes = fixture(); bytes[622] = count
            XCTAssertNil(Gen5IMUBuffer.decode(bytes))
        }
        XCTAssertNil(Gen5IMUBuffer.decode(Array(fixture().dropLast())))
        XCTAssertNil(Gen5IMUBuffer.decode(fixture() + [0]))
        XCTAssertNil(Gen5IMUBuffer.decode(fixture(type: 0x34)))
        XCTAssertNil(V18Decoder.decode(fixture()))
    }

    func testIMURhythmWindowRejectsWrongVersionAndHandlesWrapAndReplay() {
        func fullBlock(version: UInt8 = 21, unix: UInt32, index: UInt32) -> Gen5IMUBuffer {
            let x = (0..<100).map { i in 1.0 + 0.3 * sin(2 * Double.pi * Double(i) / 50.0) }
            let zero = [Double](repeating: 0, count: 100)
            return Gen5IMUBuffer(
                version: version, recordIndex: index, unix: unix,
                rawSubsecond: 0, accelerationG: [x, zero, zero], angularVelocityDPS: [zero, zero, zero],
                rawMetadata: .init(accelPrefix: [4, 100, 0, 100, 0, 3, 0], gyroPrefix: [])
            )
        }

        var window = IMURhythmWindow()
        for offset in 0..<5 {
            window.ingest(fullBlock(version: 21, unix: UInt32(100 + offset), index: UInt32.max - 3 &+ UInt32(offset)))
        }
        // Wrong version must reset window instead of producing candidate.
        window.ingest(fullBlock(version: 18, unix: 105, index: 2))
        XCTAssertNil(window.candidate)

        // Continuous 6-second run across UInt32.max wrap must produce candidate;
        // replayed older unix must not reset or overwrite.
        for offset in 0..<6 {
            window.ingest(fullBlock(version: 21, unix: UInt32(200 + offset), index: UInt32.max - 2 &+ UInt32(offset)))
        }
        let firstCandidate = window.candidate
        XCTAssertNotNil(firstCandidate)
        window.ingest(fullBlock(version: 21, unix: 199, index: 999))
        XCTAssertEqual(window.candidate, firstCandidate)
    }

    func testRhythmRequiresKnownRateCompleteCleanVectorsAndStableConfiguration() throws {
        func record(_ second: UInt32, range: UInt8 = 3, flags: UInt8 = 0,
                    peripheral: UInt8 = 4, rate: UInt16 = 100, count: UInt16 = 100,
                    subsec: UInt16 = 0, clip: Bool = false,
                    gyroFlags: UInt8 = 2) throws -> Gen5IMUBuffer {
            var raw = [UInt8](repeating: 0, count: 1232)
            func put16(_ value: UInt16, _ p: Int) {
                raw[p] = UInt8(truncatingIfNeeded: value)
                raw[p+1] = UInt8(truncatingIfNeeded: value >> 8)
            }
            func put32(_ value: UInt32, _ p: Int) {
                put16(UInt16(truncatingIfNeeded: value), p)
                put16(UInt16(truncatingIfNeeded: value >> 16), p+2)
            }
            raw[0] = 0x2B; raw[1] = 21
            put32(second, 3); put32(1000 + second, 7); put16(subsec, 11)
            raw[13] = peripheral; put16(rate, 14); put16(count, 16)
            raw[18] = range; raw[19] = flags
            put16(100, 620); put16(100, 622); raw[624] = 5; raw[625] = gyroFlags
            for i in 0..<100 {
                let value = Int16((4096.0 * (1 + 0.3 * sin(2 * Double.pi * Double(i) / 50))).rounded())
                put16(UInt16(bitPattern: value), 20 + 2*i)
            }
            if clip {
                put16(0x8000, 20); put16(0x7FFF, 220); put16(0x7FFF, 22)
            }
            if count < 100 { put16(0x8000, 20 + Int(count)*2) }
            return try XCTUnwrap(Gen5IMUBuffer.decode(raw))
        }
        let stable = try record(0)
        XCTAssertEqual(stable.rawMetadata?.accelCountRaw, 100)
        XCTAssertEqual(stable.rawMetadata?.gyroCountRaw, 100)
        XCTAssertEqual(stable.rawMetadata?.writerFixedFieldsMatch, true)
        XCTAssertEqual(stable.accelRailSampleCount, 0)
        XCTAssertTrue(stable.hasNominal100HzRhythmEvidence)
        XCTAssertEqual(try record(0, clip: true).accelRailSampleCount, 2)
        XCTAssertEqual(try record(0, count: 1).accelRailSampleCount, 0)
        XCTAssertNil(try record(0, count: 0).accelRailSampleCount)
        for candidate in [try record(0, rate: 0), try record(0, rate: 50),
                          try record(0, count: 99), try record(0, subsec: 32768),
                          try record(0, clip: true)] {
            XCTAssertFalse(candidate.hasNominal100HzRhythmEvidence)
        }
        var noMetadata = stable
        noMetadata.rawMetadata = nil
        XCTAssertFalse(noMetadata.hasNominal100HzRhythmEvidence)
        for field in 0..<3 {
            var window = IMURhythmWindow()
            for i in UInt32(0)..<6 { window.ingest(try record(i)) }
            XCTAssertEqual(try XCTUnwrap(window.candidate).frequencyHz, 2, accuracy: 0.1)
            for i in UInt32(6)..<12 {
                window.ingest(try record(i, range: field == 0 ? 4 : 3,
                    flags: field == 1 ? 0x80 : 0, peripheral: field == 2 ? 5 : 4))
                XCTAssertEqual(window.candidate != nil, i == 11)
            }
            window.ingest(try record(12, clip: true))
            XCTAssertNil(window.candidate)
        }
        // Accelerometer-only cadence does not borrow gyro configuration.
        var independent = IMURhythmWindow()
        for i in UInt32(0)..<6 {
            independent.ingest(try record(i, gyroFlags: UInt8(i)))
        }
        XCTAssertNotNil(independent.candidate)
    }

    func testClippedAccelerationBreaksLiveGaitWindowWithoutStitching() throws {
        var accumulator = LiveWorkoutStepAccumulator()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for second in UInt32(0)..<21 {
            var bytes = [UInt8](repeating: 0, count: 1232)
            bytes[0] = 0x2B; bytes[1] = 21
            for i in 0..<4 {
                bytes[3+i] = UInt8(truncatingIfNeeded: second >> (8*i))
                bytes[7+i] = UInt8(truncatingIfNeeded: (1_800_000_000 + second) >> (8*i))
            }
            bytes[16] = 100; bytes[622] = 100
            for i in 0..<100 { bytes[421 + i*2] = 0x10 }
            if second == 10 { bytes[20] = 0; bytes[21] = 0x80 }
            let block = try XCTUnwrap(Gen5IMUBuffer.decode(bytes))
            XCTAssertNil(accumulator.ingest(block, at: now.addingTimeInterval(Double(second))))
        }
        XCTAssertEqual(accumulator.gaitObservedSeconds, 0)
    }

    func testLiveWorkoutStepAccumulatorReplayAndDiscontinuity() {
        var accumulator = LiveWorkoutStepAccumulator()
        let now = Date()

        func makeBlock(recordIndex: UInt32, unix: UInt32, subsecond: UInt16 = 500) -> Gen5IMUBuffer {
            let accel = (0..<100).map { _ in 1.0 }
            let zero = [Double](repeating: 0.0, count: 100)
            return Gen5IMUBuffer(
                version: 21,
                recordIndex: recordIndex,
                unix: unix,
                rawSubsecond: subsecond,
                accelerationG: [accel, zero, zero],
                angularVelocityDPS: [zero, zero, zero]
            )
        }

        let b1 = makeBlock(recordIndex: 100, unix: 10_000)
        let _ = accumulator.ingest(b1, at: now)

        // Replay of older timestamp returns nil
        let bOld = makeBlock(recordIndex: 99, unix: 9_999)
        XCTAssertNil(accumulator.ingest(bOld, at: now.addingTimeInterval(1)))

        // Duplicate timestamp returns nil
        XCTAssertNil(accumulator.ingest(b1, at: now.addingTimeInterval(2)))
    }

    func testRealWhoop5043SanitizedType43HardwareFixtures() throws {
        // Sanitized real WHOOP 5.0 (WG50_r45, fw 50.43.1.0) Type-43 (0x2B) v21 frames:
        // recordIndex/unix anonymized (1001..1003, 1800000000..1800000002), exact sensor payloads & CRC32.
        let frames: [(rec: UInt32, unix: UInt32, ac: Int, gc: Int, firstAx: Double, firstGx: Double?, b64: String)] = [
            (
                1001, 1_800_000_000, 100, 0, -2462.0 / 4096.0, nil,
                "qgHUBAABnCArFYDpAwAAANJJa/UIBGQAZAADAGL2dvZr9jv28fXV9bX1rPXf9fb1APYH9u311/U+9kr20fXD9ZD1y/Xh9RT2NfY/9jv2G/b89fX1BPYN9iP2DvYi9h/2GfYM9ir2IvY29jT2I/Y69kn2X/Zr9mD2SvZF9l72YfZv9mj2VvZG9kn2XfZ/9oL2evZm9mH2bvZz9nL2XPZm9ob2ivZ19n72aPZi9m/2ffZ99m72YvZo9oH2h/Zt9mb2XfZk9mr2fPZ69nn2W/ZK9lf2ZfZl9m72avaS9ov2fPZw9lz2SwrGCl8LPgu4CoQKbwpOCgwKDwofCn4KlQuLCm8J6wmZCbIJ9AmyClMLgQt/C5ILkAt9CzgL9ArQCqkKmAqNCnwKfAq7CrsKxgqiCqMK2AoZCy8LNgtOCyML7ArNCucKEAs7C1sLTQsnCxgL4QrfCugK7QoYCygLEQvwCugK/AoxCz8LQgs9CzILKgsgCzcLLQsqCysLJAv/CgILBQs+C0oLVAtZCzoLEwvqCucKDwtBC2MLZwtRCzkLQQs3C1ELVws/C0ALNwv+B1AIOwjsB24HEAfCBqMGYwYoBiMGQwY6BnMGgAZoBloGIQYgBiQGKwY0Bj0GRAZOBigGLQZOBlAGgAaiBqAGggZaBiIGFAb6BR4GMgZABksGOAY3BkYGcgZzBnIGfwaCBrsGqgalBoYGXgY9BjkGQgZHBkoGbgaDBoMGiAanBqEGlQaUBnkGYQZRBj4GNQYwBlYGZQZ7BoUGXwZaBm4GXAY3BiQGDAb/BQYGCQYfBhMGLwY9BjwGLwZEBkoGVgZeBogGfAaWBmQAAAAFAgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGKOTnY="
            ),
            (
                1002, 1_800_000_001, 99, 99, -2459.0 / 4096.0, -2000.0,
                "qgHUBAABnCArFYDqAwAAAdJJa/UIBGQAYwADAGX2ZPZm9l/2WvZi9lj2UfZd9lz2S/ZL9kT2QPY59hj2FfYT9i72KPYx9lT2W/ZA9kD2MvY89k72WfZi9nr2kPax9rP2sPaf9of2jPaH9pr2jfZ99m32T/Zm9oL2oPat9qX2j/Z89on2k/aM9n/2ZfZw9nz2Y/ZZ9kf2ZvZP9k/2Y/Za9k32IfYL9iP2J/Ym9i/2LPZR9lT2a/Z99oL2mvaZ9n32jvaR9qP2m/an9pX2kvah9sP22PbN9qv2nPaI9oH2hPaW9gAARgtYC0sLSQsvCyULIgs4C00LKgsTCyELCQv/CgML+wrmCssKgApyCtgKDwvbCnQKOwpACnEKpAqrCrcKpQqvCt4KAAsDC/8KJQspC/oK5QrACq8Krwr5CkULdwuqC7oLpAuCC2gLNwsZCxILEQsYCwULBQvsCqwKbApnCmYKgAqYCrwKqQqyCuIKFQsUC0QLjwspC+4K5gqYCkwKBgr7CTIKlwrUCuYKBwsVC8cKlgqOCrEK0wryCjELKgvzCrEKkwqcCpkKAABKBi8GIgYDBvgFAAYRBhAGLgYSBhEGBQb4Be4F0QWfBWgFaAWPBasFxgX4BfQFDgY/BnoG8QYcBx0HFgcLB/cGBAc2B0wHZAdZB14HQgcwBx4HGAcGB/AG6AbXBrAGpgadBoYGeAaEBmEGYAZkBmMGZgZRBk4GPwYnBvkF+gX3BeUFpwVnBUQFOwWSBdkF5QUDBi0GdgaHBowGvwbeBjMHnQcWCEgISggqCPcHugeLB3IHgQd6B2gHRAc5ByoHCgcLB+0G8QYAAGQAYwAFAgAAAAAAAACAAIAAgM//2//o/wAAFwAcABAAAQD8//H/5//n/+r/2f+0/9P/7f/L/5n/XP9P/2D/fv+O/6T/vv/u/yIARABOADYAIQAJANv/t/+N/3//i/+i/8P/4/8FABYAFQAIAPf/7//o/+n/7v/x//b/AQAOAAoAAAD6//b/+P8DAAIABQAdAFQAdgCRAHUAZQApACoAXABRAE8ANgA8AGEAXABRAFYARQAvAA0ABAD//yUAUgBZAFYARwAtABQA6v/H/7f/sP+z/wAAAIAAgACAIAAXABEAEAAIAAMAAQABAP7/9f/q/9f/xv+w/6X/qf+U/4P/gv+T/6T/pf+X/43/g/+B/4j/lP+U/6T/uv/W/+T/9/8JAAcADQAWACUAKwAoACoAJwAsADkARQBGAD8AMwAlAB4AHgATAAwAEQAZABAA+f/s/+r/1//E/8T/xf+y/33/Vv8l/w3/4v7A/qL+if6X/pn+n/6w/tH+8P4H/wz/HP8m/z7/Tv9Y/1D/Rf9L/2T/eP+N/5z/o/+n/6X/AAAAgACAAIDU/9j/1//a/93/4f/h/9z/2f/P/8f/xf+9/8n/xv/G/8f/4//w/wYACQAMAAkACgATAA0ABgD//wIAAwAEAA0AGgAtAEMAVgBsAIQAfgCIAH0AZgBSADQAFgD//+7/6v/k/+L/4v/a/9X/x//E/77/uv/B/73/uf+w/6T/kP+F/4P/jP+D/4P/Xf+A/6H/qv+3/6v/vP/R/9f/1f/Y/9n/0f/P/8//wP/O/9n/7f/6//3/CQAEAPv/AQAOACEAMgAAAD3kPmQ="
            ),
            (
                1003, 1_800_000_002, 100, 100, -2389.0 / 4096.0, -93.0 * (2000.0 / 32768.0),
                "qgHUBAABnCArFYDrAwAAAtJJa/UIBGQAZAADAKv2t/bN9tv25fbO9tn2x/bJ9sX28fYR9wn3CPcU9y73MPcY9/P2/vYG9xD3HPcU9wf3//b19tL2zPbj9ub2Aff49sD2kfZP9hX2CvYX9nD2wfbn9tj2wfbW9gH32PbQ9hH3Jfdc97H3w/e99+b3JPi69wj3tvY89234Ofl0+d34fPi39x73DvdM91H3lve896/3hvdI9732XfYV9iP2RPZf9oT2bfZd9vf14vUu9lr2hvZ/9mP2Fvbl9cv16vUb9ln2T/ZM9kv2sAq7Cs8K3wrECqwKlwqPCnkKeQq4Ct4K5grTCrkKzQreCr4KtgrFCt8K/woTC+wKxwrJCrwKdQpHCi0KKgpkCqEK/QpOC18LFguaCooKGgt4C4sLeAtkC+QKcgndCL8JLQt5DPcMOgs8CpEHiQbXByYK4QsGDEMMcAxbCyQKkgmkCO4HgQhNCFwHxgYHB5YHFQjQB2wHCgffBroG1AaYBqkGvgZ2BkMGYQYpB7QHlghZCTUJnAjiB0gHIQeUBwAI6AdLB6UGpQYJBy4HSAeHB4oHlgeCB24HbQeUB9AH3QcXCE0IUAhVCFAIXQhXCF0IVwg9CCcIEQjkB8EHtgeeB4AHqAe7B8YHjAc9B9IGKQaoBUMFXwV9Bd4FUQagBuYGIAe4ByIIoAgtCXIJaQvhCjMKXQqCC2UMWQzRCzELNQtHCzcLKQv9CugKCQsfCyULRwt9C0oLJgvBCmwKDgqsCYEJnwk8CR4J6whFCBsILgjQCDMJjgnTCc8JkQlhCc8JCwoCCisK7QlQCfgIywhECWQAZAAFAgAAAAAAAKP/h/9e/z7/H/8i/0H/c/+w/+H//v8RAAcACQAIABEAFAAgAC4AOQA6ADMAJAAdABIAEAATACIAPgBZAG0AXgBJAAAAwv+c/8D/4v80AHsA4AAGAeAAewAIADEAawBqAEEAd/9B/y7/3P2x/fb9R/+2/y//WP4P/Vv8zPtH+9r6s/pL+jj6JfrX+WX5+vhg+OL3Zvfd9mD2Eva29Xr1d/WN9fP1WvaA9mz2f/bK9tn2+fZQ97f3CviB+PX4kfkb+pT6BPtv+4v7qf+a/5X/mP+V/5j/pv+h/6z/sf+u/6//v//E/7z/uv/A/8z/2P/i/+n/8v8GACEAMwA9AEgATABFAEQAIQABAOz/2f+8/7D/mf9g/wD/ov5x/m/+WP5P/gL+HP48/gf+Af5F/oj+0v6n/t7+fv+7////cgB0ANr/1v9ZAEcBbQJBA7ADVgRRBG0EegR7BJ0EzQQRBU8FZgU9BfQEegQ0BCIEMgRPBGgEVwT2A4EDSAMqAyIDMQM7A/sCcQLTAW4BOwEbAeUAcQBBAEoATABKAE8ATABFAFIAPgA5AD8ASgBHAEAAMQAiABoABQAGAAYACgAKAAcAAwD9/wIA/v/z/+3/AQALAP///v/u/9L/t/+S/2T/Uv8x/w//BP8N/xv/Hf89/yr/+v7X/vD+PP+b/yoArQCUAFgAPQAlADYAIADy/9z/yv+k/8P/DwAGAEAA9QCkAQACUQKlAvICQwOEA8EDBARJBIoExgQOBVsFrQUHBh4GMQZDBjsGJAYFBuQFvAWVBU8F9wSuBHoEUgQZBGS1ZcI="
            ),
        ]

        var totalAccel = 0
        var totalGyro = 0
        for item in frames {
            let raw = try XCTUnwrap(Data(base64Encoded: item.b64)).map { $0 }
            let reassembler = FrameReassembler()
            XCTAssertTrue(reassembler.feed(Array(raw.prefix(40))).isEmpty)
            let inner = try XCTUnwrap(reassembler.feed(Array(raw.dropFirst(40))).first)
            XCTAssertEqual(reassembler.droppedBytes, 0)
            XCTAssertEqual(reassembler.badFrames, 0)
            let decoded = try XCTUnwrap(Gen5IMUBuffer.decode(inner))
            XCTAssertEqual(decoded.version, 21)
            XCTAssertEqual(decoded.recordIndex, item.rec)
            XCTAssertEqual(decoded.unix, item.unix)
            XCTAssertEqual(decoded.rawSubsecond, 2293)
            XCTAssertEqual(decoded.timestampSeconds, Double(item.unix) + 2293.0 / 32_768.0, accuracy: 1e-9)
            XCTAssertEqual(decoded.sampleTimestamp(at: 1), decoded.timestampSeconds + 0.01, accuracy: 1e-9)
            XCTAssertEqual(decoded.accelerationG[0].count, item.ac)
            XCTAssertEqual(decoded.angularVelocityDPS[0].count, item.gc)
            XCTAssertEqual(decoded.accelerationG[0][0], item.firstAx, accuracy: 1e-12)
            if let expectedGx = item.firstGx {
                XCTAssertEqual(decoded.angularVelocityDPS[0][0], expectedGx, accuracy: 1e-9)
            }
            for i in 0..<item.ac {
                let x = decoded.accelerationG[0][i]
                let y = decoded.accelerationG[1][i]
                let z = decoded.accelerationG[2][i]
                let mag = sqrt(x * x + y * y + z * z)
                XCTAssertGreaterThan(mag, 0.85)
                XCTAssertLessThan(mag, 1.25)
            }
            totalAccel += item.ac
            totalGyro += item.gc
        }
        XCTAssertEqual(totalAccel, 299)
        XCTAssertEqual(totalGyro, 199)
    }

    func testDecodeWithReasonInstrumentsRejectionsAndCrossTypeRoutes() throws {
        var bytes = [UInt8](repeating: 0, count: 1232)
        bytes[0] = 0x33
        XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(bytes).reason, "v21_wrong_packet_type_0x33")
        bytes[0] = 0x34
        XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(bytes).reason, "v21_wrong_packet_type_0x34")
        XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(Array(bytes.dropLast())).reason, "v21_wrong_packet_type_0x34")

        bytes[0] = 0x2B
        XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(Array(bytes.dropLast())).reason, "v21_bad_length_1231")
        XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(bytes).reason, "v21_wrong_revision_0")
        bytes[1] = 21
        XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(bytes).reason, "v21_both_counts_zero")

        bytes[16] = 101; bytes[622] = 1
        XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(bytes).reason, "v21_accel_count_gt_100_101")
        bytes[16] = 1; bytes[622] = 101
        XCTAssertEqual(Gen5IMUBuffer.decodeWithReason(bytes).reason, "v21_gyro_count_gt_100_101")

        bytes[16] = 100; bytes[622] = 0
        let startup = Gen5IMUBuffer.decodeWithReason(bytes)
        XCTAssertNotNil(startup.record)
        XCTAssertNil(startup.reason)
    }
}
