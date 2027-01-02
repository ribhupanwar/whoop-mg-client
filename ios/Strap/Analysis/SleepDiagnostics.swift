import Foundation

/// A reproducible, night-bound export for comparing stage estimates to an
/// independent reference. Missing rows and missing fields remain missing.
enum SleepDiagnostics {
    enum ExportError: LocalizedError {
        case noNight
        case noSamples
        var errorDescription: String? {
            switch self {
            case .noNight: return "Wait for sleep analysis to finish before exporting a night."
            case .noSamples: return "No retained sensor samples cover this sleep window."
            }
        }
    }

    static let maximumPostSleepSeconds = 3 * 3600

    /// Exclusive upper bound for raw diagnostic context, not a new sleep end.
    static func contextEnd(_ sleepEnd: Int, postSleepSeconds: Int) -> Int {
        let lookahead = min(max(0, postSleepSeconds), maximumPostSleepSeconds)
        let (end, overflow) = sleepEnd.addingReportingOverflow(lookahead)
        return overflow ? Int.max : end
    }

    /// Counts integer UTC seconds with at least one retained CSV row. This is
    /// not proof that a sensor channel was valid, a band was worn, or all
    /// records that should exist were collected.
    struct IntervalCoverage: Equatable, Sendable {
        let startUnix: Int
        let endExclusiveUnix: Int
        private(set) var observedTimestampSeconds = 0
        private(set) var firstObservedUnix: Int? = nil
        private(set) var lastObservedUnix: Int? = nil

        init(startUnix: Int, endExclusiveUnix: Int) {
            self.startUnix = startUnix
            self.endExclusiveUnix = endExclusiveUnix
        }

        var intervalSeconds: Int? {
            let (seconds, overflow) = endExclusiveUnix.subtractingReportingOverflow(startUnix)
            return !overflow && seconds >= 0 ? seconds : nil
        }

        var secondsWithoutRetainedRows: Int? {
            guard let intervalSeconds, observedTimestampSeconds <= intervalSeconds else { return nil }
            return intervalSeconds - observedTimestampSeconds
        }

        // The renderer calls this in the same timestamp order as CSV rows.
        fileprivate mutating func observe(_ unix: Int) {
            guard startUnix <= unix, unix < endExclusiveUnix, lastObservedUnix != unix else { return }
            if firstObservedUnix == nil { firstObservedUnix = unix }
            lastObservedUnix = unix
            observedTimestampSeconds += 1
        }
    }

    struct Coverage: Equatable, Sendable {
        let requestedPreSeconds: Int
        let requestedPostSeconds: Int
        let recordedTimezoneIdentifier: String?
        let pre: IntervalCoverage
        let saved: IntervalCoverage
        let post: IntervalCoverage
    }

    struct RenderedCSV {
        let text: String
        let coverage: Coverage
    }

    struct LocalExport: Sendable {
        let url: URL
        let coverage: Coverage
    }

    /// Local presentation ownership, not a sensor/device or file receipt.
    /// The view invalidates its live request on a changed selection; a late
    /// completion must still match that request and the exact saved session.
    struct PresentationRequest: Equatable {
        let id: UUID
        private(set) var isCurrent = true

        init(id: UUID) { self.id = id }

        mutating func invalidate() { isCurrent = false }

        func permitsPublication(current: PresentationRequest?, requestedSession: SleepSession,
                                selectedSession: SleepSession?, cancelled: Bool) -> Bool {
            guard !cancelled, isCurrent, let current, current.isCurrent,
                  current.id == id, let selectedSession else { return false }
            return selectedSession == requestedSession
        }
    }

    static func csv(samples: [V18Sample], session: SleepSession,
                    preSleepSeconds: Int = 0, postSleepSeconds: Int = 0) throws -> String {
        try render(samples: samples, session: session, preSleepSeconds: preSleepSeconds,
                   postSleepSeconds: postSleepSeconds).text
    }

    /// The coverage receipt is calculated from the exact rows emitted to the
    /// legacy CSV, in the same pass. It neither extends the query nor changes
    /// the CSV format or the saved session.
    static func render(samples: [V18Sample], session: SleepSession,
                       preSleepSeconds: Int = 0, postSleepSeconds: Int = 0) throws -> RenderedCSV {
        // Clamp before subtraction so an imported/corrupt extreme timestamp
        // cannot trap the diagnostic exporter on integer underflow.
        let lookback = min(max(0, preSleepSeconds), 3600)
        let (candidateLowerBound, overflow) = session.startUnix.subtractingReportingOverflow(lookback)
        let lowerBound = overflow ? Int.min : candidateLowerBound
        // Do not label an invalid/empty edited night as a valid export window.
        guard session.startUnix < session.endUnix else { throw ExportError.noNight }
        let upperBound = contextEnd(session.endUnix, postSleepSeconds: postSleepSeconds)
        let rows = samples.filter { lowerBound <= $0.unix && $0.unix < upperBound }
            .sorted {
                if $0.unix != $1.unix { return $0.unix < $1.unix }
                if $0.header.subsecQ15 != $1.header.subsecQ15 {
                    return $0.header.subsecQ15 < $1.header.subsecQ15
                }
                return $0.header.recordIndex < $1.header.recordIndex
            }
        guard !rows.isEmpty else { throw ExportError.noSamples }
        var pre = IntervalCoverage(startUnix: lowerBound, endExclusiveUnix: session.startUnix)
        var saved = IntervalCoverage(startUnix: session.startUnix, endExclusiveUnix: session.endUnix)
        var post = IntervalCoverage(startUnix: session.endUnix, endExclusiveUnix: upperBound)
        let segments = session.staging.segments.sorted { $0.startUnix < $1.startUnix }
        var segmentIndex = 0
        var result = "window_start_unix,window_end_unix,algorithm_version,unix,record_index,subsec_q15,heart_rate_bpm,rr_ms,dynamic_accel_g,gravity_x_g,gravity_y_g,gravity_z_g,band_state,hr_quality_flags,estimated_stage,skin_temp_c,temp_aux1_c,temp_aux2_c,spo2_candidate_raw,spo2_candidate_pct,spo2_candidate_kind,cardiac_flags,signal_quality_log_variance,step_motion_counter,activity_class,wearing\n"
        func number(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "" }
            return String(value)
        }
        for sample in rows {
            if sample.unix < session.startUnix {
                pre.observe(sample.unix)
            } else if sample.unix < session.endUnix {
                saved.observe(sample.unix)
            } else {
                post.observe(sample.unix)
            }
            while segmentIndex < segments.count && segments[segmentIndex].endUnix <= sample.unix { segmentIndex += 1 }
            let stage: String
            if session.startUnix <= sample.unix, sample.unix < session.endUnix,
               segmentIndex < segments.count,
               segments[segmentIndex].startUnix <= sample.unix,
               sample.unix < segments[segmentIndex].endUnix {
                stage = segments[segmentIndex].stage.rawValue
            } else { stage = "" }
            var fields: [String] = []
            fields.reserveCapacity(26)
            fields.append(String(session.startUnix))
            fields.append(String(session.endUnix))
            fields.append(String(session.version))
            fields.append(String(sample.unix))
            fields.append(String(sample.header.recordIndex))
            fields.append(String(sample.header.subsecQ15))
            fields.append(String(sample.heartRate))
            fields.append(sample.rrIntervalsMS.map { String($0) }.joined(separator: "|"))
            fields.append(number(sample.dynamicAccelG))
            fields.append(number(sample.gravityXG))
            fields.append(number(sample.gravityYG))
            fields.append(number(sample.gravityZG))
            fields.append(sample.sleepState.map { String($0) } ?? "")
            fields.append(sample.hrQualityFlags.map { String($0) } ?? "")
            fields.append(stage)
            fields.append(number(sample.skinTempC))
            fields.append(number(sample.tempAux1C))
            fields.append(number(sample.tempAux2C))
            fields.append(sample.spo2CandidateRaw.map { String($0) } ?? "")
            fields.append(sample.spo2CandidatePct.map { String($0) } ?? "")
            fields.append(sample.spo2CandidateKind.rawValue)
            fields.append(sample.cardiacFlags.map { String($0) } ?? "")
            fields.append(number(sample.signalQualityLogVariance))
            fields.append(sample.stepCounter.map { String($0) } ?? "")
            fields.append(sample.activityClass.map { String($0) } ?? "")
            fields.append(sample.wearing ? "1" : "0")
            result += fields.joined(separator: ",") + "\n"
        }
        let recordedTimezone = session.timezoneIdentifier.flatMap {
            TimeZone(identifier: $0) == nil ? nil : $0
        }
        return RenderedCSV(text: result, coverage: Coverage(
            requestedPreSeconds: max(0, preSleepSeconds), requestedPostSeconds: max(0, postSleepSeconds),
            recordedTimezoneIdentifier: recordedTimezone, pre: pre, saved: saved, post: post))
    }

    static func write(samples: [V18Sample], session: SleepSession, directory: URL,
                      preSleepSeconds: Int = 0, postSleepSeconds: Int = 0) throws -> URL {
        try writeWithCoverage(samples: samples, session: session, directory: directory,
                              preSleepSeconds: preSleepSeconds, postSleepSeconds: postSleepSeconds).url
    }

    static func writeWithCoverage(samples: [V18Sample], session: SleepSession, directory: URL,
                                  preSleepSeconds: Int = 0, postSleepSeconds: Int = 0) throws -> LocalExport {
        let rendered = try render(samples: samples, session: session,
                                  preSleepSeconds: preSleepSeconds, postSleepSeconds: postSleepSeconds)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("sleep-\(session.startUnix)-\(session.endUnix)-\(UUID().uuidString).csv")
        try Data(rendered.text.utf8).write(to: url, options: .atomic)
        return LocalExport(url: url, coverage: rendered.coverage)
    }
}
