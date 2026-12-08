import Foundation

/// Descriptive same-window replay against the owner's official export.
/// A WHOOP value is a comparator, never clinical ground truth or a local reading.
/// No regression fit, offset, red/IR calibration or score mutation occurs here.
enum NightVitalReferenceAudit {
    struct Reference: Codable, Equatable, Sendable {
        let startUnix: Int
        let endUnixExclusive: Int
        let temperatureC: Double?
        let oxygenPct: Double?
    }

    struct Night: Codable, Equatable, Sendable {
        let reference: Reference
        let retainedSeconds: Int
        let expectedSeconds: Int
        let skinEligibleSeconds: Int
        let skinMedianCandidateC: Double?
        let auxiliary61MedianCandidateC: Double?
        let auxiliary63MedianCandidateC: Double?
        let oxygenRawByteCounts: [Int: Int]
        let oxygenMeanCandidate: Double?
        let oxygenCandidateSeconds: Int
        let oxygenBurstMedianCandidate: Double?
        let oxygenObservedBursts: Int
        let oxygenAcceptedBursts: Int
        let oxygenHighSignalCandidate: Double?
        let oxygenHighSignalSeconds: Int
        let oxygenHighSignalEligibleSeconds: Int
    }

    struct Comparison: Codable, Equatable, Sendable {
        let pairedNights: Int
        let meanAbsoluteDifference: Double?
        let signedMeanDifference: Double?
    }

    struct Report: Codable, Equatable, Sendable {
        var referenceNights = 0
        var ambiguousNights = 0
        var overlappingArchiveNights = 0
        var nights: [Night] = []
        var complete = true
        var skinComparison = Comparison(pairedNights: 0, meanAbsoluteDifference: nil, signedMeanDifference: nil)
        var oxygenMeanComparison = Comparison(pairedNights: 0, meanAbsoluteDifference: nil, signedMeanDifference: nil)
        var oxygenBurstComparison = Comparison(pairedNights: 0, meanAbsoluteDifference: nil, signedMeanDifference: nil)
        var oxygenHighSignalComparison = Comparison(pairedNights: 0, meanAbsoluteDifference: nil, signedMeanDifference: nil)
    }

    /// Accept only explicit units from physiological_cycles and explicit
    /// night bounds. Resolve timezone from the actual source row, not today.
    /// Duplicate identical references collapse. Conflicting rows for a wake
    /// date are excluded rather than cherry-picked for better agreement.
    static func references(_ sources: [String: [WhoopCSVImport.SupplementalRecord]],
                           now: Date = Date()) -> (rows: [Reference], ambiguous: Int) {
        var byDay: [String: [Reference]] = [:]
        for record in sources["physiological_cycles"] ?? [] {
            let fields = Dictionary(grouping: record.fields, by: { WhoopImportedHistory.normalized($0.key) })
            func value(_ name: String) -> String? {
                let nonempty = Set((fields[WhoopImportedHistory.normalized(name)] ?? [])
                    .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty })
                return nonempty.count == 1 ? nonempty.first : nil
            }
            if let source = fields["source"],
               source.contains(where: { let s = $0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                   return !s.isEmpty && s != "whoop" }) { continue }
            if let nap = value("Nap"), ["true", "yes", "1"].contains(nap.lowercased()) { continue }
            guard let wake = value("Wake onset"), let day = WhoopImportedHistory.dateKey(wake),
                  let start = WhoopImportedHistory.timestamp(value("Sleep onset"), timezone: value("Cycle timezone")),
                  let end = WhoopImportedHistory.timestamp(wake, timezone: value("Cycle timezone")),
                  start >= 0, end > start, end - start <= 86_400,
                  Double(end) <= now.timeIntervalSince1970 else { continue }
            func number(_ name: String, _ range: ClosedRange<Double>) -> Double? {
                guard let raw = value(name), let v = Double(raw), v.isFinite, range.contains(v) else { return nil }
                return v
            }
            let temp = number("Skin temp (celsius)", 20...43)
            let oxygen = number("Blood oxygen %", 70...100)
            guard temp != nil || oxygen != nil else { continue }
            byDay[day, default: []].append(Reference(startUnix: start, endUnixExclusive: end,
                                                     temperatureC: temp, oxygenPct: oxygen))
        }
        var ambiguous = 0
        var rows: [Reference] = []
        for group in byDay.values {
            guard let first = group.first, group.allSatisfy({ $0 == first }) else {
                ambiguous += 1
                continue
            }
            rows.append(first)
        }
        // Also reject physically overlapping reference windows with different
        // date labels: they cannot be independent nights for comparison.
        let sorted = rows.sorted { $0.startUnix < $1.startUnix }
        var overlaps = Set<Int>()
        var frontier: Int?
        var ownerIndex: Int?
        for i in sorted.indices {
            if let frontier, sorted[i].startUnix < frontier, let ownerIndex {
                overlaps.insert(ownerIndex)
                overlaps.insert(i)
            }
            if frontier == nil || sorted[i].endUnixExclusive > frontier! {
                frontier = sorted[i].endUnixExclusive
                ownerIndex = i
            }
        }
        return (sorted.enumerated().filter { !overlaps.contains($0.offset) }.map(\.element),
                ambiguous + overlaps.count)
    }

    static func evaluate(_ reference: Reference, samples: [V18Sample]) -> Night {
        let rows = HistoricalCaptureRecovery.merged(samples.filter {
            reference.startUnix <= $0.unix && $0.unix < reference.endUnixExclusive
        }).values.sorted { $0.unix < $1.unix }
        // Match NightTemperature's existing qualified motion and range policy.
        // Do not mix auxiliary channels or calibrate a temperature offset.
        let skin = rows.compactMap { row -> Double? in
            guard row.wearing, (35...220).contains(row.heartRate),
                  let motion = row.dynamicAccelG, motion.isFinite,
                  (0...Hrv.restingQuietAccelG).contains(motion),
                  let temp = row.skinTempC, temp.isFinite, (20...43).contains(temp) else { return nil }
            return temp
        }
        let calibration = SensorCalibrationResearch.nightEvidence(samples: rows,
            startUnix: reference.startUnix, endUnix: reference.endUnixExclusive)
        let mean = Recovery.spo2Summary(rows)
        let bursts = OxygenWindowEvidence.calculate(rows)
        let high = OxygenHighSignalEvidence.calculate(rows)
        return Night(reference: reference, retainedSeconds: rows.count,
            expectedSeconds: reference.endUnixExclusive - reference.startUnix,
            skinEligibleSeconds: skin.count,
            skinMedianCandidateC: skin.count >= 300 ? Stats.median(skin) : nil,
            auxiliary61MedianCandidateC: calibration.temperatureChannels.first(where: { $0.source == "v18-offset61-decoded-auxiliary" })?.decodedMedian,
            auxiliary63MedianCandidateC: calibration.temperatureChannels.first(where: { $0.source == "v18-aux2-decoded-auxiliary" })?.decodedMedian,
            oxygenRawByteCounts: calibration.oxygenRawByteCounts,
            oxygenMeanCandidate: mean.pct, oxygenCandidateSeconds: mean.readings,
            oxygenBurstMedianCandidate: bursts.candidateMean, oxygenObservedBursts: bursts.observedWindows,
            oxygenAcceptedBursts: bursts.acceptedWindows,
            oxygenHighSignalCandidate: high.candidateMean, oxygenHighSignalSeconds: high.acceptedSeconds,
            oxygenHighSignalEligibleSeconds: high.eligibleSeconds)
    }

    private static func compare(_ rows: [Night], local: (Night) -> Double?,
                                reference: (Night) -> Double?) -> Comparison {
        let differences = rows.compactMap { row -> Double? in
            guard let a = local(row), let b = reference(row), a.isFinite, b.isFinite else { return nil }
            return a - b
        }
        return Comparison(pairedNights: differences.count,
            meanAbsoluteDifference: differences.isEmpty ? nil : Stats.mean(differences.map { abs($0) }),
            signedMeanDifference: differences.isEmpty ? nil : Stats.mean(differences))
    }

    /// Query the exact official night from existing V18 history, independent
    /// of STRAP's boundary detector. Bounded, one night at a time. There is
    /// no cross-night snapshot guarantee while the archive is changing.
    static func run(sources: [String: [WhoopCSVImport.SupplementalRecord]],
                    database: HistoryDatabase, now: Date = Date(), maximumNights: Int = 60,
                    shouldContinue: () -> Bool = { true }) throws -> Report {
        let parsed = references(sources, now: now)
        var report = Report()
        report.referenceNights = parsed.rows.count
        report.ambiguousNights = parsed.ambiguous
        guard let bounds = try database.researchSampleBounds() else { return report }
        let overlapping = parsed.rows.filter { $0.startUnix <= bounds.upperBound && $0.endUnixExclusive > bounds.lowerBound }
        report.overlappingArchiveNights = overlapping.count
        let limit = min(120, max(1, maximumNights))
        if overlapping.count > limit { report.complete = false }
        for ref in overlapping.suffix(limit) {
            guard shouldContinue() else { report.complete = false; break }
            let samples = try database.samples(from: ref.startUnix, through: ref.endUnixExclusive - 1)
            guard shouldContinue() else { report.complete = false; break }
            // Explicit zero coverage is retained in the report; no missing
            // night becomes a zero-valued physiological observation.
            report.nights.append(evaluate(ref, samples: samples))
        }
        report.skinComparison = compare(report.nights, local: { $0.skinMedianCandidateC }, reference: { $0.reference.temperatureC })
        report.oxygenMeanComparison = compare(report.nights, local: { $0.oxygenMeanCandidate }, reference: { $0.reference.oxygenPct })
        report.oxygenBurstComparison = compare(report.nights, local: { $0.oxygenBurstMedianCandidate }, reference: { $0.reference.oxygenPct })
        report.oxygenHighSignalComparison = compare(report.nights, local: { $0.oxygenHighSignalCandidate }, reference: { $0.reference.oxygenPct })
        return report
    }
}
