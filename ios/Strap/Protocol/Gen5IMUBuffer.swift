import Foundation

/// Shape identified from OpenStrap protocol facts (fbadb5b, gen5_records.dart).
/// Motion diagnostics only: no HR, RR, wear, sleep-stage or oxygen interpretation.
struct Gen5IMUBuffer: Equatable {
    let version: UInt8
    let recordIndex: UInt32
    let unix: UInt32
    let rawSubsecond: UInt16
    let accelerationG: [[Double]]
    let angularVelocityDPS: [[Double]]
    // Metadata is diagnostic only. Existing scales and acceptance gates stay fixed.
    var rawMetadata: RawMetadata? = nil

    var timestampSeconds: Double {
        Double(unix) + Double(rawSubsecond) / 32_768.0
    }

    func sampleTimestamp(at index: Int) -> Double {
        timestampSeconds + Double(index) / 100.0
    }

    struct RawMetadata: Equatable {
        // Offsets verified against WHOOP 5.83.0 RawDataPacketRev21 (__swift5_fieldmd @ 0x10ace6998)
        // and physical WHOOP 5.0 (50.43.1.0) captures. Existing sample scales remain fixed
        // until the firmware range-enum table is independently verified.
        let accelPrefix: [UInt8] // inner 13..<20
        let gyroPrefix: [UInt8] // inner 620..<632

        var imuPeripheral: UInt8? { accelPrefix.first }
        var accelODRHz: UInt16? {
            guard accelPrefix.count >= 3 else { return nil }
            return UInt16(accelPrefix[1]) | (UInt16(accelPrefix[2]) << 8)
        }
        var accelCountRaw: UInt16? {
            guard accelPrefix.count >= 5 else { return nil }
            return UInt16(accelPrefix[3]) | (UInt16(accelPrefix[4]) << 8)
        }
        var accelRangeRaw: UInt8? { accelPrefix.count >= 6 ? accelPrefix[5] : nil }
        var accelFlagsRaw: UInt8? { accelPrefix.count >= 7 ? accelPrefix[6] : nil }

        var gyroODRHz: UInt16? {
            guard gyroPrefix.count >= 2 else { return nil }
            return UInt16(gyroPrefix[0]) | (UInt16(gyroPrefix[1]) << 8)
        }
        var gyroCountRaw: UInt16? {
            guard gyroPrefix.count >= 4 else { return nil }
            return UInt16(gyroPrefix[2]) | (UInt16(gyroPrefix[3]) << 8)
        }
        var gyroRangeRaw: UInt8? { gyroPrefix.count >= 5 ? gyroPrefix[4] : nil }
        var gyroFlagsRaw: UInt8? { gyroPrefix.count >= 6 ? gyroPrefix[5] : nil }
        /// Legacy name: the examined writer zeroes these six bytes.
        /// Nonzero values remain raw, never a second bias correction.
        var gyroBiasRaw: (x: Int16, y: Int16, z: Int16)? {
            guard gyroPrefix.count >= 12 else { return nil }
            func i16(_ offset: Int) -> Int16 {
                Int16(bitPattern: UInt16(gyroPrefix[offset]) | (UInt16(gyroPrefix[offset + 1]) << 8))
            }
            return (i16(6), i16(8), i16(10))
        }

        /// Fixed fields of writer 0x4f694; not physical calibration or provenance.
        var writerFixedFieldsMatch: Bool? {
            guard accelPrefix.count == 7, gyroPrefix.count == 12 else { return nil }
            return imuPeripheral == 4 && accelODRHz == 100 && accelRangeRaw == 3
                && gyroODRHz == 100 && gyroRangeRaw == 5
                && gyroPrefix[6..<12].allSatisfy { $0 == 0 }
        }

        var summary: String {
            func hex(_ bytes: [UInt8]) -> String {
                bytes.map { String(format: "%02X", Int($0)) }.joined(separator: " ")
            }
            return "A[13–19] " + hex(accelPrefix) + " · G[620–631] " + hex(gyroPrefix)
        }
    }

    /// Count declared accelerometer vectors containing either signed-Int16 rail.
    /// Exact under the existing binary-rational decoder scale; no new calibration.
    /// Nil means absent or malformed data, not measured zero clipping.
    var accelRailSampleCount: Int? {
        let axes = accelerationG
        let lower = Double(Int16.min) / 4096.0
        let upper = Double(Int16.max) / 4096.0
        guard axes.count == 3, let count = axes.first?.count,
              (1...100).contains(count),
              axes.allSatisfy({ $0.count == count && $0.allSatisfy { (lower...upper).contains($0) } }) else { return nil }
        return (0..<count).filter { i in
            axes.contains { axis in axis[i] == lower || axis[i] == upper }
        }.count
    }

    /// Nominal timing qualification for the research cadence window only.
    /// A full array is not proof of 100 Hz acquisition. Require the observed
    /// metadata layout and raw rate/count fields; unknown metadata stays raw.
    var hasNominal100HzRhythmEvidence: Bool {
        guard version == 21, rawSubsecond < 32768,
              let metadata = rawMetadata, metadata.accelPrefix.count == 7,
              metadata.accelODRHz == 100, metadata.accelCountRaw == 100,
              accelerationG.first?.count == 100 else { return false }
        return accelRailSampleCount == 0
    }

    /// Independent dense gyroscope qualification. Raw range and bias fields
    /// are retained; no new scale or bias correction is inferred from them.
    var hasNominal100HzGyroEvidence: Bool {
        guard version == 21, rawSubsecond < 32768,
              let metadata = rawMetadata, metadata.gyroPrefix.count == 12,
              metadata.gyroODRHz == 100, metadata.gyroCountRaw == 100,
              angularVelocityDPS.first?.count == 100,
              gyroRailSampleCount == 0 else { return false }
        let lower = -2000.0
        let upper = Double(Int16.max) * (2000.0 / 32768.0)
        return angularVelocityDPS.allSatisfy { axis in
            axis.allSatisfy { (lower...upper).contains($0) }
        }
    }

    /// Count declared gyro vectors containing either signed-Int16 rail.
    /// Both values are exact in the decoder's existing binary-rational scale.
    /// Nil means absent, malformed or nonfinite data, never measured zero.
    /// A rail may be clipping or a warm-up sentinel; do not infer its cause.
    var gyroRailSampleCount: Int? {
        let axes = angularVelocityDPS
        guard axes.count == 3, let count = axes.first?.count,
              (1...100).contains(count),
              axes.allSatisfy({ $0.count == count && $0.allSatisfy { $0.isFinite } }) else { return nil }
        let negativeRail = -2000.0
        let positiveRail = Double(Int16.max) * (2000.0 / 32768.0)
        return (0..<count).filter { i in
            axes.contains { axis in axis[i] == negativeRail || axis[i] == positiveRail }
        }.count
    }

    struct AccelerationFeatures: Codable, Equatable {
        let magnitudeVariationG: Double
        let adjacentMagnitudeChangeRMSG: Double?
    }

    struct BlockFeatures: Equatable {
        let magnitudeVariationG: Double
        let adjacentMagnitudeChangeRMSG: Double?
        let meanAngularSpeedDPS: Double
    }

    private static func magnitudes(_ axes: [[Double]]) -> [Double]? {
        guard axes.count == 3, let n = axes.first?.count, n > 0,
              axes.allSatisfy({ $0.count == n && $0.allSatisfy { $0.isFinite } }) else { return nil }
        var result: [Double] = []
        result.reserveCapacity(n)
        for i in 0..<n {
            let x = axes[0][i]
            let y = axes[1][i]
            let z = axes[2][i]
            let xy = x * x + y * y
            result.append(sqrt(xy + z * z))
        }
        return result
    }

    // Keep legacy combined-feature arithmetic unchanged. The independent
    // path below applies its own raw accelerometer quality qualification.
    private var rawAccelerationFeatures: AccelerationFeatures? {
        guard let a = Self.magnitudes(accelerationG) else { return nil }
        let mean = a.reduce(0, +) / Double(a.count)
        var squaredDeviation = 0.0
        for value in a {
            let delta = value - mean
            squaredDeviation += delta * delta
        }
        let variation = sqrt(squaredDeviation / Double(a.count))
        let changes = zip(a.dropFirst(), a).map { pair in
            let d = pair.0 - pair.1
            return d * d
        }
        let adjacent = changes.isEmpty ? nil : sqrt(changes.reduce(0, +) / Double(changes.count))
        return AccelerationFeatures(magnitudeVariationG: variation, adjacentMagnitudeChangeRMSG: adjacent)
    }

    /// Per-block acceleration evidence independent of gyro warmup/rails.
    /// A missing, clipped or single-sample block cannot establish variation.
    var accelerationFeatures: AccelerationFeatures? {
        guard (accelerationG.first?.count ?? 0) > 1, accelRailSampleCount == 0 else { return nil }
        return rawAccelerationFeatures
    }

    /// Legacy combined diagnostic; still requires both streams.
    var blockFeatures: BlockFeatures? {
        guard let a = rawAccelerationFeatures, let g = Self.magnitudes(angularVelocityDPS) else { return nil }
        return BlockFeatures(magnitudeVariationG: a.magnitudeVariationG,
                             adjacentMagnitudeChangeRMSG: a.adjacentMagnitudeChangeRMSG,
                             meanAngularSpeedDPS: g.reduce(0, +) / Double(g.count))
    }

    static func decodeWithReason(_ bytes: [UInt8]) -> (record: Gen5IMUBuffer?, reason: String?) {
        // Only packet routes verified by the reference. Type 0x33/0x34 have
        // separate array-span framing and must not be forced into R21.
        guard let pkt = bytes.first, pkt == 0x2F || pkt == 0x2B else {
            let hex = bytes.first.map { String(format: "0x%02X", $0) } ?? "empty"
            return (nil, "v21_wrong_packet_type_\(hex)")
        }
        guard bytes.count == 1232 else {
            return (nil, "v21_bad_length_\(bytes.count)")
        }
        // Same length/count positions are not proof of revision identity.
        // Physical historical and live R21 use selector 21.
        guard bytes[1] == 21 else {
            return (nil, "v21_wrong_revision_\(bytes[1])")
        }
        func word(_ offset: Int) -> UInt16 { UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8 }
        func dword(_ offset: Int) -> UInt32 { UInt32(word(offset)) | UInt32(word(offset + 2)) << 16 }
        let accelCount = Int(word(16)), gyroCount = Int(word(622))
        // Real WHOOP 5.0 firmware (50.43.1.0) startup frames can carry accel=100, gyro=0
        // before gyroscope warmup completes. Accept 0...100 per block if at least one block is populated.
        guard (0...100).contains(accelCount) else {
            return (nil, "v21_accel_count_gt_100_\(accelCount)")
        }
        guard (0...100).contains(gyroCount) else {
            return (nil, "v21_gyro_count_gt_100_\(gyroCount)")
        }
        guard accelCount > 0 || gyroCount > 0 else {
            return (nil, "v21_both_counts_zero")
        }
        func axes(_ offsets: [Int], count: Int, scale: Double) -> [[Double]] {
            offsets.map { offset in
                (0..<count).map { index in Double(Int16(bitPattern: word(offset + index * 2))) * scale }
            }
        }
        let rec = Gen5IMUBuffer(
            version: bytes[1], recordIndex: dword(3), unix: dword(7),
            rawSubsecond: word(11), accelerationG: axes([20, 220, 420], count: accelCount, scale: 1.0 / 4096),
            angularVelocityDPS: axes([632, 832, 1032], count: gyroCount, scale: 2000.0 / 32768),
            rawMetadata: RawMetadata(accelPrefix: Array(bytes[13..<20]), gyroPrefix: Array(bytes[620..<632]))
        )
        return (rec, nil)
    }

    static func decode(_ bytes: [UInt8]) -> Gen5IMUBuffer? {
        decodeWithReason(bytes).record
    }
}


/// Bounded, historical rhythm candidate. Full 100 Hz blocks only, no inferred
/// missing samples; no physiological or step-count consumer. The 6-second
/// window and correlation threshold are provisional research settings.
struct IMURhythmWindow: Equatable {
    struct Candidate: Equatable {
        let endUnix: UInt32
        let frequencyHz: Double
        let correlation: Double
    }

    private var blocks: [Gen5IMUBuffer] = []
    private(set) var candidate: Candidate?

    mutating func ingest(_ record: Gen5IMUBuffer) {
        guard record.hasNominal100HzRhythmEvidence else {
            blocks.removeAll()
            candidate = nil
            return
        }
        if let last = blocks.last {
            // Older/replayed seconds cannot advance a continuous window.
            if record.unix <= last.unix { return }
            if UInt64(record.unix) != UInt64(last.unix) + 1 ||
                record.rawSubsecond != last.rawSubsecond ||
                record.recordIndex != last.recordIndex &+ 1 ||
                record.rawMetadata?.accelPrefix != last.rawMetadata?.accelPrefix {
                blocks.removeAll()
                candidate = nil
            }
        }
        blocks.append(record)
        guard blocks.count == 6 else { return }
        defer { blocks = [record] }
        var magnitudes: [Double] = []
        for block in blocks {
            for j in 0..<100 {
                let x = block.accelerationG[0][j]
                let y = block.accelerationG[1][j]
                let z = block.accelerationG[2][j]
                let xy = x * x + y * y
                magnitudes.append(sqrt(xy + z * z))
            }
        }
        let mean = magnitudes.reduce(0, +) / Double(magnitudes.count)
        let centered = magnitudes.map { $0 - mean }
        let energy = centered.reduce(0.0) { $0 + $1 * $1 }
        guard energy > 1e-9 else { candidate = nil; return }
        // 29...83 samples corresponds approximately to 1.2...3.5 Hz.
        var correlations: [Double] = []
        for lag in 28...84 {
            var cross = 0.0
            for j in lag..<centered.count { cross += centered[j] * centered[j - lag] }
            correlations.append(cross / energy)
        }
        var bestIndex: Int?
        for j in 1..<(correlations.count - 1) {
            guard correlations[j] >= 0.2,
                  correlations[j] > correlations[j - 1],
                  correlations[j] >= correlations[j + 1] else { continue }
            if bestIndex.map({ correlations[j] > correlations[$0] }) ?? true { bestIndex = j }
        }
        guard let bestIndex else { candidate = nil; return }
        candidate = Candidate(endUnix: record.unix, frequencyHz: 100.0 / Double(28 + bestIndex),
                              correlation: correlations[bestIndex])
    }
}


/// Dedicated Type 51/52 decoder. Revision one uses the 5.83.0 binary-backed
/// header and signed samples; other revisions retain the pre-existing raw
/// candidate path. Physical scaling and sensor-clock calibration are unverified.
struct DedicatedIMURawRecord: Equatable {
    let packetType: UInt8
    let accelerometer: [[UInt16]]
    let gyroscope: [[UInt16]]
    let alignmentBytes: [UInt8]
    /// Revision-one metadata and signed sample codes from the 24-byte
    /// ValueBlueprint. The original u16 views preserve wire compatibility.
    let revisionOne: App583DedicatedIMUEvidence?

    static func decodeVerifiedInner(_ bytes: [UInt8]) -> Self? {
        guard bytes.count >= 20, bytes.count <= 65_520,
              bytes[0] == 51 || bytes[0] == 52 else { return nil }
        if bytes[1] == 1 {
            // One ingress for live BandLink and archive consumers. A malformed
            // revision-one packet must never fall through to legacy offsets.
            guard let packet = App583DedicatedIMUEvidence.decodeVerifiedInner(bytes) else { return nil }
            return Self(packetType: packet.packetType,
                        accelerometer: packet.acceleration.map { $0.map { UInt16(bitPattern: $0) } },
                        gyroscope: packet.gyroscope.map { $0.map { UInt16(bitPattern: $0) } },
                        alignmentBytes: packet.padding, revisionOne: packet)
        }
        func word(_ index: Int) -> UInt16 {
            UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
        }
        // Complete-frame offsets 24/26/28 -> inner 16/18/20.
        let a = Int(word(16)), g = Int(word(18))
        guard a > 0 || g > 0 else { return nil }
        let payloadWordBytes = bytes.count - 20
        guard a <= payloadWordBytes / 6, g <= (payloadWordBytes - 6 * a) / 6 else { return nil }
        let gyroStart = 20 + 6 * a
        let end = gyroStart + 6 * g
        let aligned = (end + 3) / 4 * 4
        guard aligned == bytes.count else { return nil }
        func axes(_ start: Int, _ count: Int) -> [[UInt16]] {
            (0..<3).map { axis in
                (0..<count).map { j in word(start + 2 * (axis * count + j)) }
            }
        }
        return Self(packetType: bytes[0], accelerometer: axes(20, a),
                    gyroscope: axes(gyroStart, g), alignmentBytes: Array(bytes[end..<aligned]),
                    revisionOne: nil)
    }

    /// Validate full Gen5 Puffin wire framing (CRC16 + CRC32) before slicing offset 28+.
    static func decodeVerifiedFrame(_ frame: [UInt8]) -> Self? {
        guard let inner = Gen5Frame.parse(frame) else { return nil }
        return decodeVerifiedInner(inner)
    }
}


/// WHOOP iOS 5.83.0 build 805928 IMUPacket.ValueBlueprint structural
/// layout. Keep distinct from the historical 20-byte candidate until
/// retained hardware packets establish which route/revision uses it.
/// Unscaled signed sensor codes and Unix timestamp; no physiological score input.
struct App583DedicatedIMUEvidence: Equatable {
    let packetType: UInt8
    let revision: UInt8
    let flags: UInt8
    let reserved: UInt8
    let epochSecondsRaw: UInt32
    let epochSubsecondsRaw: UInt16
    let metricSequence: UInt32
    let subSequence: UInt16
    let accelerationRangeRaw: UInt8
    let gyroRangeRaw: UInt8
    let sampleRateRaw: UInt16
    let acceleration: [[Int16]]
    let gyroscope: [[Int16]]
    let padding: [UInt8]

    /// WHOOP 5.83.0 EpochWith16BitSubseconds converts the stored word
    /// using a Q15 divisor and Foundation.Date(timeIntervalSince1970:).
    /// Preserve the full wire word, including a fractional carry >= 1.
    /// This is device time, never the phone's BLE receipt time.
    var timestampSeconds: Double {
        Double(epochSecondsRaw) + Double(epochSubsecondsRaw) / 32768.0
    }

    /// Explicit research decoder. Caller supplies a CRC-verified inner
    /// frame. The app parser requires packet revision 1. Hardware replay remains required.
    static func decodeVerifiedInner(_ b: [UInt8]) -> Self? {
        guard b.count >= 24, b.count <= 65_520, b[1] == 1,
              b[0] == 51 || b[0] == 52 else { return nil }
        func u16(_ i: Int) -> UInt16 {
            UInt16(b[i]) | UInt16(b[i + 1]) << 8
        }
        func u32(_ i: Int) -> UInt32 {
            UInt32(u16(i)) | UInt32(u16(i + 2)) << 16
        }
        let a = Int(u16(20)), g = Int(u16(22))
        guard a > 0 || g > 0 else { return nil }
        let capacity = b.count - 24
        guard a <= capacity / 6, g <= (capacity - 6 * a) / 6 else { return nil }
        let gyroStart = 24 + 6 * a
        let end = gyroStart + 6 * g
        guard (end + 3) / 4 * 4 == b.count,
              b[end..<b.count].allSatisfy({ $0 == 0 }) else { return nil }
        func axes(_ start: Int, _ count: Int) -> [[Int16]] {
            (0..<3).map { axis in
                (0..<count).map { i in Int16(bitPattern: u16(start + 2 * (axis * count + i))) }
            }
        }
        return Self(packetType: b[0], revision: b[1], flags: b[2], reserved: b[3],
                    epochSecondsRaw: u32(4), epochSubsecondsRaw: u16(8),
                    metricSequence: u32(10), subSequence: u16(14),
                    accelerationRangeRaw: b[16], gyroRangeRaw: b[17], sampleRateRaw: u16(18),
                    acceleration: axes(24, a), gyroscope: axes(gyroStart, g),
                    padding: Array(b[end..<b.count]))
    }

    static func decodeVerifiedFrame(_ frame: [UInt8]) -> Self? {
        guard let inner = Gen5Frame.parse(frame) else { return nil }
        return decodeVerifiedInner(inner)
    }
}


/// Compact per-second observations for comparing native motion with the
/// existing classifiers. A dense accelerometer buffer is required; gyro
/// qualification is independent. The angle is a GGIR-inspired proxy, not
/// the GGIR classifier or evidence that the wearer was still.
struct NativeIMUClassifierEvidence: Equatable {
    struct Second: Equatable {
        let unix: Int
        let recordIndex: UInt32
        let subsecond: UInt16
        let zAngle: Double?
        let maxMagnitudeDelta: Double
        let magnitudeVariation: Double
        let meanRotation: Double?

        init?(_ record: Gen5IMUBuffer) {
            guard record.hasNominal100HzRhythmEvidence, record.accelRailSampleCount == 0,
                  let features = record.accelerationFeatures else { return nil }
            unix = Int(record.unix)
            recordIndex = record.recordIndex
            subsecond = record.rawSubsecond
            var maxDelta = 0.0
            var previous: Double?
            for index in 0..<100 {
                let x = record.accelerationG[0][index]
                let y = record.accelerationG[1][index]
                let z = record.accelerationG[2][index]
                let magnitude = sqrt(x*x + y*y + z*z)
                if let previous { maxDelta = max(maxDelta, abs(magnitude - previous)) }
                previous = magnitude
            }
            maxMagnitudeDelta = maxDelta
            magnitudeVariation = features.magnitudeVariationG
            meanRotation = record.hasNominal100HzGyroEvidence
                ? record.blockFeatures?.meanAngularSpeedDPS : nil
            let x = Stats.mean(record.accelerationG[0])
            let y = Stats.mean(record.accelerationG[1])
            let z = Stats.mean(record.accelerationG[2])
            let magnitude = sqrt(x*x + y*y + z*z)
            zAngle = (0.7...1.3).contains(magnitude) ? atan2(z, sqrt(x*x + y*y)) * 180 / .pi : nil
        }
    }

    struct Report: Equatable {
        let pairedSeconds: Int
        let motionComparisonSeconds: Int
        let motionMeanAbsoluteDifferenceG: Double?
        let sleepPairedSeconds: Int
        let sleepAngleWindows: Int
        let inactiveSleepWindows: Int
        let activityPairedSeconds: Int
        let activityHRAndMotionSeconds: Int
        var pairedGyroSeconds: Int = 0
    }

    // Store compact values, not high-rate arrays. Bounded per drain.
    static let maximumSeconds = 86_400
    private(set) var rows: [Int: Second] = [:]
    private var conflicts: Set<Int> = []

    mutating func ingest(_ record: Gen5IMUBuffer) {
        guard let row = Second(record), !conflicts.contains(row.unix) else { return }
        if let existing = rows[row.unix] {
            if existing != row {
                rows.removeValue(forKey: row.unix)
                conflicts.insert(row.unix)
            }
            return
        }
        guard rows.count + conflicts.count < Self.maximumSeconds else { return }
        rows[row.unix] = row
    }

    /// Merge newly decoded IMU second summaries into retained evidence,
    /// preserving conflict resolution and the 86,400-second memory cap.
    mutating func merge(_ other: NativeIMUClassifierEvidence) {
        guard !other.rows.isEmpty || !other.conflicts.isEmpty else { return }
        for conflict in other.conflicts {
            rows.removeValue(forKey: conflict)
            conflicts.insert(conflict)
        }
        for (unix, row) in other.rows where !conflicts.contains(unix) {
            if let existing = rows[unix] {
                if existing != row {
                    rows.removeValue(forKey: unix)
                    conflicts.insert(unix)
                }
                continue
            }
            guard rows.count + conflicts.count < Self.maximumSeconds else { break }
            rows[unix] = row
        }
    }

    /// The consumer uses the same final edited sleep and detected activity
    /// intervals as the published analysis. Missing/replayed data never
    /// becomes evidence for or against a classification.
    func compare(samples: [V18Sample], sleep: [SleepPeriod],
                 activities: [ActivitySession]) -> Report? {
        guard !rows.isEmpty else { return nil }
        let canonical = HistoricalCaptureRecovery.merged(samples)
        var paired = 0
        var pairedGyro = 0
        var motionErrors: [Double] = []
        var sleepPairs = 0
        var angleBuckets: [Int: [Double]] = [:]
        var activityPairs = 0
        var activityMotion = 0
        for (unix, imu) in rows {
            guard let sample = canonical[unix], sample.wearing,
                  sample.header.recordIndex == imu.recordIndex,
                  sample.header.subsecQ15 == Int(imu.subsecond) else { continue }
            paired += 1
            if imu.meanRotation != nil { pairedGyro += 1 }
            if let motion = sample.dynamicAccelG, motion.isFinite, motion >= 0 {
                motionErrors.append(abs(motion - imu.maxMagnitudeDelta))
            }
            if let period = sleep.first(where: { $0.startUnix <= unix && unix <= $0.endUnix }) {
                sleepPairs += 1
                // Only fully contained 5-minute windows; do not mix sessions.
                let start = period.startUnix + (unix - period.startUnix) / 300 * 300
                if start + 299 <= period.endUnix, let angle = imu.zAngle {
                    angleBuckets[start, default: []].append(angle)
                }
            }
            if activities.contains(where: { $0.startUnix <= unix && unix <= $0.endUnix }) {
                activityPairs += 1
                // Diagnostic evidence count only. This does not create workouts.
                if sample.heartRate >= 100, imu.maxMagnitudeDelta >= 0.03 {
                    activityMotion += 1
                }
            }
        }
        let eligible = angleBuckets.values.filter { $0.count >= 240 }
        let inactive = eligible.filter { angles in
            guard let minimum = angles.min(), let maximum = angles.max() else { return false }
            return maximum - minimum < 5
        }.count
        return Report(pairedSeconds: paired, motionComparisonSeconds: motionErrors.count,
                      motionMeanAbsoluteDifferenceG: motionErrors.isEmpty ? nil : Stats.mean(motionErrors),
                      sleepPairedSeconds: sleepPairs, sleepAngleWindows: eligible.count,
                      inactiveSleepWindows: inactive, activityPairedSeconds: activityPairs,
                      activityHRAndMotionSeconds: activityMotion, pairedGyroSeconds: pairedGyro)
    }
}


/// Ghidra-verified Maverick/Goose Rev10 layout (`_TtC20WhoopBluetoothLegacy9R10Packet`).
/// Offsets on the wire are 4-byte legacy envelope framed (e.g., HR at packet offset 0x15 = inner 17).
/// Total inner payload is 1932 bytes.
struct Gen5R10RawCandidate: Equatable {
    let packetType: UInt8
    let timestamp: UInt32
    let subsecondQ15: UInt16
    let rawHeartRate: UInt8
    let accelerometer: [[Int16]]
    let gyroscope: [[Int16]]

    static func decodeVerifiedInner(_ bytes: [UInt8]) -> Self? {
        // Match only the source's exact Gen5 payload hypothesis. Compact
        // Type-40 k10, Gen4 R10, and historical revision collisions are not it.
        guard bytes.count == 1932, bytes[1] == 10,
              bytes[0] == 0x28 || bytes[0] == 0x2B else { return nil }
        let ts = UInt32(bytes[7]) | (UInt32(bytes[8]) << 8) | (UInt32(bytes[9]) << 16) | (UInt32(bytes[10]) << 24)
        let sub = UInt16(bytes[11]) | (UInt16(bytes[12]) << 8)
        func axes(_ offsets: [Int]) -> [[Int16]] {
            offsets.map { offset in
                (0..<100).map { index in
                    let p = offset + 2 * index
                    let word = UInt16(bytes[p]) | (UInt16(bytes[p + 1]) << 8)
                    return Int16(bitPattern: word)
                }
            }
        }
        return Self(packetType: bytes[0],
                    timestamp: ts,
                    subsecondQ15: sub,
                    rawHeartRate: bytes[17],
                    accelerometer: axes([85, 285, 485]),
                    gyroscope: axes([688, 888, 1088]))
    }
}
