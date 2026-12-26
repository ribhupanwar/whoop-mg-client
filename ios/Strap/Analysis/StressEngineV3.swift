import Foundation

/// Independent patent-inspired research model. US20240188865A1 describes
/// adaptive HR/HRV weighting and motion correction, not production weights.
/// Every numerical gate and mapping below is a STRAP research choice.
enum StressEngineV3 {
    static let version = "percentile-hybrid-v3.1"
    static let horizon = 86_400
    static let window = 300
    static let cadence = 60

    struct Reference: Codable, Equatable {
        let hr: [Double]
        let lnRMSSD: [Double]
        let days: Int
        let endUnix: Int
    }
    struct Point: Codable, Equatable {
        let unix: Int
        let index: Double
        let hr: Double
        let rmssd: Double?
        let motionG: Double?
        let hrWeight: Double
        let source: String
        let confidence: String
    }
    struct Report: Codable, Equatable {
        let model: String
        let reference: Reference?
        let points: [Point]
        let reason: String?
    }
    private struct Evidence {
        let hr: Double
        let rmssd: Double?
        let motion: Double?
    }

    /// Mid-rank empirical CDF: ties do not create artificial extremes.
    static func percentile(_ value: Double, in distribution: [Double]) -> Double? {
        guard value.isFinite, !distribution.isEmpty,
              distribution.allSatisfy({ $0.isFinite }) else { return nil }
        let below = distribution.filter { $0 < value }.count
        let equal = distribution.filter { $0 == value }.count
        return (Double(below) + 0.5 * Double(equal)) / Double(distribution.count)
    }

    static func score(hr: Double, rmssd: Double?, motion: Double?, reference: Reference,
                      unix: Int, source: String, provisional: Bool = false) -> Point? {
        guard reference.days >= 3, reference.hr.count >= 18, reference.lnRMSSD.count >= 18,
              unix >= reference.endUnix, Double(unix) - Double(reference.endUnix) <= 2 * Double(horizon),
              hr.isFinite, (35...220).contains(hr),
              let hp = percentile(hr, in: reference.hr) else { return nil }
        if let motion {
            guard motion.isFinite, (0...0.30).contains(motion) else { return nil }
        } else if !provisional {
            return nil
        }
        let hrScore = 3 * hp
        let hrvScore = rmssd.flatMap { value -> Double? in
            guard value.isFinite, value > 0,
                  let p = percentile(log(value), in: reference.lnRMSSD) else { return nil }
            return 3 * (1 - p)
        }
        // Near/below quiet personal HR, weight HR more. The curve is a
        // transparent heuristic, not an extracted proprietary coefficient.
        let quiet = Stats.median(reference.hr)
        let weight = hrvScore == nil ? 1.0 : 0.5 + 0.3 * max(0, min(1, (quiet + 10 - hr) / 10))
        guard hrvScore != nil || !provisional else { return nil }
        let combined = weight * hrScore + (1 - weight) * (hrvScore ?? 0)
        // Unknown motion is never labelled corrected. Provisional live
        // scores are explicitly low-confidence and never persisted.
        let factor = motion.map { 1 / (1 + 3 * $0) } ?? 1
        return Point(unix: unix, index: Stats.rounded(max(0, min(3, combined * factor)), 2),
            hr: hr, rmssd: rmssd, motionG: motion, hrWeight: weight,
            source: source, confidence: provisional || hrvScore == nil ? "low" : "medium")
    }

    private static func evidence<C: Collection>(_ rows: C) -> Evidence? where C.Element == V18Sample {
        let valid = rows.filter { $0.wearing && (35...220).contains($0.heartRate) }
        guard valid.count >= 180, valid.count == rows.count,
              let first = valid.first, let last = valid.last,
              last.unix - first.unix >= 179 else { return nil }
        let motion = valid.compactMap { $0.dynamicAccelG }.filter { $0.isFinite && $0 >= 0 }
        guard motion.count >= 150, motion.count * 5 >= valid.count * 4 else { return nil }
        let motionMean = Stats.mean(motion)
        let duration = valid.reduce(0.0) { sum, row in
            sum + Double(row.rrIntervalsMS.filter { (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0) }.reduce(0, +)) / 1000
        }
        var rmssd: Double?
        if duration >= 120, duration <= Double(last.unix - first.unix + 1) * 1.05 {
            let result = Hrv.fromSamples(valid)
            if result.nnBeats >= 60, let value = result.rmssdMS, value.isFinite, value > 0 {
                rmssd = value
            }
        }
        return Evidence(hr: Stats.median(valid.map { Double($0.heartRate) }), rmssd: rmssd, motion: motionMean)
    }

    /// Strict canonical rows can share storage; other callers retain the
    /// prior RR-quality replay priority (including first-record ties).
    private static func orderedRRQualitySamples(_ samples: [V18Sample], from start: Int, before end: Int)
        -> ArraySlice<V18Sample> {
        if zip(samples, samples.dropFirst()).allSatisfy({ $0.0.unix < $0.1.unix }) {
            let lower = samples.firstIndex(where: { $0.unix >= start }) ?? samples.endIndex
            let upper = samples.firstIndex(where: { $0.unix >= end }) ?? samples.endIndex
            return lower < upper ? samples[lower..<upper] : []
        }
        var unique: [Int: V18Sample] = [:]
        for row in samples where row.unix >= start && row.unix < end {
            if let old = unique[row.unix],
               !Hrv.preferRetransmittedRR(row.rrIntervalsMS, over: old.rrIntervalsMS) { continue }
            unique[row.unix] = row
        }
        return unique.values.sorted { $0.unix < $1.unix }[...]
    }

    /// A sorted unique second belongs to a contiguous bucket range.
    /// Preserve absolute bucket alignment and iteration order.
    private static func bucketRanges(_ ordered: ArraySlice<V18Sample>, seconds: Int) -> [Int: Range<Int>] {
        var ranges: [Int: Range<Int>] = [:]
        var start = ordered.startIndex
        var previous: Int?
        for index in ordered.indices {
            let key = ordered[index].unix / seconds
            if let previous, key != previous {
                ranges[previous] = start..<index
                start = index
            }
            previous = key
        }
        if let previous { ranges[previous] = start..<ordered.endIndex }
        return ranges
    }

    /// Build a reusable 14-day past-only calibration reference using a bounded
    /// per-day sample loader so multi-day SQLite reads never load 14 days of
    /// full V18 structs into memory simultaneously.
    static func buildBoundedCalibrationReference(
        nowUnix: Int,
        sleep: [(start: Int, end: Int)],
        workouts: [(start: Int, end: Int)],
        calendar: Calendar = .current,
        loadDay: (_ startUnix: Int, _ endUnix: Int) -> [V18Sample]
    ) -> Reference? {
        let cutoff = nowUnix - horizon
        let calibrationEnd = cutoff - window
        let totalStart = calibrationEnd - 14 * horizon
        func overlaps(_ begin: Int, _ end: Int, _ spans: [(start: Int, end: Int)]) -> Bool {
            spans.contains { $0.start < end && $0.end >= begin }
        }
        var byDay: [String: [Evidence]] = [:]
        var cursor = totalStart
        while cursor < calibrationEnd {
            let chunkEnd = min(calibrationEnd, cursor + horizon)
            autoreleasepool {
                let rawRows = loadDay(cursor, chunkEnd - 1)
                let ordered = orderedRRQualitySamples(rawRows, from: cursor, before: chunkEnd)
                let grouped = bucketRanges(ordered, seconds: window)
                for key in grouped.keys.sorted() {
                    let begin = key * window, end = begin + window
                    guard begin >= totalStart, end <= calibrationEnd,
                          !overlaps(begin, end, sleep), !overlaps(begin, end, workouts),
                          let range = grouped[key], let e = evidence(ordered[range]),
                          let motion = e.motion, motion <= 0.10, e.rmssd != nil else { continue }
                    let day = calendar.dateKey(for: Date(timeIntervalSince1970: Double(begin)))
                    byDay[day, default: []].append(e)
                }
            }
            cursor = chunkEnd
        }
        let eligible = byDay.filter { $0.value.count >= 6 }
        let calibration = eligible.keys.sorted().flatMap { eligible[$0] ?? [] }
        guard eligible.count >= 3, calibration.count >= 18 else { return nil }
        return Reference(hr: calibration.map(\.hr).sorted(),
            lnRMSSD: calibration.compactMap { $0.rmssd.map(log) }.sorted(),
            days: eligible.count, endUnix: calibrationEnd)
    }

    /// Build a reusable 14-day past-only calibration reference from historical samples.
    static func buildCalibrationReference(
        samples: [V18Sample], sleep: [(start: Int, end: Int)],
        workouts: [(start: Int, end: Int)], nowUnix: Int,
        calendar: Calendar = .current
    ) -> Reference? {
        let cutoff = nowUnix - horizon
        let calibrationEnd = cutoff - window
        let start = calibrationEnd - 14 * horizon
        let ordered = orderedRRQualitySamples(samples, from: start, before: calibrationEnd)
        return buildCalibrationReference(ordered: ordered, sleep: sleep, workouts: workouts,
                                         nowUnix: nowUnix, calendar: calendar)
    }

    private static func buildCalibrationReference(
        ordered: ArraySlice<V18Sample>, sleep: [(start: Int, end: Int)],
        workouts: [(start: Int, end: Int)], nowUnix: Int, calendar: Calendar
    ) -> Reference? {
        let cutoff = nowUnix - horizon
        let calibrationEnd = cutoff - window
        let start = calibrationEnd - 14 * horizon
        func overlaps(_ begin: Int, _ end: Int, _ spans: [(start: Int, end: Int)]) -> Bool {
            spans.contains { $0.start < end && $0.end >= begin }
        }
        let historical = bucketRanges(ordered, seconds: window)
        var byDay: [String: [Evidence]] = [:]
        for key in historical.keys.sorted() {
            let begin = key * window, end = begin + window
            guard begin >= start, end <= calibrationEnd,
                  !overlaps(begin, end, sleep), !overlaps(begin, end, workouts),
                  let range = historical[key], let e = evidence(ordered[range]),
                  let motion = e.motion, motion <= 0.10, e.rmssd != nil else { continue }
            let day = calendar.dateKey(for: Date(timeIntervalSince1970: Double(begin)))
            byDay[day, default: []].append(e)
        }
        let eligible = byDay.filter { $0.value.count >= 6 }
        let calibration = eligible.keys.sorted().flatMap { eligible[$0] ?? [] }
        guard eligible.count >= 3, calibration.count >= 18 else { return nil }
        return Reference(hr: calibration.map(\.hr).sorted(),
            lnRMSSD: calibration.compactMap { $0.rmssd.map(log) }.sorted(),
            days: eligible.count, endUnix: calibrationEnd)
    }

    static func isValidCachedReference(_ ref: Reference?, nowUnix: Int) -> Bool {
        guard let ref, ref.days >= 3, ref.hr.count >= 18, ref.lnRMSSD.count >= 18,
              ref.endUnix > 0,
              Double(ref.endUnix) <= Double(nowUnix) - Double(horizon) - Double(window),
              Double(nowUnix) - Double(ref.endUnix) <= 2 * Double(horizon),
              ref.hr.allSatisfy({ $0.isFinite && $0 > 0 }),
              ref.lnRMSSD.allSatisfy({ $0.isFinite }) else { return false }
        return true
    }

    /// Fixed past-only calibration for the displayed 24h. Nonoverlapping
    /// calibration windows avoid overweighting duplicate rolling windows.
    /// Each scored window ends at a minute boundary and never sees future rows.
    static func build(samples: [V18Sample], sleep: [(start: Int, end: Int)],
                      workouts: [(start: Int, end: Int)], nowUnix: Int,
                      calendar: Calendar = .current,
                      cachedReference: Reference? = nil) -> Report {
        let cutoff = nowUnix - horizon
        // Leave a full cardiac-window buffer between calibration and scoring.
        let calibrationEnd = cutoff - window
        let start = calibrationEnd - 14 * horizon
        let ordered = orderedRRQualitySamples(samples, from: start, before: nowUnix)
        func overlaps(_ begin: Int, _ end: Int, _ spans: [(start: Int, end: Int)]) -> Bool {
            spans.contains { $0.start < end && $0.end >= begin }
        }
        let freshReference = buildCalibrationReference(
            ordered: ordered.prefix { $0.unix < calibrationEnd },
            sleep: sleep, workouts: workouts, nowUnix: nowUnix, calendar: calendar
        )
        let resolvedReference: Reference?
        if let cachedReference, isValidCachedReference(cachedReference, nowUnix: nowUnix),
           cachedReference.days > (freshReference?.days ?? 0) {
            resolvedReference = cachedReference
        } else {
            resolvedReference = freshReference
                ?? (isValidCachedReference(cachedReference, nowUnix: nowUnix) ? cachedReference : nil)
        }
        guard let reference = resolvedReference else {
            return Report(model: version, reference: nil, points: [],
                reason: "Needs three prior days of qualified quiet-awake HR/RR windows")
        }
        let recent = ordered.drop(while: { $0.unix < cutoff - window })
        let minutes = bucketRanges(recent, seconds: cadence)
        var points: [Point] = []
        let firstEnd = (cutoff / cadence + 1) * cadence
        let lastEnd = nowUnix / cadence * cadence
        if firstEnd <= lastEnd {
            for end in stride(from: firstEnd, through: lastEnd, by: cadence) {
                let begin = end - window
                guard !overlaps(begin, end, workouts) else { continue }
                let rows = (begin / cadence..<end / cadence).flatMap { key -> ArraySlice<V18Sample> in
                    guard let range = minutes[key] else { return [] }
                    return recent[range]
                }
                guard let e = evidence(rows),
                      let point = score(hr: e.hr, rmssd: e.rmssd, motion: e.motion,
                        reference: reference, unix: end, source: "Historical V18") else { continue }
                points.append(point)
            }
        }
        return Report(model: version, reference: reference, points: points,
            reason: points.isEmpty ? "No qualifying recent motion/cardiac windows" : nil)
    }

    /// Live receipt evidence is isolated by transport and never joins gaps.
    /// Missing full-window motion is explicitly provisional, not quiet wear.
    static func live(windows: LiveRRSourceWindows, reference: Reference, nowUnix: Int,
                     onWrist: Bool, workoutActive: Bool) -> Point? {
        guard onWrist, !workoutActive else { return nil }
        let sources = windows.samplesBySource(at: nowUnix)
        let choices = windows.coverage(at: nowUnix).filter {
            $0.observedSeconds >= 180 && $0.longestContiguousSeconds >= 60 &&
            $0.beatDurationSeconds >= 120 &&
            $0.beatDurationSeconds <= Double($0.spanSeconds) * 1.05 &&
            (0...10).contains(nowUnix - $0.latestUnix)
        }.sorted {
            $0.observedSeconds == $1.observedSeconds ? $0.source < $1.source : $0.observedSeconds > $1.observedSeconds
        }
        for choice in choices {
            guard let rows = sources[choice.source] else { continue }
            let hr = rows.map(\.heartRate).filter { (35...220).contains($0) }
            let result = Hrv.fromLiveSamples(rows)
            guard hr.count >= 180, result.nnBeats >= 60,
                  let rmssd = result.rmssdMS, rmssd > 0 else { continue }
            if let p = score(hr: Stats.median(hr.map(Double.init)), rmssd: rmssd,
                motion: nil, reference: reference, unix: choice.latestUnix,
                source: choice.source, provisional: true) { return p }
        }
        return nil
    }
}
