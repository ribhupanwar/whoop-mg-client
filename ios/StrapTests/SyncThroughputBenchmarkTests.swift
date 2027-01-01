import Darwin
import XCTest
@testable import Strap

/// Native synthetic throughput measurements. Default CI executes a small
/// correctness smoke run; large runs must be explicitly requested.
final class SyncThroughputBenchmarkTests: XCTestCase {
    private let base = 1_700_000_000
    private var directory: URL!
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var sizes: [Int] {
        let allowed: Set<Int> = [1000, 100_000, 1_000_000, 10_000_000, 50_000_000]
        let requested = (env["STRAP_BENCH_RECORDS"] ?? "1000")
            .split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let selected = Set(requested.filter { allowed.contains($0) }).sorted()
        return selected.isEmpty ? [1000] : selected
    }
    private var batchSize: Int {
        min(4096, max(64, Int(env["STRAP_BENCH_BATCH"] ?? "") ?? 1024))
    }
    private var maxSeconds: TimeInterval {
        let value = Double(env["STRAP_BENCH_MAX_SECONDS"] ?? "") ?? (sizes == [1000] ? 15 : 600)
        return value.isFinite ? min(3600, max(1, value)) : 15
    }
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private struct Resources {
        var cpuSeconds: Double
        var peakResidentBytes: UInt64
        static func now() -> Resources {
            var usage = rusage()
            _ = getrusage(RUSAGE_SELF, &usage)
            func seconds(_ value: timeval) -> Double {
                Double(value.tv_sec) + Double(value.tv_usec) / 1e6
            }
            return Resources(cpuSeconds: seconds(usage.ru_utime) + seconds(usage.ru_stime),
                             peakResidentBytes: UInt64(max(0, usage.ru_maxrss)))
        }
    }

    private func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction))]
    }
    private func record(_ name: String, _ metrics: [String: Any]) throws {
        var payload = metrics
        payload["benchmark"] = name
        payload["device"] = env["SIMULATOR_MODEL_IDENTIFIER"] ?? "device_or_host"
        payload["os"] = ProcessInfo.processInfo.operatingSystemVersionString
        payload["synthetic"] = true
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let text = String(decoding: data, as: UTF8.self)
        print("STRAP_BENCH \(text)")
        let attachment = XCTAttachment(string: text)
        attachment.name = "STRAP_BENCH \(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let output = env["STRAP_BENCH_OUTPUT"], !output.isEmpty {
            let folder = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let recordsLabel = (metrics["records"] as? Int).map(String.init) ?? "0"
            let file = folder.appendingPathComponent("\(name)-\(recordsLabel).json")
            try data.write(to: file, options: .atomic)
        }
    }

    private func sample(_ index: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(index),
                                     unix: UInt32(base + index), subsecQ15: 0),
            heartRate: 40 + index % 80, rrIntervalsMS: [600 + index % 400], dynamicAccelG: 0.02,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: index % 100_000, stepCadence: nil, activityClass: 0,
            skinTempC: 33.4, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 2, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private func availableSpace() throws -> Int64? {
        try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }
    private func requireDiskSpace(forRecords records: Int) throws {
        // Reserve 1.2 KB per synthetic row plus 256 MiB headroom. This is
        // a planning estimate, not a measurement or a guarantee.
        let needed = Int64(records) * 1200 + 256 * 1024 * 1024
        guard let free = try availableSpace(), free >= needed else {
            throw XCTSkip("Insufficient or unknown free space for \(records) synthetic rows")
        }
    }
    private func removeDatabase(_ url: URL) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix))
        }
    }
    private func checkedDatabase(_ url: URL) throws -> HistoryDatabase {
        let database = try HistoryDatabase(url: url)
        let durability = try database.verifyWriterDurability()
        XCTAssertEqual(durability.journalMode, "wal")
        XCTAssertEqual(durability.synchronous, 2)
        return database
    }

    // MARK: - Durable persistence

    func testDurablePersistenceThroughput() throws {
        for records in sizes {
            try requireDiskSpace(forRecords: records)
            let url = directory.appendingPathComponent("persist-\(records).sqlite")
            defer { removeDatabase(url) }
            do {
                let database = try checkedDatabase(url)
                var latencies: [Double] = []
                var timed: Double = 0
                var persisted = 0
                var written = 0
                var stopReason = "completed"
                let before = Resources.now()
                let wall = uptime
                while written < records {
                    if uptime - wall >= maxSeconds {
                        stopReason = "time_budget"
                        break
                    }
                    if written % (batchSize * 128) == 0,
                       let free = try availableSpace(), free < 256 * 1024 * 1024 {
                        stopReason = "disk_headroom"
                        break
                    }
                    let count = min(batchSize, records - written)
                    let rows = autoreleasepool { (written..<(written + count)).map(sample) }
                    let began = uptime
                    persisted += try database.commit(rows)
                    let elapsed = uptime - began
                    timed += elapsed
                    latencies.append(elapsed * 1000)
                    written += count
                }
                let wallSeconds = uptime - wall
                let after = Resources.now()
                let stored = try database.historySampleCount()
                XCTAssertEqual(stored, written)
                XCTAssertEqual(persisted, written)
                XCTAssertTrue(HistoryDatabase.quickCheckIntegrity(at: url).ok)
                if written > 0 {
                    XCTAssertEqual(try database.samples(from: base, through: base).first, sample(0))
                    XCTAssertEqual(try database.samples(from: base + written - 1,
                                                        through: base + written - 1).first, sample(written - 1))
                }
                let fileSizes = HistoryDatabase.databaseFileSizes(at: url)
                latencies.sort()
                let persistedPerSecond: Double = timed > 0 ? Double(written) / timed : 0
                let txLatencyMsMax: Double = latencies.last ?? 0
                try record("durable_persistence", [
                    "records": records, "written": written, "stored": stored,
                    "completed": written == records, "stopReason": stopReason,
                    "batchSize": batchSize,
                    "persistedPerSecond": persistedPerSecond,
                    "wallSeconds": wallSeconds, "cpuSeconds": after.cpuSeconds - before.cpuSeconds,
                    "txLatencyMsP50": percentile(latencies, 0.50),
                    "txLatencyMsP95": percentile(latencies, 0.95),
                    "txLatencyMsMax": txLatencyMsMax,
                    "processPeakResidentMB": Double(after.peakResidentBytes) / 1_048_576,
                    "databaseMB": Double(fileSizes.databaseBytes) / 1_048_576,
                    "walMB": Double(fileSizes.walBytes) / 1_048_576
                ])
            }
        }
    }

    // Both cases call the same current production path, which normalizes
    // ordering. This measures the cost of input normalization, NOT the
    // pre-change versus post-change speedup.
    func testAscendingVersusShuffledBatches() throws {
        let records = min(sizes.max() ?? 1000, 1_000_000)
        try requireDiskSpace(forRecords: records)
        var metrics: [String: Any] = ["records": records, "batchSize": batchSize,
                                      "comparison": "current_path_input_order"]
        var allComplete = true
        for shuffled in [false, true] {
            let label = shuffled ? "shuffled" : "ascending"
            let url = directory.appendingPathComponent("order-\(label).sqlite")
            defer { removeDatabase(url) }
            do {
                let database = try checkedDatabase(url)
                var written = 0
                var timed: Double = 0
                let wall = uptime
                while written < records, uptime - wall < maxSeconds {
                    let count = min(batchSize, records - written)
                    var rows = (written..<(written + count)).map(sample)
                    // Reversed order is deterministic and exercises the sort.
                    if shuffled { rows.reverse() }
                    let began = uptime
                    XCTAssertEqual(try database.commit(rows), count)
                    timed += uptime - began
                    written += count
                }
                XCTAssertEqual(try database.historySampleCount(), written)
                // Validate exact content, one bounded window at a time.
                for offset in stride(from: 0, to: written, by: batchSize) {
                    let end = min(written, offset + batchSize)
                    let actual = try database.samples(from: base + offset, through: base + end - 1)
                    XCTAssertEqual(actual, (offset..<end).map(sample))
                }
                XCTAssertTrue(HistoryDatabase.quickCheckIntegrity(at: url).ok)
                metrics[label + "PerSecond"] = timed > 0 ? Double(written) / timed : 0
                metrics[label + "Written"] = written
                allComplete = allComplete && written == records
            }
        }
        metrics["completed"] = allComplete
        try record("ascending_vs_shuffled", metrics)
    }

    // MARK: - Offline framing and decoding

    func testReassemblyAndDecodeThroughput() throws {
        let poolSize = 2_048
        var stream: [UInt8] = []
        for index in 0..<poolSize {
            var inner = [UInt8](repeating: 0, count: 112)
            inner[0] = 0x2F; inner[1] = 18
            let unix = UInt32(base + index)
            for i in 0..<4 { inner[3 + i] = UInt8(truncatingIfNeeded: UInt32(index) >> (8 * UInt32(i))) }
            for i in 0..<4 { inner[7 + i] = UInt8(truncatingIfNeeded: unix >> (8 * UInt32(i))) }
            inner[14] = UInt8(40 + index % 80)
            stream.append(contentsOf: Gen5Frame.build(inner))
        }
        let chunks = stride(from: 0, to: stream.count, by: 180).map {
            Array(stream[$0..<min($0 + 180, stream.count)])
        }
        for records in sizes {
            let reassembler = FrameReassembler()
            var framesOut = 0
            var decoded = 0
            var bytesIn: UInt64 = 0
            let before = Resources.now()
            let began = uptime
            outer: while framesOut < records {
                for chunk in chunks {
                    if uptime - began >= maxSeconds { break outer }
                    // Synthetic stream has no transport stalls. Avoid conflating
                    // host scheduling with real BLE partial-frame expiry.
                    for frame in reassembler.feed(chunk, now: Date(timeIntervalSince1970: 0)) {
                        let expected = framesOut % poolSize
                        framesOut += 1
                        if let sample = V18Decoder.decode(frame) {
                            XCTAssertEqual(sample.unix, base + expected)
                            XCTAssertEqual(sample.heartRate, 40 + expected % 80)
                            decoded += 1
                        }
                    }
                    bytesIn += UInt64(chunk.count)
                    if framesOut >= records { break outer }
                }
            }
            let seconds = uptime - began
            let after = Resources.now()
            XCTAssertGreaterThan(framesOut, 0)
            XCTAssertEqual(decoded, framesOut)
            XCTAssertEqual(reassembler.droppedBytes, 0)
            XCTAssertEqual(reassembler.badFrames, 0)
            try record("reassembly_decode", [
                "records": records, "frames": framesOut, "decoded": decoded,
                "completed": framesOut >= records, "inputBytes": bytesIn,
                "framesPerSecond": seconds > 0 ? Double(framesOut) / seconds : 0,
                "inputKBPerSecond": seconds > 0 ? Double(bytesIn) / 1024 / seconds : 0,
                "wallSeconds": seconds, "cpuSeconds": after.cpuSeconds - before.cpuSeconds,
                "processPeakResidentMB": Double(after.peakResidentBytes) / 1_048_576,
                "streamBytesPerPool": stream.count
            ])
        }
    }
}
