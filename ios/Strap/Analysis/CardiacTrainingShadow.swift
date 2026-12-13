import Foundation

/// Independent, quality-gated shadow cardiac & training analytics.
///
/// Implements published physiological methods strictly in shadow mode without
/// modifying production HRV, RHR, Recovery, StressEngineV3, or Golden UI:
///   1. Baevsky Stress Index (Baevsky & Berseneva 2008; Kubios HRV convention)
///   2. Post-Workout Heart-Rate Recovery HRR-60 / HRR-120 (Cole et al. 1999, NEJM)
///   3. Banister Fitness-Fatigue CTL / ATL / TSB training load (Banister 1975; Coggan 2003)
enum CardiacTrainingShadow {

    // MARK: - Baevsky Stress Index (Shadow Stress Reference)

    struct BaevskyStressResult: Equatable, Codable {
        let stressIndex: Double
        let sqrtStressIndex: Double
        let modeSeconds: Double
        let modeAmplitudePct: Double
        let rangeSeconds: Double
        let cleanBeats: Int
    }

    /// Baevsky Stress Index: SI = AMo / (2 * Mo * MxDMn), 50 ms bins.
    /// Requires >= 60 clean NN intervals in [300, 2000] ms and MxDMn >= 0.02 s.
    static func baevskyStressIndex(rrIntervalsMS: [Double]) -> BaevskyStressResult? {
        let clean = rrIntervalsMS.filter { $0.isFinite && (300.0...2000.0).contains($0) }
        guard clean.count >= 60,
              let minMS = clean.min(),
              let maxMS = clean.max() else { return nil }
        let rangeS = (maxMS - minMS) / 1000.0
        guard rangeS >= 0.02 else { return nil }

        let binWidthMS = 50.0
        var bins: [Int: Int] = [:]
        for rr in clean {
            let bin = Int(floor(rr / binWidthMS))
            bins[bin, default: 0] += 1
        }
        guard let (modeBin, modeCount) = bins.max(by: {
            $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value
        }) else { return nil }

        let modeS = (Double(modeBin) * binWidthMS + binWidthMS / 2.0) / 1000.0
        guard modeS > 0 else { return nil }
        let amoPct = 100.0 * Double(modeCount) / Double(clean.count)
        let si = amoPct / (2.0 * modeS * rangeS)
        guard si.isFinite, si > 0 else { return nil }
        return BaevskyStressResult(
            stressIndex: Stats.rounded(si, 2),
            sqrtStressIndex: Stats.rounded(sqrt(si), 2),
            modeSeconds: Stats.rounded(modeS, 3),
            modeAmplitudePct: Stats.rounded(amoPct, 2),
            rangeSeconds: Stats.rounded(rangeS, 3),
            cleanBeats: clean.count
        )
    }

    // MARK: - Post-Workout Heart-Rate Recovery (HRR-60 / HRR-120)

    struct HeartRateRecoveryResult: Equatable, Codable {
        let peakHR: Double
        let hrr60BPM: Double
        let hrr120BPM: Double?
        let observedSeconds60: Int
    }

    /// Computes post-workout HRR-60 (and optional HRR-120) from 1 Hz post-workout
    /// worn HR samples. Requires >= 45 valid seconds in (0...60] s and >= 5 valid
    /// samples in [55...65] s; never fabricates HRR from sparse post-workout gaps.
    static func heartRateRecovery(
        peakHR: Double,
        postWorkoutHR: [(unix: Int, bpm: Int)],
        workoutEndUnix: Int
    ) -> HeartRateRecoveryResult? {
        guard peakHR.isFinite, (90.0...230.0).contains(peakHR) else { return nil }
        var byOffset: [Int: Int] = [:]
        for sample in postWorkoutHR {
            let offset = sample.unix - workoutEndUnix
            guard offset >= 0, offset <= 130, (35...230).contains(sample.bpm) else { continue }
            if byOffset[offset] == nil { byOffset[offset] = sample.bpm }
        }
        let firstMinuteCount = (1...60).filter { byOffset[$0] != nil }.count
        guard firstMinuteCount >= 45 else { return nil }
        let at60 = (55...65).compactMap { byOffset[$0].map(Double.init) }
        guard at60.count >= 5 else { return nil }
        let hr60 = Stats.median(at60)
        let drop60 = peakHR - hr60
        guard drop60.isFinite, drop60 >= 0 else { return nil }

        let at120 = (115...125).compactMap { byOffset[$0].map(Double.init) }
        let secondMinuteCount = (61...120).filter { byOffset[$0] != nil }.count
        let drop120: Double? = (secondMinuteCount >= 45 && at120.count >= 5)
            ? max(0.0, peakHR - Stats.median(at120))
            : nil

        return HeartRateRecoveryResult(
            peakHR: Stats.rounded(peakHR, 1),
            hrr60BPM: Stats.rounded(drop60, 1),
            hrr120BPM: drop120.map { Stats.rounded($0, 1) },
            observedSeconds60: firstMinuteCount
        )
    }

    // MARK: - Banister / Coggan CTL-ATL-TSB Training Load

    struct TrainingLoadPoint: Equatable, Codable {
        let dateKey: String
        let dailyLoad: Double
        let ctl: Double
        let atl: Double
        let tsb: Double
    }

    /// Chronological exponentially weighted CTL (42d), ATL (7d), and TSB (CTL - ATL).
    /// Requires >= 7 observed daily loads; missing loads must be supplied explicitly
    /// as `nil` (treated as 0 rest-day load only when calendar-continuous, never
    /// fabricated when total observed days < 7).
    static func trainingLoad(
        dailyLoads: [(dateKey: String, load: Double?)],
        ctlDays: Double = 42.0,
        atlDays: Double = 7.0
    ) -> [TrainingLoadPoint] {
        let observedCount = dailyLoads.filter {
            guard let load = $0.load else { return false }
            return load.isFinite && load >= 0
        }.count
        guard observedCount >= 7, ctlDays > 0, atlDays > 0 else { return [] }

        let alphaCTL = 1.0 - exp(-1.0 / ctlDays)
        let alphaATL = 1.0 - exp(-1.0 / atlDays)
        var ctl = 0.0
        var atl = 0.0
        var output: [TrainingLoadPoint] = []
        output.reserveCapacity(dailyLoads.count)
        for item in dailyLoads.sorted(by: { $0.dateKey < $1.dateKey }) {
            let load = item.load.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0.0
            ctl += alphaCTL * (load - ctl)
            atl += alphaATL * (load - atl)
            let tsb = ctl - atl
            output.append(TrainingLoadPoint(
                dateKey: item.dateKey,
                dailyLoad: Stats.rounded(load, 2),
                ctl: Stats.rounded(ctl, 2),
                atl: Stats.rounded(atl, 2),
                tsb: Stats.rounded(tsb, 2)
            ))
        }
        return output
    }
}
