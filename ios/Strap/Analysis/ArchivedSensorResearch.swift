import Foundation

/// Local archive replay of already implemented research analyzers.
/// Outputs are diagnostic features, not new vital signs or stage labels.
/// Never pools optical ADC units or temporal windows across captures.
enum ArchivedSensorResearch {
    struct RangeSummary: Codable, Equatable, Sendable {
        private(set) var count = 0
        private(set) var mean: Double?
        private(set) var minimum: Double?
        private(set) var maximum: Double?

        mutating func add(_ value: Double?) {
            guard let value, value.isFinite else { return }
            count += 1
            mean = (mean ?? value) + (value - (mean ?? value)) / Double(count)
            minimum = min(minimum ?? value, value)
            maximum = max(maximum ?? value, value)
        }
    }

    struct CaptureSummary: Codable, Equatable, Sendable {
        let source: String
        let revision: Int
        var records = 0
        var decoded = 0
        var conflictingSeconds = 0
        var firstUnix: Int?
        var lastUnix: Int?
        var declaredOpticalSamples = 0
        var validOpticalSamples = 0
        var invalidOpticalSamples = 0
        var saturatedOpticalSamples = 0
        var flatlineSlots = 0
        var ambiguousOpticalWindows = 0
        var opaqueRecords = 0
        var packetLengths: [Int: Int] = [:]
        var ecgSamples = 0
        var ecgLeadPairs = 0
        var ecgContactFrames = 0
        var ecgQualityCodes: [Int: Int] = [:]
        var ecgUnreadableFrames = 0
        var ecgTerminalProgressFrames = 0
        var ecgRawCodeSpan = RangeSummary()
        var ecgSuccessiveDifferenceRaw = RangeSummary()
        var v22MotionDeltaRaw = RangeSummary()
        var v22EmbeddedClockDifferenceSeconds = RangeSummary()
        var v22TagCounts: [Int: Int] = [:]
        var v22ChannelCounts: [Int: Int] = [:]
        var accelerationSamplesPerAxis = 0
        var gyroSamplesPerAxis = 0
        var opticalWindowCodeSpan = RangeSummary()
        var accelerationVariationG = RangeSummary()
        var angularSpeedDPS = RangeSummary()
        var pulseCandidatesBPM = RangeSummary()
        var rhythmCandidatesHz = RangeSummary()
        var respiratoryCandidatesRPM = RangeSummary()
        var pulseMorphologyAmplitudeADC = RangeSummary()
        var pulseMorphologyRiseADCPerSecond = RangeSummary()
        var pulseMorphologyHalfWidthSeconds = RangeSummary()
        var pulseAttemptedWindows = 0
        var respiratoryAttemptedBursts = 0
        var morphologyBursts = 0
    }

    struct Report: Codable, Equatable, Sendable {
        let modelVersion = 2
        var captures: [CaptureSummary] = []
        var supplementalRoutes: SupplementalRoutes.Summary? = nil
        var nightVitals: NightVitalReferenceAudit.Report? = nil
        var nightVitalsUnavailableReason: String? = nil
        var scannedRecords = 0
        var complete = true
        var decodedRecords: Int { captures.reduce(0) { $0 + $1.decoded } }
        var pulseCandidates: Int { captures.reduce(0) { $0 + $1.pulseCandidatesBPM.count } }
        var respirationCandidates: Int { captures.reduce(0) { $0 + $1.respiratoryCandidatesRPM.count } }
        var motionRecords: Int { captures.reduce(0) { $0 + $1.accelerationVariationG.count } }
        var opaqueRecords: Int { captures.reduce(0) { $0 + $1.opaqueRecords } }
        var ecgSamples: Int { captures.reduce(0) { $0 + $1.ecgSamples } }

        private enum CodingKeys: String, CodingKey { case modelVersion, captures, scannedRecords, complete, supplementalRoutes, nightVitals, nightVitalsUnavailableReason }
        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard try c.decode(Int.self, forKey: .modelVersion) == modelVersion else {
                throw DecodingError.dataCorruptedError(forKey: .modelVersion, in: c, debugDescription: "Unsupported research report version")
            }
            captures = try c.decode([CaptureSummary].self, forKey: .captures)
            scannedRecords = try c.decode(Int.self, forKey: .scannedRecords)
            complete = try c.decode(Bool.self, forKey: .complete)
            supplementalRoutes = try c.decodeIfPresent(SupplementalRoutes.Summary.self, forKey: .supplementalRoutes)
            nightVitals = try c.decodeIfPresent(NightVitalReferenceAudit.Report.self, forKey: .nightVitals)
            nightVitalsUnavailableReason = try c.decodeIfPresent(String.self, forKey: .nightVitalsUnavailableReason)
        }
    }

    private struct Stream {
        var summary: CaptureSummary
        var pulse20 = V20MultiChannelPulseEvidence()
        var pulse26 = V26PulseEvidence()
        var respiration26 = V26RespiratoryEvidence()
        var rhythm21 = IMURhythmWindow()
        var previousChannel26: UInt16?
        var pending: [UInt8]?
        var pendingUnix: Int?
        var pendingConflict = false

        mutating func resetTemporal() {
            pulse20 = V20MultiChannelPulseEvidence()
            pulse26 = V26PulseEvidence()
            respiration26 = V26RespiratoryEvidence()
            rhythm21 = IMURhythmWindow()
            previousChannel26 = nil
        }

        mutating func accept(_ bytes: [UInt8], unix: Int) {
            summary.records += 1
            summary.packetLengths[bytes.count, default: 0] += 1
            summary.firstUnix = summary.firstUnix ?? unix
            summary.lastUnix = unix
            if ![20, 21, 26].contains(summary.revision) {
                // ECG and tagged V22 can contain multiple records per second.
                // Opaque revisions are counted without imposing a time grid.
                // Only the qualified one-second waveform models need conflict gating.
                analyze(bytes)
                return
            }
            if pendingUnix == unix {
                if pending != bytes { pendingConflict = true }
                return
            }
            finishSecond()
            pending = bytes
            pendingUnix = unix
        }

        mutating func finishSecond() {
            if pendingConflict {
                summary.conflictingSeconds += 1
                resetTemporal()
            } else if let bytes = pending {
                analyze(bytes)
            }
            pending = nil
            pendingUnix = nil
            pendingConflict = false
        }

        mutating func motion(_ axes: [[Double]], gyro: Bool = false) {
            guard axes.count == 3, let n = axes.first?.count, n > 0,
                  axes.allSatisfy({ $0.count == n && $0.allSatisfy { $0.isFinite } }) else { return }
            var magnitudes: [Double] = []
            magnitudes.reserveCapacity(n)
            for i in 0..<n {
                let x = axes[0][i], y = axes[1][i], z = axes[2][i]
                magnitudes.append(sqrt(x*x + y*y + z*z))
            }
            let mean = magnitudes.reduce(0, +) / Double(n)
            if gyro {
                summary.gyroSamplesPerAxis += n
                summary.angularSpeedDPS.add(mean)
            } else {
                summary.accelerationSamplesPerAxis += n
                let variance = magnitudes.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n)
                summary.accelerationVariationG.add(sqrt(variance))
            }
        }

        mutating func opticalWindow(_ codes: [Double], ambiguity: Int?) {
            let validCount = min(codes.count, max(0, ambiguity ?? codes.count))
            summary.declaredOpticalSamples += codes.count
            summary.validOpticalSamples += validCount
            summary.invalidOpticalSamples += codes.count - validCount
            if ambiguity != nil { summary.ambiguousOpticalWindows += 1 }
            // Do not compute a span from a clipped/ambiguous suffix.
            if ambiguity == nil, codes.count > 1, let lo = codes.min(), let hi = codes.max() {
                summary.opticalWindowCodeSpan.add(hi - lo)
            }
        }

        mutating func ecgStatus(_ status: NativeECGStatus?) {
            guard let status else { return }
            summary.ecgQualityCodes[status.quality, default: 0] += 1
            if status.presence { summary.ecgContactFrames += 1 }
            if status.unreadable != 0 { summary.ecgUnreadableFrames += 1 }
            if status.hasCompletedProgress { summary.ecgTerminalProgressFrames += 1 }
        }

        mutating func analyze(_ bytes: [UInt8]) {
            switch summary.revision {
            case 16:
                guard let packet = MGRawECGPacket.decodeVerifiedInner(bytes) else {
                    summary.opaqueRecords += 1; return
                }
                summary.decoded += 1
                summary.ecgSamples += packet.samples.count
                summary.ecgLeadPairs += min(packet.leadI.count, packet.leadQ.count)
                ecgStatus(packet.status)
                let codes = packet.samples.map { Double($0.code) }
                if let lo = codes.min(), let hi = codes.max(), codes.count > 1 {
                    summary.ecgRawCodeSpan.add(hi - lo)
                }
            case 17:
                guard let packet = MGEcgPacket.decodeVerifiedInner(bytes) else {
                    summary.opaqueRecords += 1; return
                }
                summary.decoded += 1
                summary.ecgSamples += packet.samples.count
                ecgStatus(packet.status)
                summary.ecgSuccessiveDifferenceRaw.add(packet.rmsSuccessiveDifference)
                if let lo = packet.samples.min(), let hi = packet.samples.max(), packet.samples.count > 1 {
                    summary.ecgRawCodeSpan.add(Double(hi) - Double(lo))
                }
            case 20:
                guard let record = Gen5V20Record.decode(bytes) else {
                    summary.opaqueRecords += 1; resetTemporal(); return
                }
                summary.decoded += 1
                var quality = Gen5V20DrainQuality()
                quality.record(record)
                summary.declaredOpticalSamples += quality.declaredSamples
                summary.validOpticalSamples += quality.validSamples
                summary.invalidOpticalSamples += quality.invalidSamples
                summary.saturatedOpticalSamples += quality.saturatedSamples
                summary.flatlineSlots += quality.flatlineSlots
                let before = pulse20.attemptedWindows
                pulse20.ingest(record)
                summary.pulseAttemptedWindows += pulse20.attemptedWindows - before
                if let candidate = pulse20.lastAccepted, candidate.endUnix == record.header.unix {
                    summary.pulseCandidatesBPM.add(candidate.bpm)
                }
            case 21:
                guard let record = Gen5IMUBuffer.decode(bytes), record.version == 21 else {
                    summary.opaqueRecords += 1; resetTemporal(); return
                }
                summary.decoded += 1
                // Acceleration remains usable if the gyro was warming up.
                motion(record.accelerationG)
                motion(record.angularVelocityDPS, gyro: true)
                rhythm21.ingest(record)
                if let candidate = rhythm21.candidate, candidate.endUnix == record.unix {
                    summary.rhythmCandidatesHz.add(candidate.frequencyHz)
                }
            case 22:
                guard let record = Gen5V22Record.decode(bytes) else {
                    summary.opaqueRecords += 1; return
                }
                summary.v22TagCounts[Int(record.tag), default: 0] += 1
                guard record.hasKnownLayout else {
                    summary.opaqueRecords += 1; return
                }
                summary.decoded += 1
                if let queued = record.queuedOptical {
                    summary.v22ChannelCounts[Int(queued.channel), default: 0] += 1
                    // Channel zero is not a retained optical channel.
                    if queued.isRetainedChannel {
                        opticalWindow(queued.sampleBits.map(Double.init), ambiguity: queued.firstAmbiguousIndex)
                    }
                } else if let fields = record.taggedFields {
                    summary.v22MotionDeltaRaw.add(fields.motionDeltaRaw)
                    if let embedded = fields.embeddedUnix {
                        summary.v22EmbeddedClockDifferenceSeconds.add(Double(embedded) - Double(record.header.unix))
                    }
                    for window in fields.windows {
                        opticalWindow(window.approximateCodes.map(Double.init), ambiguity: window.firstAmbiguousIndex)
                    }
                    motion(fields.accelerationAxesG)
                }
            case 26:
                guard let record = Gen5V26Record.decode(bytes) else {
                    summary.opaqueRecords += 1; resetTemporal(); return
                }
                summary.decoded += 1
                let reconstruction = record.reconstruction
                summary.declaredOpticalSamples += reconstruction.codes.count
                let prefixCount = reconstruction.firstAmbiguousIndex ?? reconstruction.codes.count
                let prefix = reconstruction.codes.prefix(prefixCount)
                let valid = prefix.filter { (-524_288...524_287).contains($0) }.count
                summary.validOpticalSamples += valid
                summary.invalidOpticalSamples += reconstruction.codes.count - valid
                summary.saturatedOpticalSamples += prefix.filter { $0 == -524_288 || $0 == 524_287 }.count
                if reconstruction.firstAmbiguousIndex != nil { summary.ambiguousOpticalWindows += 1 }
                if reconstruction.firstAmbiguousIndex == nil, reconstruction.outOfRangeCount == 0,
                   let lo = reconstruction.codes.min(), let hi = reconstruction.codes.max() {
                    summary.opticalWindowCodeSpan.add(Double(hi - lo))
                }
                if let previousChannel26, previousChannel26 != record.channelStateWord { resetTemporal() }
                previousChannel26 = record.channelStateWord
                // Count only real contiguous eight-second candidate windows.
                pulse26.ingest(record)
                if let candidate = pulse26.candidate, candidate.unix == record.header.unix {
                    summary.pulseCandidatesBPM.add(candidate.bpm)
                }
                let attempts = respiration26.attemptedBursts
                let morphologies = respiration26.morphologyBursts
                respiration26.ingest(record)
                summary.respiratoryAttemptedBursts += respiration26.attemptedBursts - attempts
                summary.morphologyBursts += respiration26.morphologyBursts - morphologies
                if let candidate = respiration26.candidate, candidate.endUnix == record.header.unix {
                    summary.respiratoryCandidatesRPM.add(candidate.breathsPerMinute)
                }
                if let m = respiration26.lastMorphology,
                   respiration26.lastMorphologyEndUnix == record.header.unix {
                    summary.pulseMorphologyAmplitudeADC.add(m.medianAmplitudeADC)
                    summary.pulseMorphologyRiseADCPerSecond.add(m.medianRiseSlopeADCPerSecond)
                    summary.pulseMorphologyHalfWidthSeconds.add(m.medianHalfWidthSeconds)
                }
            default:
                // A shared envelope does not establish a revision's sensor
                // layout. Keep the packet length/count and raw payload in SQLite.
                summary.opaqueRecords += 1
            }
        }
    }

    /// Exact canonical sleep or activity window. Archive records are selected
    /// by their verified outer historical header, not by inferred optical
    /// sample time (e.g. an embedded V22 timestamp). No score substitution.
    struct WindowReport: Codable, Equatable, Sendable {
        let startUnix: Int
        let endUnix: Int
        let archive: Report
        // A single, strongest-coverage source of complete, nonconflicting
        // 100 Hz accel + gyro blocks. Never aggregate duplicate captures.
        let motion: ArchivedSleepMotion?
    }

    static func runWindow(database: HistoryDatabase, startUnix: Int, endUnix: Int,
                          recordLimit: Int = 250_000, groupLimit: Int = 512,
                          shouldContinue: () -> Bool = { true }) throws -> WindowReport {
        guard startUnix >= 0, endUnix > startUnix, endUnix - startUnix <= 26 * 3600 else {
            throw HistoryDatabase.Failure(message: "Invalid recorded sensor window")
        }
        var motion = ArchivedSleepMotion.Accumulator(startUnix: startUnix, endUnix: endUnix)
        let report = try scan(database: database, recordLimit: recordLimit, groupLimit: groupLimit,
            shouldContinue: shouldContinue, window: startUnix..<endUnix,
            observeRecord: { source, bytes in
                motion.ingest(source: source, bytes: bytes)
            })
        // A budget or cancellation can stop before conflicting payloads
        // are read. Do not publish an incomplete motion result.
        return WindowReport(startUnix: startUnix, endUnix: endUnix, archive: report,
                            motion: report.complete ? motion.finish() : nil)
    }

    /// One stream at a time. No raw sample arrays retained beyond the existing
    /// bounded estimators. Explicit budget and incomplete reporting.
    static func run(database: HistoryDatabase, recordLimit: Int = 250_000,
                    groupLimit: Int = 512, shouldContinue: () -> Bool = { true }) throws -> Report {
        try scan(database: database, recordLimit: recordLimit, groupLimit: groupLimit, shouldContinue: shouldContinue)
    }

    private static func scan(database: HistoryDatabase, recordLimit: Int, groupLimit: Int,
                             shouldContinue: () -> Bool, window: Range<Int>? = nil,
                             observeRecord: ((String, [UInt8]) -> Void)? = nil) throws -> Report {
        var report = Report()
        var stream: Stream?
        func finish() {
            if var current = stream {
                current.finishSecond()
                report.captures.append(current.summary)
                stream = nil
            }
        }
        func visit(_ source: String, _ bytes: [UInt8]) throws -> Bool {
            guard shouldContinue(), report.scannedRecords < max(1, recordLimit) else { return false }
            guard let header = V18Decoder.header(of: bytes) else { return true }
            if stream?.summary.source != source || stream?.summary.revision != header.version {
                finish()
                guard report.captures.count < max(1, groupLimit) else { return false }
                stream = Stream(summary: CaptureSummary(source: source, revision: header.version))
            }
            stream?.accept(bytes, unix: Int(header.unix))
            observeRecord?(source, bytes)
            report.scannedRecords += 1
            return true
        }
        let complete: Bool
        if let window {
            complete = try database.visitRecordedSensorEvidence(startUnix: window.lowerBound,
                endUnix: window.upperBound, visit)
        } else {
            complete = try database.visitRevisionEvidence(visit)
        }
        // At a budget/cancellation boundary an unfinished second may have a
        // conflicting record immediately after the stop; do not analyze it.
        if !complete {
            stream?.pending = nil
            stream?.pendingUnix = nil
            stream?.pendingConflict = false
        }
        finish()
        report.complete = complete
        return report
    }
}

/// Direct high-rate motion observations within one canonical sleep window.
/// Never joins capture identities, fills missing seconds, or changes staging,
/// wake-bout detection, steps or Recovery. Coverage is part of the result.
struct ArchivedSleepMotion: Codable, Equatable, Sendable {
    let source: String
    let startUnix: Int
    let endUnix: Int
    let observedSeconds: Int
    let meanAccelerationVariationG: Double
    let meanAngularSpeedDPS: Double

    struct Accumulator {
        private var source: String?
        private var best: ArchivedSleepMotion?
        private var lastSecond: Int?
        private var lastPayload: [UInt8]?
        private var conflict = false
        private var pending: NativeIMUClassifierEvidence.Second?
        private var count = 0
        private var accelerationSum = 0.0
        private var rotationSum = 0.0
        let startUnix: Int
        let endUnix: Int

        init(startUnix: Int, endUnix: Int) {
            self.startUnix = startUnix
            self.endUnix = endUnix
        }

        // SQL supplies rows ordered by source, second and payload. Conflicting
        // payloads for a second are excluded entirely; identical replays count once.
        mutating func ingest(source newSource: String, bytes: [UInt8]) {
            // Group by raw historical header before strict decoding. A malformed
            // competing payload must not leave a valid-looking second behind.
            guard let header = V18Decoder.header(of: bytes), header.version == 21,
                  header.subsecQ15 < 32768 else { return }
            let unix = Int(header.unix)
            guard unix >= startUnix, unix < endUnix else { return }
            if source != newSource {
                finishSource()
                source = newSource
            }
            if lastSecond != unix {
                finishSecond()
                lastSecond = unix
                lastPayload = bytes
                conflict = false
                // Full independent 100 Hz accel/gyro blocks, fully contained
                // within the selected session; rail hits are not used.
                if let record = Gen5IMUBuffer.decode(bytes),
                   record.timestampSeconds >= Double(startUnix),
                   record.timestampSeconds + 1 <= Double(endUnix),
                   record.accelerationG.allSatisfy({ axis in
                       axis.allSatisfy { $0 > -8 && $0 < Double(32767) / 4096 }
                   }),
                   record.angularVelocityDPS.allSatisfy({ axis in
                       axis.allSatisfy { $0 > -2000 && $0 < Double(32767) * 2000 / 32768 }
                   }) {
                    pending = NativeIMUClassifierEvidence.Second(record)
                }
            } else if lastPayload != bytes {
                conflict = true
            }
        }

        private mutating func finishSecond() {
            if !conflict, let row = pending, let rotation = row.meanRotation {
                count += 1
                accelerationSum += row.magnitudeVariation
                rotationSum += rotation
            }
            pending = nil
        }

        private mutating func finishSource() {
            finishSecond()
            if let source, count > 0, count > (best?.observedSeconds ?? 0) {
                best = ArchivedSleepMotion(source: source, startUnix: startUnix, endUnix: endUnix,
                    observedSeconds: count,
                    meanAccelerationVariationG: accelerationSum / Double(count),
                    meanAngularSpeedDPS: rotationSum / Double(count))
            }
            count = 0
            accelerationSum = 0
            rotationSum = 0
            lastSecond = nil
            lastPayload = nil
            conflict = false
        }

        mutating func finish() -> ArchivedSleepMotion? {
            finishSource()
            return best
        }
    }
}
