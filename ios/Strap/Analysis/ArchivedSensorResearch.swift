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

    struct TaggedMetadataSummary: Codable, Equatable, Sendable {
        var observations = 0
        var flags: [Int: Int] = [:]
        var embeddedMorphology: [Int: Int] = [:]
        var extendedRegionRecords = 0
        var accelerationTailRecords = 0
        // One summary per unnamed slot and tag, not a physiological unit.
        var rawFloatSlots = [RangeSummary(), RangeSummary(), RangeSummary()]

        mutating func observe(_ metadata: Gen5V22Record.Metadata) {
            observations += 1
            if let flagsByte = metadata.flagsSnapshotRaw {
                flags[Int(flagsByte), default: 0] += 1
            }
            if let morphology = metadata.embeddedMorphologyRaw {
                embeddedMorphology[Int(morphology), default: 0] += 1
            }
            if !metadata.extendedMetricsRaw.isEmpty { extendedRegionRecords += 1 }
            if !metadata.accelerationTailRaw.isEmpty { accelerationTailRecords += 1 }
            for (index, value) in metadata.unnamedFloats.prefix(3).enumerated() {
                rawFloatSlots[index].add(value)
            }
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
        // Optional additions keep older private report exports decodable.
        var v22MetadataByTag: [Int: TaggedMetadataSummary]?
        var v20IlluminatedBlocks: Int?
        var v20DarkBlocks: Int?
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

    /// Cross-revision optical evidence only. V20 and V26 may share a
    /// sensor; agreement is not independent ground truth. V22 tag 5 can be
    /// a byte-for-byte copy of a V26 PIP window, never an extra pulse vote.
    struct OpticalAlignment: Codable, Equatable, Sendable {
        let source: String
        var pairedPulseWindows = 0
        var absolutePulseDifferenceBPM = RangeSummary()
        var withinFiveBPM = 0
        var embeddedPIPSeconds = 0
        var identicalPIPSeconds = 0
        var differentPIPSeconds = 0
        var missingPIPTwins = 0
        var ambiguousPIPSeconds = 0
    }

    struct OpticalAlignmentAccumulator {
        private struct Key: Hashable {
            let unix: UInt32
            let index: UInt32
            let subsec: Int
        }
        private struct Packet {
            var payload: Data?
            var seen = false
            var ambiguous = false
            mutating func observe(_ data: Data?) {
                if seen && payload != data { ambiguous = true }
                if data == nil { ambiguous = true }
                if !seen { payload = data; seen = true }
            }
        }
        private struct Source {
            var v20: [Key: Double] = [:]
            var v26: [Key: Double] = [:]
            var pip: [Int: Packet] = [:]
            var embedded: [Int: Packet] = [:]
        }
        private var sources: [String: Source] = [:]
        let startUnix: Int
        let endUnix: Int

        init(startUnix: Int, endUnix: Int) {
            self.startUnix = startUnix
            self.endUnix = endUnix
        }

        mutating func pulse(source: String, header: BandRecordHeader,
                            duration: Int, bpm: Double) {
            guard bpm.isFinite, bpm > 0, (0..<32768).contains(header.subsecQ15),
                  duration == (header.version == 20 ? 12 : 8),
                  header.version == 20 || header.version == 26 else { return }
            let finish = header.timestamp + 1
            guard finish - Double(duration) >= Double(startUnix),
                  finish <= Double(endUnix) else { return }
            let key = Key(unix: header.unix, index: header.recordIndex, subsec: header.subsecQ15)
            if header.version == 20 {
                sources[source, default: Source()].v20[key] = bpm
            } else {
                sources[source, default: Source()].v26[key] = bpm
            }
        }

        mutating func record(source: String, bytes: [UInt8]) {
            guard let header = V18Decoder.header(of: bytes) else { return }
            if header.version == 22, let row = Gen5V22Record.decode(bytes),
               row.tag == 5, let embedded = row.taggedFields?.embeddedUnix {
                let unix = Int(embedded)
                guard startUnix <= unix, unix < endUnix else { return }
                // Copied PIP body excludes carrier's stale tail.
                let payload = Data(bytes[21..<83])
                sources[source, default: Source()].embedded[unix, default: Packet()].observe(payload)
            } else if header.version == 26 {
                let unix = Int(header.unix)
                guard startUnix <= unix, unix < endUnix else { return }
                let payload = Gen5V26Record.decode(bytes).map { _ in Data(bytes[13..<75]) }
                sources[source, default: Source()].pip[unix, default: Packet()].observe(payload)
            }
        }

        func finish() -> [OpticalAlignment] {
            sources.keys.sorted().compactMap { source in
                guard let rows = sources[source] else { return nil }
                var result = OpticalAlignment(source: source)
                for (key, bpm) in rows.v20.sorted(by: {
                    ($0.key.unix, $0.key.index, $0.key.subsec) < ($1.key.unix, $1.key.index, $1.key.subsec)
                }) {
                    guard let other = rows.v26[key] else { continue }
                    let difference = abs(bpm - other)
                    result.pairedPulseWindows += 1
                    result.absolutePulseDifferenceBPM.add(difference)
                    // Descriptive comparison threshold, not a calibration.
                    if difference <= 5 { result.withinFiveBPM += 1 }
                }
                for (unix, copy) in rows.embedded {
                    result.embeddedPIPSeconds += 1
                    if copy.ambiguous {
                        result.ambiguousPIPSeconds += 1
                    } else if let twin = rows.pip[unix] {
                        if twin.ambiguous {
                            result.ambiguousPIPSeconds += 1
                        } else if copy.payload == twin.payload {
                            result.identicalPIPSeconds += 1
                        } else {
                            result.differentPIPSeconds += 1
                        }
                    } else {
                        result.missingPIPTwins += 1
                    }
                }
                return result
            }
        }
    }

    /// Compare complete, nonconflicting V21 acceleration with the canonical
    /// V18 history on exact record identity. The V18 database has no capture
    /// source field, so a header match is corroboration, not device identity.
    /// Gyro warm-up cannot discard valid acceleration. No stage/score changes.
    struct MotionAlignment: Codable, Equatable, Sendable {
        struct Epoch: Codable, Equatable, Sendable {
            let startUnix: Int
            let endUnix: Int
            var pairedSeconds = 0
            var accelerationVariationG = RangeSummary()
            var adjacentMagnitudeDeltaG = RangeSummary()
            var v18AbsoluteDifferenceG = RangeSummary()
            var zAngleDegrees = RangeSummary()
            var angularSpeedDPS = RangeSummary()
        }
        let source: String
        var fullAccelerationSeconds = 0
        var missingCanonicalSeconds = 0
        var mismatchedHeaderSeconds = 0
        var unusableCanonicalSeconds = 0
        var pairedSeconds = 0
        var v18AbsoluteDifferenceG = RangeSummary()
        var epochs: [Epoch] = []
    }

    struct MotionAlignmentAccumulator {
        private struct Source {
            var summary: MotionAlignment
            var epochs: [Int: MotionAlignment.Epoch] = [:]
        }
        private var sources: [String: Source] = [:]
        private let canonical: [Int: V18Sample]
        let startUnix: Int
        let endUnix: Int

        init(startUnix: Int, endUnix: Int, samples: [V18Sample]) {
            self.startUnix = startUnix
            self.endUnix = endUnix
            self.canonical = Dictionary(samples.filter { $0.header.version == 18 }.map { ($0.unix, $0) },
                                        uniquingKeysWith: { first, _ in first })
        }

        // Caller supplies only the already conflict-gated, decoded V21 second.
        // Use a full acceleration block even when the gyroscope is absent.
        mutating func ingest(source: String, record: Gen5IMUBuffer) {
            let unix = Int(record.unix)
            guard record.version == 21, record.rawSubsecond < 32768,
                  unix >= startUnix, unix < endUnix,
                  record.timestampSeconds + 1 <= Double(endUnix),
                  record.accelerationG.count == 3,
                  record.accelerationG.allSatisfy({ axis in
                      axis.count == 100 && axis.allSatisfy { $0.isFinite && $0 > -8 && $0 < Double(32767) / 4096 }
                  }) else { return }
            var group = sources.removeValue(forKey: source) ?? Source(summary: MotionAlignment(source: source))
            defer { sources[source] = group }
            group.summary.fullAccelerationSeconds += 1
            guard let sample = canonical[unix] else {
                group.summary.missingCanonicalSeconds += 1; return
            }
            guard sample.header.recordIndex == record.recordIndex,
                  sample.header.subsecQ15 == Int(record.rawSubsecond) else {
                group.summary.mismatchedHeaderSeconds += 1; return
            }
            guard sample.wearing, (35...220).contains(sample.heartRate) else {
                group.summary.unusableCanonicalSeconds += 1; return
            }
            let a = record.accelerationG
            let magnitudes = Self.magnitudes(a)
            let delta = zip(magnitudes.dropFirst(), magnitudes).map { abs($0.0 - $0.1) }.max() ?? 0
            let mean = Stats.mean(magnitudes)
            let variation = sqrt(Stats.mean(magnitudes.map { ($0 - mean) * ($0 - mean) }))
            let x = Stats.mean(a[0]), y = Stats.mean(a[1]), z = Stats.mean(a[2])
            let gravity = sqrt(x*x + y*y + z*z)
            let angle: Double? = (0.7...1.3).contains(gravity)
                ? atan2(z, sqrt(x*x + y*y)) * 180 / .pi : nil
            let gyro = record.angularVelocityDPS
            let angular: Double?
            if gyro.count == 3, gyro.allSatisfy({ axis in
                axis.count == 100 && axis.allSatisfy { $0.isFinite && $0 > -2000 && $0 < Double(32767) * 2000 / 32768 }
            }) {
                angular = Stats.mean(Self.magnitudes(gyro))
            } else {
                angular = nil
            }
            group.summary.pairedSeconds += 1
            let difference = sample.dynamicAccelG.flatMap { motion -> Double? in
                guard motion.isFinite, motion >= 0 else { return nil }
                return abs(motion - delta)
            }
            group.summary.v18AbsoluteDifferenceG.add(difference)
            let epochStart = startUnix + (unix - startUnix) / 30 * 30
            let epochEnd = min(endUnix, epochStart + 30)
            // Do not assign a fractional block that straddles two epochs
            // to either epoch. Whole-window matched coverage remains valid.
            guard record.timestampSeconds + 1 <= Double(epochEnd) else { return }
            var epoch = group.epochs.removeValue(forKey: epochStart)
                ?? MotionAlignment.Epoch(startUnix: epochStart, endUnix: epochEnd)
            epoch.pairedSeconds += 1
            epoch.accelerationVariationG.add(variation)
            epoch.adjacentMagnitudeDeltaG.add(delta)
            epoch.zAngleDegrees.add(angle)
            epoch.angularSpeedDPS.add(angular)
            epoch.v18AbsoluteDifferenceG.add(difference)
            group.epochs[epochStart] = epoch
        }

        private static func magnitudes(_ axes: [[Double]]) -> [Double] {
            (0..<100).map { i in
                let x = axes[0][i], y = axes[1][i], z = axes[2][i]
                return sqrt(x*x + y*y + z*z)
            }
        }

        func finish() -> [MotionAlignment] {
            sources.keys.sorted().compactMap { source in
                guard let group = sources[source] else { return nil }
                var summary = group.summary
                summary.epochs = group.epochs.values.sorted { $0.startUnix < $1.startUnix }
                return summary
            }
        }
    }

    private struct Stream {
        var summary: CaptureSummary
        var pulseSink: ((String, BandRecordHeader, Int, Double) -> Void)? = nil
        var motionSink: ((String, Gen5IMUBuffer) -> Void)? = nil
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
                // Counts are block observations with samples, not unique
                // channels or comparable optical amplitudes.
                for block in record.blocks where !block.detectorA.samples.isEmpty || !block.detectorB.samples.isEmpty {
                    if block.hasActiveIllumination {
                        summary.v20IlluminatedBlocks = (summary.v20IlluminatedBlocks ?? 0) + 1
                    } else {
                        summary.v20DarkBlocks = (summary.v20DarkBlocks ?? 0) + 1
                    }
                }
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
                    pulseSink?(summary.source, record.header, 12, candidate.bpm)
                }
            case 21:
                guard let record = Gen5IMUBuffer.decode(bytes), record.version == 21 else {
                    summary.opaqueRecords += 1; resetTemporal(); return
                }
                summary.decoded += 1
                // Acceleration remains usable if the gyro was warming up.
                motionSink?(summary.source, record)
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
                    if let metadata = record.metadata {
                        var byTag = summary.v22MetadataByTag ?? [:]
                        var tagged = byTag[Int(record.tag)] ?? TaggedMetadataSummary()
                        tagged.observe(metadata)
                        byTag[Int(record.tag)] = tagged
                        summary.v22MetadataByTag = byTag
                    }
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
                    pulseSink?(summary.source, record.header, 8, candidate.bpm)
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
        var opticalAlignment: [OpticalAlignment]? = nil
        var motionAlignment: [MotionAlignment]? = nil
    }

    static func runWindow(database: HistoryDatabase, startUnix: Int, endUnix: Int,
                          recordLimit: Int = 250_000, groupLimit: Int = 512,
                          shouldContinue: () -> Bool = { true }) throws -> WindowReport {
        guard startUnix >= 0, endUnix > startUnix, endUnix - startUnix <= 26 * 3600 else {
            throw HistoryDatabase.Failure(message: "Invalid recorded sensor window")
        }
        var motion = ArchivedSleepMotion.Accumulator(startUnix: startUnix, endUnix: endUnix)
        var optical = OpticalAlignmentAccumulator(startUnix: startUnix, endUnix: endUnix)
        // The same bounded read-only database supplies canonical V18 rows.
        // No new BLE requests or change to the archive acknowledgement path.
        let samples = try database.samples(from: startUnix, through: endUnix - 1)
        var alignedMotion = MotionAlignmentAccumulator(startUnix: startUnix, endUnix: endUnix, samples: samples)
        let report = try scan(database: database, recordLimit: recordLimit, groupLimit: groupLimit,
            shouldContinue: shouldContinue, window: startUnix..<endUnix,
            observeRecord: { source, bytes in
                motion.ingest(source: source, bytes: bytes)
                optical.record(source: source, bytes: bytes)
            }, observePulse: { source, header, duration, bpm in
                optical.pulse(source: source, header: header, duration: duration, bpm: bpm)
            }, observeMotion: { source, record in
                alignedMotion.ingest(source: source, record: record)
            })
        // A budget or cancellation can stop before conflicting payloads
        // are read. Do not publish an incomplete motion result.
        return WindowReport(startUnix: startUnix, endUnix: endUnix, archive: report,
                            motion: report.complete ? motion.finish() : nil,
                            opticalAlignment: report.complete ? optical.finish() : nil,
                            motionAlignment: report.complete ? alignedMotion.finish() : nil)
    }

    /// One stream at a time. No raw sample arrays retained beyond the existing
    /// bounded estimators. Explicit budget and incomplete reporting.
    static func run(database: HistoryDatabase, recordLimit: Int = 250_000,
                    groupLimit: Int = 512, shouldContinue: () -> Bool = { true }) throws -> Report {
        try scan(database: database, recordLimit: recordLimit, groupLimit: groupLimit,
                 shouldContinue: shouldContinue)
    }

    private static func scan(database: HistoryDatabase, recordLimit: Int, groupLimit: Int,
                             shouldContinue: () -> Bool, window: Range<Int>? = nil,
                             observeRecord: ((String, [UInt8]) -> Void)? = nil,
                             observePulse: ((String, BandRecordHeader, Int, Double) -> Void)? = nil,
                             observeMotion: ((String, Gen5IMUBuffer) -> Void)? = nil) throws -> Report {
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
                stream = Stream(summary: CaptureSummary(source: source, revision: header.version),
                                pulseSink: observePulse, motionSink: observeMotion)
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
