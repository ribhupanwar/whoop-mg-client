import Foundation

/// Live presentation accepts only current-connection, recent sensor packets.
/// Archive samples and ATT read/write acknowledgements are never live samples.
enum LiveHeartRateState {
    static let freshnessSeconds: TimeInterval = 8
    enum Recovery: Equatable { case wait, rearm, reconnect, unavailable }

    static func fresh(_ bpm: Int?, receivedAt: Date?, connected: Bool, now: Date) -> Int? {
        guard connected, let bpm, (25...230).contains(bpm), let receivedAt else { return nil }
        let age = now.timeIntervalSince(receivedAt)
        return age >= 0 && age <= freshnessSeconds ? bpm : nil
    }

    static func recovery(now: Date, connectedAt: Date?, receivedAt: Date?,
                         lastAttempt: Date?, attempts: Int, reconnects: Int,
                         protectsHistoryLink: Bool = false) -> Recovery {
        guard let origin = receivedAt ?? connectedAt else { return .wait }
        guard now.timeIntervalSince(origin) >= 30,
              lastAttempt.map({ now.timeIntervalSince($0) >= 45 }) ?? true else { return .wait }
        guard !protectsHistoryLink else { return .wait }
        if attempts < 4 { return .rearm }
        return reconnects < 2 ? .reconnect : .unavailable
    }

    /// Fixed 40–180 display scale; padding keeps the endpoint inside its frame.
    static func indicatorFraction(bpm: Int) -> Double {
        min(1, max(0, (Double(bpm) - 40) / 140))
    }
}

enum Type40HeartRate {
    struct Reading: Equatable { let bpm: Int; let rrMS: [Int] }
    static let supportedRevisions: Set<UInt8> = [1, 2]

    /// Full Gen5 Type-40 (`0x28`) packet envelope (revisions 1 and 2).
    /// Layout (inner-relative):
    ///   [0]    packet type `0x28`
    ///   [1]    revision (`1` or `2` on verified Gen5/MG firmware)
    ///   [2..5] strap unix seconds (u32 LE)
    ///   [6..7] strap subseconds in 1/32768 s (u16 LE)
    ///   [8]    HR BPM (25...230 valid; 0 when off-wrist / acquiring)
    ///   [9]    RR count (0...4)
    ///   [10..<18] up to 4 RR slots (u16 LE milliseconds)
    ///   [18]   wearing flag (`1` on-wrist, `0` off-body; optional on short frames)
    ///   [19]   garment/body location (rev 2+; optional)
    struct Envelope: Equatable {
        let revision: UInt8
        let strapUnix: UInt32?
        let subsecQ15: UInt16?
        let bpm: Int
        let rrMS: [Int]
        let wearing: Bool?
        let locationRaw: UInt8?
        let rrDeclaredCount: Int
        let rrInvalidSlotMask: Int?
        let rrPaddingValid: Bool
        let rrRejectionReason: String?

        init(
            revision: UInt8,
            strapUnix: UInt32?,
            subsecQ15: UInt16?,
            bpm: Int,
            rrMS: [Int],
            wearing: Bool?,
            locationRaw: UInt8?,
            rrDeclaredCount: Int = 0,
            rrInvalidSlotMask: Int? = nil,
            rrPaddingValid: Bool = true,
            rrRejectionReason: String? = nil
        ) {
            self.revision = revision
            self.strapUnix = strapUnix
            self.subsecQ15 = subsecQ15
            self.bpm = bpm
            self.rrMS = rrMS
            self.wearing = wearing
            self.locationRaw = locationRaw
            self.rrDeclaredCount = rrDeclaredCount
            self.rrInvalidSlotMask = rrInvalidSlotMask
            self.rrPaddingValid = rrPaddingValid
            self.rrRejectionReason = rrRejectionReason
        }

        var hasValidHR: Bool { (25...230).contains(bpm) }

        /// Preserves declared invalid RR slots as `0` discontinuity sentinels so
        /// downstream RMSSD never treats dropped beats (`[800, 0, 820]`) as adjacent.
        var rrWithInvalidBoundaries: [Int] {
            guard (0...V18Decoder.maxRRCount).contains(rrDeclaredCount),
                  let mask = rrInvalidSlotMask, mask >= 0, mask < (1 << rrDeclaredCount),
                  rrDeclaredCount - mask.nonzeroBitCount == rrMS.count else {
                return rrMS
            }
            var result: [Int] = []
            var acceptedIndex = 0
            for slot in 0..<rrDeclaredCount {
                if mask & (1 << slot) != 0 {
                    result.append(0)
                } else {
                    result.append(rrMS[acceptedIndex])
                    acceptedIndex += 1
                }
            }
            return result
        }
    }

    static func parseEnvelope(_ inner: [UInt8]) -> Envelope? {
        guard inner.first == 0x28, inner.count > 8 else { return nil }
        let revision = inner[1]
        guard supportedRevisions.contains(revision) else { return nil }
        let strapUnix: UInt32? = inner.count >= 6
            ? (UInt32(inner[2]) | (UInt32(inner[3]) << 8) | (UInt32(inner[4]) << 16) | (UInt32(inner[5]) << 24))
            : nil
        let subsecQ15: UInt16? = inner.count >= 8
            ? (UInt16(inner[6]) | (UInt16(inner[7]) << 8))
            : nil
        let bpm = Int(inner[8])
        let count = inner.count > 9 ? Int(inner[9]) : 0
        let wearing: Bool?
        if inner.count > 18 {
            switch inner[18] {
            case 0: wearing = false
            case 1: wearing = true
            default: wearing = nil
            }
        } else {
            wearing = nil
        }
        let locationRaw: UInt8? = inner.count > 19 ? inner[19] : nil

        var rr: [Int] = []
        var invalidSlotMask: Int?
        var paddingValid = true
        var rejectionReason: String?

        if wearing == false {
            rejectionReason = "off_wrist"
        } else if inner.count > 18 && wearing == nil {
            rejectionReason = "unknown_wearing"
        } else if count > V18Decoder.maxRRCount {
            paddingValid = false
            rejectionReason = "count_too_large"
        } else if inner.count < 10 + count * 2 {
            paddingValid = false
            rejectionReason = "truncated_rr"
        } else {
            let unusedStart = 10 + count * 2
            let unusedEnd = min(inner.count, 18)
            if unusedStart < unusedEnd,
               inner[unusedStart..<unusedEnd].contains(where: { $0 != 0 }) {
                paddingValid = false
                rejectionReason = "nonzero_unused_padding"
            } else if count > 0 {
                var mask = 0
                for index in 0..<count {
                    let offset = 10 + 2 * index
                    // Direct ms (verified 8,690/8,691 exact tuple matches vs same-second R18).
                    let ms = Int(inner[offset]) | (Int(inner[offset + 1]) << 8)
                    if (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains(ms) {
                        rr.append(ms)
                    } else {
                        mask |= (1 << index)
                    }
                }
                invalidSlotMask = mask
                if rr.isEmpty {
                    rejectionReason = "no_plausible_rr"
                }
            }
        }

        return Envelope(
            revision: revision,
            strapUnix: strapUnix,
            subsecQ15: subsecQ15,
            bpm: bpm,
            rrMS: rr,
            wearing: wearing,
            locationRaw: locationRaw,
            rrDeclaredCount: count,
            rrInvalidSlotMask: invalidSlotMask,
            rrPaddingValid: paddingValid,
            rrRejectionReason: rejectionReason
        )
    }

    /// Gen5 inner payload, after CRC-validated envelope removal: HR@8, count@9.
    static func parse(_ inner: [UInt8]) -> Reading? {
        guard let envelope = parseEnvelope(inner),
              envelope.hasValidHR,
              envelope.wearing != false else { return nil }
        // Bad/missing RR does not invalidate an independently valid HR byte.
        return Reading(bpm: envelope.bpm, rrMS: envelope.rrMS)
    }
}

/// Evaluates Type-40 (`0x28`) band timestamps against phone delivery time under
/// verified clock synchronization. Preserves both clocks without allowing an
/// unverified, future, reset, or old buffered receipt to pose as fresh live data.
enum Type40ClockResolver {
    static let plausibleUnixRange: ClosedRange<UInt32> = 1_600_000_000...4_102_444_800
    static let futureSkewToleranceSeconds: Double = 5.0
    static let staleBufferedThresholdSeconds: Double = 300.0
    static let clockResetBackwardThresholdSeconds: Double = 300.0

    struct ClockResolution: Equatable {
        let clockVerified: Bool
        let strapUnix: UInt32?
        let subsecQ15: UInt16?
        let deliveryUnix: Double
        let captureNotificationTime: Double?
        let clockOffsetSeconds: Double
        let resolvedMeasurementUnix: Double?
        let staleBufferedAtReceipt: Bool
        let clockResetDetected: Bool
        let rejectionReason: String?
    }

    static func resolve(
        strapUnix: UInt32?,
        subsecQ15: UInt16?,
        deliveryUnix: Double,
        captureNotificationTime: Double? = nil,
        clockSynchronized: Bool,
        clockOffsetSeconds: Double = 0.0,
        previousMaxBandUnix: Double? = nil
    ) -> ClockResolution {
        guard deliveryUnix.isFinite else {
            return ClockResolution(
                clockVerified: false,
                strapUnix: strapUnix,
                subsecQ15: subsecQ15,
                deliveryUnix: deliveryUnix,
                captureNotificationTime: captureNotificationTime,
                clockOffsetSeconds: clockOffsetSeconds,
                resolvedMeasurementUnix: nil,
                staleBufferedAtReceipt: false,
                clockResetDetected: false,
                rejectionReason: "invalid_delivery_clock"
            )
        }
        guard let strapUnix else {
            return ClockResolution(
                clockVerified: false,
                strapUnix: nil,
                subsecQ15: subsecQ15,
                deliveryUnix: deliveryUnix,
                captureNotificationTime: captureNotificationTime,
                clockOffsetSeconds: clockOffsetSeconds,
                resolvedMeasurementUnix: nil,
                staleBufferedAtReceipt: false,
                clockResetDetected: false,
                rejectionReason: "missing_strap_clock"
            )
        }
        guard plausibleUnixRange.contains(strapUnix) else {
            let wrap = previousMaxBandUnix != nil && strapUnix < plausibleUnixRange.lowerBound
            return ClockResolution(
                clockVerified: false,
                strapUnix: strapUnix,
                subsecQ15: subsecQ15,
                deliveryUnix: deliveryUnix,
                captureNotificationTime: captureNotificationTime,
                clockOffsetSeconds: clockOffsetSeconds,
                resolvedMeasurementUnix: nil,
                staleBufferedAtReceipt: false,
                clockResetDetected: wrap,
                rejectionReason: wrap ? "clock_reset_or_wrap" : "invalid_strap_clock"
            )
        }
        guard clockSynchronized, clockOffsetSeconds.isFinite else {
            return ClockResolution(
                clockVerified: false,
                strapUnix: strapUnix,
                subsecQ15: subsecQ15,
                deliveryUnix: deliveryUnix,
                captureNotificationTime: captureNotificationTime,
                clockOffsetSeconds: clockOffsetSeconds,
                resolvedMeasurementUnix: nil,
                staleBufferedAtReceipt: false,
                clockResetDetected: false,
                rejectionReason: "clock_not_synchronized"
            )
        }

        let rawBandUnix = Double(strapUnix) + Double(subsecQ15 ?? 0) / 32768.0
        if let prev = previousMaxBandUnix, rawBandUnix < prev - clockResetBackwardThresholdSeconds {
            return ClockResolution(
                clockVerified: false,
                strapUnix: strapUnix,
                subsecQ15: subsecQ15,
                deliveryUnix: deliveryUnix,
                captureNotificationTime: captureNotificationTime,
                clockOffsetSeconds: clockOffsetSeconds,
                resolvedMeasurementUnix: nil,
                staleBufferedAtReceipt: false,
                clockResetDetected: true,
                rejectionReason: "clock_reset_or_wrap"
            )
        }

        let eventUnix = rawBandUnix + clockOffsetSeconds
        if eventUnix > deliveryUnix + futureSkewToleranceSeconds {
            return ClockResolution(
                clockVerified: false,
                strapUnix: strapUnix,
                subsecQ15: subsecQ15,
                deliveryUnix: deliveryUnix,
                captureNotificationTime: captureNotificationTime,
                clockOffsetSeconds: clockOffsetSeconds,
                resolvedMeasurementUnix: nil,
                staleBufferedAtReceipt: false,
                clockResetDetected: false,
                rejectionReason: "future_strap_timestamp"
            )
        }

        let age = deliveryUnix - eventUnix
        if age > staleBufferedThresholdSeconds {
            return ClockResolution(
                clockVerified: true,
                strapUnix: strapUnix,
                subsecQ15: subsecQ15,
                deliveryUnix: deliveryUnix,
                captureNotificationTime: captureNotificationTime,
                clockOffsetSeconds: clockOffsetSeconds,
                resolvedMeasurementUnix: eventUnix,
                staleBufferedAtReceipt: true,
                clockResetDetected: false,
                rejectionReason: "stale_buffered_timestamp"
            )
        }

        return ClockResolution(
            clockVerified: true,
            strapUnix: strapUnix,
            subsecQ15: subsecQ15,
            deliveryUnix: deliveryUnix,
            captureNotificationTime: captureNotificationTime,
            clockOffsetSeconds: clockOffsetSeconds,
            resolvedMeasurementUnix: eventUnix,
            staleBufferedAtReceipt: false,
            clockResetDetected: false,
            rejectionReason: nil
        )
    }
}

/// Shadow diagnostics for dual-clock preservation and measurement-time evaluation.
struct LiveClockDiagnostics: Equatable {
    var sameReceiptSecondDistinctPackets: Int = 0
    var exactDuplicatePackets: Int = 0
    var conflictingDuplicatePackets: Int = 0
    var staleBufferedPackets: Int = 0
    var invalidClockPackets: Int = 0
    var futureClockPackets: Int = 0
    var clockResetCount: Int = 0
    var outOfOrderPackets: Int = 0
    var shadowType40CoverageSeconds: Int = 0
    var shadow2A37CoverageSeconds: Int = 0
    var shadowStressEstimate: StressEngineV2.StressMinute? = nil
}

/// Bounded, evidence-driven RR-specific live stream diagnostics and safe recovery
/// evaluator. Distinguishes healthy optional RR gaps, lack of eligible consumers,
/// off-wrist/charging contact issues, active history ownership, and prolonged
/// RR starvation without ever forcing reconnect loops or speculative writes.
enum RRStreamDiagnosticReason: String, Equatable {
    case disconnected
    case handshakePending
    case charging
    case offWristOrPoorContact
    case noEligibleConsumer
    case historyOwnership
    case healthyRR
    case normalOptionalRRGap
    case prolongedAbsentRR
    case boundedRearmCooldown
    case rrUnavailableAfterBoundedRecovery
}

enum RRStreamRecoveryAction: Equatable {
    case none
    case resubscribeNotifyOnly
    case exhausted
}

struct RRStreamDiagnostics: Equatable {
    var reason: RRStreamDiagnosticReason = .disconnected
    var hasEligibleRRConsumer: Bool = false
    var hasFreshHR: Bool = false
    var type40RRPacketsPerMinute: Double = 0
    var standard2A37RRPacketsPerMinute: Double = 0
    var secondsSinceLastValidRR: TimeInterval? = nil
    var secondsSinceLastLiveHR: TimeInterval? = nil
    var recommendedAction: RRStreamRecoveryAction = .none
    var rearmAttempts: Int = 0
    var lastEvaluatedAt: Date? = nil
}

enum RRStreamHealthEvaluator {
    static let healthyRRWindowSeconds: TimeInterval = 30
    static let prolongedAbsentRRSeconds: TimeInterval = 45
    static let rearmCooldownSeconds: TimeInterval = 60
    static let maxBoundedRearmAttempts: Int = 2

    struct Evaluation: Equatable {
        let reason: RRStreamDiagnosticReason
        let action: RRStreamRecoveryAction
        let secondsSinceLastValidRR: TimeInterval?
        let secondsSinceLastLiveHR: TimeInterval?
    }

    static func evaluate(
        now: Date,
        connected: Bool,
        authenticated: Bool,
        handshakeOrPickerBusy: Bool,
        isCharging: Bool,
        onWrist: Bool,
        hasEligibleRRConsumer: Bool,
        historyOwnsLink: Bool,
        isForegroundOrWorkoutCritical: Bool,
        connectedAt: Date?,
        consumerActivatedAt: Date?,
        lastValidRRAt: Date?,
        lastLiveHRAt: Date?,
        lastRearmAt: Date?,
        rearmAttempts: Int
    ) -> Evaluation {
        let rrAge = lastValidRRAt.map { max(0, now.timeIntervalSince($0)) }
        let hrAge = lastLiveHRAt.map { max(0, now.timeIntervalSince($0)) }

        guard connected else {
            return Evaluation(reason: .disconnected, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }
        guard authenticated, !handshakeOrPickerBusy else {
            return Evaluation(reason: .handshakePending, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }
        if isCharging {
            return Evaluation(reason: .charging, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }
        if !onWrist {
            return Evaluation(reason: .offWristOrPoorContact, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }
        guard hasEligibleRRConsumer, isForegroundOrWorkoutCritical else {
            return Evaluation(reason: .noEligibleConsumer, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }
        if historyOwnsLink {
            return Evaluation(reason: .historyOwnership, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }
        if let rrAge, rrAge <= healthyRRWindowSeconds {
            return Evaluation(reason: .healthyRR, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }

        let originCandidates = [connectedAt, consumerActivatedAt, lastValidRRAt].compactMap { $0 }
        let origin = originCandidates.max() ?? now
        let absenceDuration = max(0, now.timeIntervalSince(origin))
        if absenceDuration < prolongedAbsentRRSeconds {
            return Evaluation(reason: .normalOptionalRRGap, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }

        if rearmAttempts >= maxBoundedRearmAttempts {
            return Evaluation(reason: .rrUnavailableAfterBoundedRecovery, action: .exhausted,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }
        if let lastRearmAt, now.timeIntervalSince(lastRearmAt) < rearmCooldownSeconds {
            return Evaluation(reason: .boundedRearmCooldown, action: .none,
                              secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
        }
        return Evaluation(reason: .prolongedAbsentRR, action: .resubscribeNotifyOnly,
                          secondsSinceLastValidRR: rrAge, secondsSinceLastLiveHR: hrAge)
    }
}
