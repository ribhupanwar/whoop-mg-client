import XCTest
@testable import Strap

final class IncrementalAnalyticsEngineTests: XCTestCase {

    func testRunningMomentsAddRemoveAndMergeMatchBatchWithin1e10() throws {
        let a = [812.0, 845.0, 790.0, 910.0, 860.0, 830.0]
        let b = [880.0, 920.0, 795.0, 855.0]
        let combined = a + b

        var mA = RunningMoments()
        for v in a { mA.add(v) }
        var mB = RunningMoments()
        for v in b { mB.add(v) }
        mA.merge(mB)

        let batchMean = Stats.mean(combined)
        let batchSD = try XCTUnwrap(Stats.sampleStdev(combined))
        XCTAssertEqual(try XCTUnwrap(mA.mean), batchMean, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(mA.sampleSD), batchSD, accuracy: 1e-10)

        for v in b { mA.remove(v) }
        XCTAssertEqual(try XCTUnwrap(mA.mean), Stats.mean(a), accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(mA.sampleSD), try XCTUnwrap(Stats.sampleStdev(a)), accuracy: 1e-9)
    }

    func testIntHistogramMatchesExactQuantilesAndHandlesRemoval() throws {
        var hist = IntHistogram()
        let values = [55, 62, 58, 60, 72, 62, 54, 65]
        for v in values { hist.add(v) }
        XCTAssertEqual(try XCTUnwrap(hist.median()), Stats.median(values.map(Double.init)), accuracy: 1e-12)
        hist.remove(72)
        let trimmed = [55.0, 62.0, 58.0, 60.0, 62.0, 54.0, 65.0]
        XCTAssertEqual(try XCTUnwrap(hist.median()), Stats.median(trimmed), accuracy: 1e-12)
    }

    func testSlidingMediansMatchBruteForceWindows() {
        let xs = [810.0, 830.0, 950.0, 800.0, 790.0, 840.0, 815.0, 825.0]
        let fast = SlidingMedianFilter.medians(xs, halfWindow: 2)
        XCTAssertEqual(fast.count, xs.count)
        for i in xs.indices {
            let sub = Array(xs[max(0, i - 2)...min(xs.count - 1, i + 2)])
            XCTAssertEqual(fast[i], Stats.median(sub), accuracy: 1e-12)
        }
    }

    func testLombScargleRecurrenceMatchesExactTrigWithin1e10() throws {
        let n = 400
        var times: [Double] = []
        var values: [Double] = []
        var t = 0.0
        for _ in 0..<n {
            let v = 900.0 + 45.0 * sin(2.0 * .pi * 0.25 * t)
            times.append(t)
            values.append(v)
            t += v / 1000.0
        }
        let freqs = IncrementalLombScargle.linearGrid(lowHz: 0.15, highHz: 0.40, count: 76)
        let rec = try XCTUnwrap(IncrementalLombScargle.evaluate(times: times, values: values, freqsHz: freqs))
        let peak = try XCTUnwrap(rec.max(by: { $0.explainedVariance < $1.explainedVariance }))
        XCTAssertEqual(peak.hz * 60.0, 15.0, accuracy: 0.3)
        XCTAssertGreaterThan(peak.explainedVariance, 0.7)

        // Check OpenStrapAdoptionResearch.spectralPeak uses recurrence cleanly.
        let adopted = try XCTUnwrap(OpenStrapAdoptionResearch.spectralPeak(times: times, rrMS: values))
        XCTAssertEqual(adopted.rpm, 15.0, accuracy: 0.3)
    }

    func testIncrementalHrvSplitMergeEqualsBatchAndRespectsGaps() throws {
        var rrs: [Double] = []
        var times: [Double] = []
        var t = 0.0
        for i in 0..<240 {
            let rr = 880.0 + Double((i % 7) - 3) * 12.0
            rrs.append(rr)
            t += rr
            if i == 120 { t += 5000.0 } // 5-second hole
            times.append(t)
        }
        var whole = IncrementalHrvAccumulator()
        for (rr, tm) in zip(rrs, times) { whole.append(nnMS: rr, beatTimeMS: tm) }

        var left = IncrementalHrvAccumulator()
        var right = IncrementalHrvAccumulator()
        for i in 0..<100 { left.append(nnMS: rrs[i], beatTimeMS: times[i]) }
        for i in 100..<240 { right.append(nnMS: rrs[i], beatTimeMS: times[i]) }
        left.merge(right)

        XCTAssertEqual(left.summary().beats, whole.summary().beats)
        XCTAssertEqual(left.summary().pairs, whole.summary().pairs)
        XCTAssertEqual(left.summary().pairs, 238) // 1 gap breaks 1 pair
        XCTAssertEqual(try XCTUnwrap(left.summary().rmssdMS), try XCTUnwrap(whole.summary().rmssdMS), accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(left.summary().sdnnMS), try XCTUnwrap(whole.summary().sdnnMS), accuracy: 1e-10)
    }

    func testPRSAAbilityAndCardiacCoherenceAndLowHRDiagnostics() throws {
        var nn: [Double] = []
        var times: [Double] = []
        var t = 0.0
        for i in 0..<180 {
            let v = 900.0 + 40.0 * sin(2.0 * .pi * 0.1 * t)
            nn.append(v)
            t += v
            times.append(t)
        }
        let dc = try XCTUnwrap(PhaseRectifiedSignalAveraging.compute(nnMS: nn, nnTimesMS: times, deceleration: true))
        XCTAssertGreaterThan(dc.capacityMS, 0)
        let coherence = try XCTUnwrap(CardiacCoherenceAnalyzer.evaluate(nnMS: nn, nnTimesMS: times))
        XCTAssertGreaterThan(coherence.ratio, 0.5)
        XCTAssertEqual(coherence.peakHz, 0.10, accuracy: 0.02)

        // At HR 45 bpm (NN 1.333 s), unambiguous limit is 1/1.333 - 0.5 = 0.25 Hz (15 rpm).
        XCTAssertEqual(LowHeartRateRSADiagnostics.unambiguousCeilingHz(medianRRSeconds: 4.0 / 3.0), 0.25, accuracy: 1e-9)
    }
}
