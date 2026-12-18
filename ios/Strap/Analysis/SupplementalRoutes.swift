import Foundation

/// Routes with distinct framing/clock semantics. Reuse strict decoders;
/// preserve raw words for dedicated IMU until physical units are verified.
enum SupplementalRoutes {
    struct Record {
        let ordinal: Int
        let bytes: [UInt8]
    }

    static func accepts(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 4 else { return false }
        switch bytes[0] {
        case 0x2b, 0x33, 0x34: return true
        case 0x28: return bytes.count == 1932 && bytes[1] == 10
        default: return false
        }
    }

    struct Summary: Codable, Equatable, Sendable {
        var observedByType: [Int: Int] = [:]
        var decodedByType: [Int: Int] = [:]
        var rawIMUCandidates = 0
        // Separate the binary-backed revision-one geometry from the legacy
        // candidate and do not mix uncalibrated spans across range settings.
        var app583IMUFrames: Int? = nil
        var app583SignedAccelSamplesPerAxis: Int? = nil
        var app583SignedGyroSamplesPerAxis: Int? = nil
        var app583SampleRateWords: [Int: Int]? = nil
        // Device epoch extrema are observed timestamps, not continuity or ACK.
        var app583FirstObservedTimestamp: Double? = nil
        var app583LastObservedTimestamp: Double? = nil
        var app583AccelRangeWords: [Int: Int]? = nil
        var app583GyroRangeWords: [Int: Int]? = nil
        var accelerationSamplesPerAxis = 0
        var gyroSamplesPerAxis = 0
        var ecgSamples = 0
        var ecgLeadPairs = 0
        var ecgStatusFrames = 0
        var ecgContactFrames = 0
        var ecgUnreadableFrames = 0
        var ecgQualityCodes: [Int: Int] = [:]
        var ecgNativeVariabilityWord = ArchivedSensorResearch.RangeSummary()
        var rawAccelerationWordSpan = ArchivedSensorResearch.RangeSummary()
        var rawGyroWordSpan = ArchivedSensorResearch.RangeSummary()
        var accelerationVariationG = ArchivedSensorResearch.RangeSummary()
        var angularSpeedDPS = ArchivedSensorResearch.RangeSummary()
        var opaqueRecords = 0
        var conflictingOrdinals = 0
        var complete = true

        private mutating func status(_ status: NativeECGStatus?) {
            guard let status else { return }
            ecgStatusFrames += 1
            if status.presence { ecgContactFrames += 1 }
            if status.unreadable != 0 { ecgUnreadableFrames += 1 }
            ecgQualityCodes[status.quality, default: 0] += 1
            ecgNativeVariabilityWord.add(status.variabilityRaw.map(Double.init))
        }

        mutating func observe(_ b: [UInt8]) {
            guard SupplementalRoutes.accepts(b) else { return }
            let type = Int(b[0])
            observedByType[type, default: 0] += 1
            let dedicated = DedicatedIMURawRecord.decodeVerifiedInner(b)
            if let imu = dedicated?.revisionOne {
                app583IMUFrames = (app583IMUFrames ?? 0) + 1
                app583FirstObservedTimestamp = min(app583FirstObservedTimestamp ?? imu.timestampSeconds, imu.timestampSeconds)
                app583LastObservedTimestamp = max(app583LastObservedTimestamp ?? imu.timestampSeconds, imu.timestampSeconds)
                app583SignedAccelSamplesPerAxis = (app583SignedAccelSamplesPerAxis ?? 0) + (imu.acceleration.first?.count ?? 0)
                app583SignedGyroSamplesPerAxis = (app583SignedGyroSamplesPerAxis ?? 0) + (imu.gyroscope.first?.count ?? 0)
                var rates = app583SampleRateWords ?? [:]
                rates[Int(imu.sampleRateRaw), default: 0] += 1
                app583SampleRateWords = rates
                var accelRanges = app583AccelRangeWords ?? [:]
                accelRanges[Int(imu.accelerationRangeRaw), default: 0] += 1
                app583AccelRangeWords = accelRanges
                var gyroRanges = app583GyroRangeWords ?? [:]
                gyroRanges[Int(imu.gyroRangeRaw), default: 0] += 1
                app583GyroRangeWords = gyroRanges
            } else if let raw = dedicated {
                accelerationSamplesPerAxis += raw.accelerometer.first?.count ?? 0
                gyroSamplesPerAxis += raw.gyroscope.first?.count ?? 0
                for a in raw.accelerometer {
                    if a.count > 1, let lo = a.min(), let hi = a.max() { rawAccelerationWordSpan.add(Double(hi) - Double(lo)) }
                }
                for g in raw.gyroscope {
                    if g.count > 1, let lo = g.min(), let hi = g.max() { rawGyroWordSpan.add(Double(hi) - Double(lo)) }
                }
            } else if let imu = Gen5IMUBuffer.decode(b), imu.version == 21, imu.rawSubsecond < 32768 {
                accelerationSamplesPerAxis += imu.accelerationG.first?.count ?? 0
                gyroSamplesPerAxis += imu.angularVelocityDPS.first?.count ?? 0
                if let features = imu.blockFeatures {
                    accelerationVariationG.add(features.magnitudeVariationG)
                    angularSpeedDPS.add(features.meanAngularSpeedDPS)
                }
            } else if let ecg = MGRawECGPacket.decodeVerifiedInner(b) {
                ecgSamples += ecg.samples.count
                ecgLeadPairs += min(ecg.leadI.count, ecg.leadQ.count)
                status(ecg.status)
            } else if let ecg = MGEcgPacket.decodeVerifiedInner(b) {
                ecgSamples += ecg.samples.count
                status(ecg.status)
            } else if let raw = Gen5R10RawCandidate.decodeVerifiedInner(b) {
                rawIMUCandidates += 1
                accelerationSamplesPerAxis += raw.accelerometer.first?.count ?? 0
                gyroSamplesPerAxis += raw.gyroscope.first?.count ?? 0
                for a in raw.accelerometer {
                    if a.count > 1, let lo = a.min(), let hi = a.max() { rawAccelerationWordSpan.add(Double(hi) - Double(lo)) }
                }
                for g in raw.gyroscope {
                    if g.count > 1, let lo = g.min(), let hi = g.max() { rawGyroWordSpan.add(Double(hi) - Double(lo)) }
                }
                // R10 remains a layout candidate, not a qualified decoder.
                return
            } else {
                opaqueRecords += 1
                return
            }
            decodedByType[type, default: 0] += 1
        }
    }

    static func summarize(database: HistoryDatabase, limit: Int = 250_000,
                          shouldContinue: () -> Bool = { true }) throws -> Summary {
        var result = Summary()
        var previousSource: String?
        var previousOrdinal: Int?
        var pending: [UInt8]?
        var conflict = false
        var count = 0
        func finish() {
            if conflict { result.conflictingOrdinals += 1 }
            else if let pending { result.observe(pending) }
        }
        let complete = try database.visitSupplementalRoutes { source, ordinal, bytes in
            guard shouldContinue(), count < max(1, limit) else { return false }
            count += 1
            if source == previousSource && ordinal == previousOrdinal {
                if pending != bytes { conflict = true }
            } else {
                finish()
                previousSource = source
                previousOrdinal = ordinal
                pending = bytes
                conflict = false
            }
            return true
        }
        if complete { finish() }
        result.complete = complete
        return result
    }
}
