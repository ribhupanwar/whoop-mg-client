import XCTest
@testable import Strap

final class HistoryInsertOrderTests: XCTestCase {
    private let base = 1_800_000_000
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }
    private func sample(_ offset: Int, heartRate: Int = 62) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(offset),
                                     unix: UInt32(base + offset), subsecQ15: 0),
            heartRate: heartRate, rrIntervalsMS: [920], dynamicAccelG: 0.02,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: 100, stepCadence: nil, activityClass: 0,
            skinTempC: 33.4, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }
    func testAscendingInputIsReturnedUnchanged() {
        let rows = (0..<50).map { sample($0) }
        XCTAssertEqual(HistoryDatabase.ascendingByUnix(rows), rows)
    }
    func testUnorderedInputIsSortedAndTiesKeepTheirOrder() {
        let rows = [sample(5, heartRate: 70), sample(2), sample(5, heartRate: 71), sample(0)]
        let ordered = HistoryDatabase.ascendingByUnix(rows)
        XCTAssertEqual(ordered.map(\.unix), [base, base + 2, base + 5, base + 5])
        XCTAssertEqual(ordered.suffix(2).map(\.heartRate), [70, 71])
    }
    func testShuffledAndSortedBatchesStoreTheSameRows() throws {
        let rows = (0..<2_000).map { sample($0) }
        // Deterministic non-monotonic permutation; includes every second once.
        let shuffled = (0..<2_000).map { rows[($0 * 997) % 2_000] }
        let sortedDB = try HistoryDatabase(url: directory.appendingPathComponent("sorted.sqlite"))
        let shuffledDB = try HistoryDatabase(url: directory.appendingPathComponent("shuffled.sqlite"))
        XCTAssertEqual(try sortedDB.commit(rows), 2_000)
        XCTAssertEqual(try shuffledDB.commit(shuffled), 2_000)
        XCTAssertEqual(try shuffledDB.samples(from: base, through: base + 5_000),
                       try sortedDB.samples(from: base, through: base + 5_000))
        XCTAssertEqual(try shuffledDB.historySampleCount(), 2_000)
    }
}
