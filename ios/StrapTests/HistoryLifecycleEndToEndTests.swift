import Foundation
import XCTest
@testable import Strap

#if DEBUG
/// Native integration coverage: real BandLink/SQLite/canonical worker and
/// snapshot callbacks, with the existing synthetic transport command seam.
/// The 30-day fixture exercises the date-range and upgrade/steady hydration
/// windows, not the RAM cost of 30 days of dense 1 Hz data. The tests do not
/// certify CoreBluetooth radio delivery, native OS task expiry or real sleep.
final class HistoryLifecycleEndToEndTests: XCTestCase {
    private let completionKey = "strap.history.lastComplete.v1"
    private let publicationKey = "strap.history.lastPublishedCanonical.v1"
    private let revisionKey = "strap.history.publishedRevision.v1"
    private let stampKey = "strap.band.reconciled_build_stamp.v1"
    private let incompleteKey = "strap.history.incomplete.v1"
    private let syntheticPeer = "SYNTHETIC-LIFECYCLE-REGRESSION"
    private let daySeconds = 86_400

    // BandLink's test archive is a separate file, but existing preferences
    // are still process-wide. Scope exactly the fixture-related keys and
    // restore them after all active links have stopped.
    private var fixtureKeys: Set<String> {
        BandMetricsStorage.legacyKeys.union([
            completionKey, publicationKey, revisionKey, stampKey, incompleteKey,
            "strap.band.preferred.id.v1", "strap.band.preferred.name.v1",
            "strap.band.cached_firmware_revision", "strap.band.cached_hardware_revision",
            "strap.band.cached_serial_number", "strap.band.cached_model_number",
            "strap.band.broadcast_hr_enabled", "strap.band.last-verified-battery.v1",
            "strap.capture.path.v1", "strap.capture.sourceMap.v1", "strap.capture.sourceOrder.v1",
            "strap.history.offload.incident.v1", "strap.history.retained.count.v1",
            "strap.raw_imu.feature_enabled.v1", "strap.raw_imu.capture.path.v1",
            "strap.raw_imu.pendingStopDevice.v1", "strap.live.rr.samples.v1",
            "strap.spo2ResearchEnabled", "strap.spo2ResearchReport",
            "strap.manuallyEndedSleepSessionID", "strap.manuallyEndedSleepAtUnix",
            "strap.stress.engine.v2.calibration.v2",
            HomeSleepPresentation.ManualWakeActionReceipt.defaultsKey,
            SleepCorrectionStore.defaultsKey
        ])
    }

    @MainActor
    private func withIsolatedFixture(_ run: (URL, UserDefaults) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("STRAP-Lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("captures"),
                                                withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        let keys = fixtureKeys
        let saved = Dictionary(uniqueKeysWithValues: keys.compactMap { key in
            defaults.object(forKey: key).map { (key, $0) }
        })
        keys.forEach { defaults.removeObject(forKey: $0) }
        defer {
            for key in keys {
                if let value = saved[key] { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            try? FileManager.default.removeItem(at: directory)
        }
        try run(directory, defaults)
    }

    @MainActor
    private func newLink(_ directory: URL) -> BandLink {
        BandLink(restoreIdentifier: nil, captureDirectory: directory.appendingPathComponent("captures"),
                 archiveURL: directory.appendingPathComponent("history.sqlite"))
    }

    @MainActor
    private func pending(_ band: BandLink) -> Set<QuickDiagnosticReport.PendingReason> {
        Set(band.quickDiagnosticState(at: Date()).sync.pendingReasons)
    }

    @MainActor
    private func stop(_ band: inout BandLink?) {
        band?.canonicalWorkerEnqueuedForLifecycleTesting = nil
        band?.handleApplicationDidEnterBackground()
        band = nil
    }

    @MainActor
    private func waitFor(_ message: String, timeout: TimeInterval = 45,
                         file: StaticString = #filePath, line: UInt = #line,
                         _ condition: () -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        guard condition() else {
            XCTFail(message, file: file, line: line)
            throw FixtureFailure.timedOut
        }
    }

    private enum FixtureFailure: Error { case timedOut }

    private func awakeSample(unix: Int, index: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(index),
                                     unix: UInt32(unix), subsecQ15: 0),
            heartRate: 84 + index % 7, rrIntervalsMS: [690, 705], dynamicAccelG: 0.24,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 3, cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil, rrPaddingValid: true)
    }

    /// 30 full days at one sample/minute plus a dense 10-minute tail.
    /// Prepare/verify in batches rather than materializing a second long array.
    private struct HistoryFixture {
        let first: Int
        let minuteCount = 30 * 24 * 60
        let denseCount = 600
        var lastMinute: Int { first + (minuteCount - 1) * 60 }
        var tail: Int { lastMinute + denseCount }
        var count: Int { minuteCount + denseCount }
        func unix(for index: Int) -> Int {
            index < minuteCount ? first + index * 60 : lastMinute + index - minuteCount + 1
        }
    }

    private func seedLongArchive(_ directory: URL) throws -> HistoryFixture {
        // Actual wall time only establishes an unquestionably historical
        // reference. The relative epochs, payloads and coverage are fixed.
        let reference = Int(Date().timeIntervalSince1970) / 60 * 60 - 2 * 3600
        let fixture = HistoryFixture(first: reference - 30 * daySeconds)
        let db = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
        for start in stride(from: 0, to: fixture.count, by: 1440) {
            let range = start..<min(start + 1440, fixture.count)
            let batch = range.map { awakeSample(unix: fixture.unix(for: $0), index: $0) }
            XCTAssertEqual(try db.commitReportingProgress(batch, token: nil).changed, batch.count)
        }
        XCTAssertEqual(try db.historySampleCount(), fixture.count)
        return fixture
    }

    private func assertArchive(_ fixture: HistoryFixture, directory: URL,
                               extraRows: [V18Sample] = [],
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let db = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"), readOnly: true)
        XCTAssertEqual(try db.historySampleCount(), fixture.count + extraRows.count, file: file, line: line)
        for start in stride(from: 0, to: fixture.count, by: 1440) {
            let range = start..<min(start + 1440, fixture.count)
            let expected = range.map { awakeSample(unix: fixture.unix(for: $0), index: $0) }
            let actual = try db.samples(from: expected.first!.unix, through: expected.last!.unix)
            XCTAssertEqual(actual, expected, "Raw payloads, not only row counts, must survive", file: file, line: line)
        }
        if let last = extraRows.last {
            XCTAssertEqual(try db.samples(from: fixture.tail + 1, through: last.unix), extraRows, file: file, line: line)
        }
    }

    private func stamp(_ defaults: UserDefaults) -> SleepUpgradeReconciliation.BuildStamp? {
        defaults.data(forKey: stampKey).flatMap {
            try? JSONDecoder().decode(SleepUpgradeReconciliation.BuildStamp.self, from: $0)
        }
    }

    private func seedOldSnapshot(_ defaults: UserDefaults, directory: URL,
                                 fixture: HistoryFixture) throws -> (SleepUpgradeReconciliation.BuildStamp, Date) {
        let current = SleepUpgradeReconciliation.BuildStamp.current()
        let old = SleepUpgradeReconciliation.BuildStamp(buildRevision: "synthetic-previous-build",
            bundleVersion: current.bundleVersion, sleepAlgorithmVersion: current.sleepAlgorithmVersion,
            historyCacheRecipe: current.historyCacheRecipe)
        defaults.set(try JSONEncoder().encode(old), forKey: stampKey)
        // Explicit fixture of an already completed, durable previous transfer.
        // The separate transfer test below obtains a new receipt via BandLink.
        let receipt = Date(timeIntervalSince1970: Double(fixture.tail + 30))
        defaults.set(receipt, forKey: completionKey)
        let cached = CaptureSummary.make(samples: [awakeSample(unix: fixture.first, index: 0)],
                                         sex: .unspecified, maxHR: nil,
                                         deferStressV2: true, deferStressWindows: true)
        try BandMetricsStorage.save(SavedBandMetrics(days: [], summary: cached,
            sleepAnalysis: nil, estimatedSleepPerformance: nil), support: directory, removeLegacy: false)
        return (old, receipt)
    }

    @MainActor
    private func assertSettled(_ band: BandLink, directory: URL, receipt: Date,
                               tail: Int, defaults: UserDefaults) throws {
        let current = SleepUpgradeReconciliation.BuildStamp.current()
        try waitFor("Expected actual durable canonical snapshot and reconciled build stamp") {
            !band.isCanonicalMetricsPending && !band.isAnalyzingHistory && !band.isSavingHistory
                && !self.pending(band).contains(.canonicalWorker)
                && !self.pending(band).contains(.canonicalSnapshot)
                && band.lastPublishedHistorySyncAt == receipt
                && band.acceptedMetricRevision > 0 && self.stamp(defaults) == current
                && band.summary?.lastUnix == tail
        }
        XCTAssertEqual(band.historySyncPresentation, .complete)
        XCTAssertFalse(band.hasIncompleteHistoryForContract)
        XCTAssertEqual(defaults.object(forKey: publicationKey) as? Date, receipt)
        let saved = try XCTUnwrap(BandMetricsStorage.load(support: directory))
        XCTAssertEqual(saved.summary, band.summary)
        XCTAssertEqual(saved.days, band.days)
        XCTAssertEqual(saved.summary?.lastUnix, tail)
        // Awake-only fixture must not invent a sleep result merely to settle.
        XCTAssertNil(saved.summary?.latestSleepSession)
        XCTAssertNil(saved.sleepAnalysis)
        XCTAssertNil(saved.estimatedSleepPerformance)
        XCTAssertEqual(SleepUpgradeReconciliation.evaluateLaunch(previousStamp: stamp(defaults),
            currentStamp: current, savedSummary: saved.summary, savedDays: saved.days,
            savedSleepAnalysis: saved.sleepAnalysis, savedEstimatedPerformance: saved.estimatedSleepPerformance),
            .upToDate)
    }

    @MainActor
    func testSettledExtendedSnapshotPressurePreservesDurableMetricsAndReturnsToSteadyWindow() throws {
        try withIsolatedFixture { directory, defaults in
            let fixture = try seedLongArchive(directory)
            let (_, receipt) = try seedOldSnapshot(defaults, directory: directory, fixture: fixture)
            let extendedCount = (0..<fixture.count).filter {
                fixture.unix(for: $0) >= fixture.tail - SleepUpgradeReconciliation.maxUpgradeHydrationWindowSeconds
            }.count
            let steadyCount = (0..<fixture.count).filter {
                fixture.unix(for: $0) >= fixture.tail - SleepUpgradeReconciliation.steadyHydrationWindowSeconds
            }.count
            XCTAssertGreaterThan(extendedCount, steadyCount)
            var link: BandLink? = newLink(directory)
            defer { stop(&link) }
            let band = try XCTUnwrap(link)
            band.historyForegroundDidBecomeActive()
            band.configure(sex: .unspecified, maxHR: nil, needHours: 8)
            try assertSettled(band, directory: directory, receipt: receipt, tail: fixture.tail, defaults: defaults)
            XCTAssertEqual(band.retainedHistoryCountForTesting, extendedCount)
            XCTAssertTrue(pending(band).contains(.hydrationPending),
                          "Settlement retains the intentional next steady-window hydration")
            XCTAssertFalse(pending(band).contains(.metricsRefresh))
            let accepted = band.acceptedMetricRevision
            let saved = try XCTUnwrap(BandMetricsStorage.load(support: directory))
            let savedStamp = stamp(defaults)
            XCTAssertEqual(saved.summary?.sampleCount, extendedCount)
            band.simulateHistoryMemoryPressureForTesting()
            XCTAssertEqual(band.retainedHistoryCountForTesting, 0)
            XCTAssertEqual(band.acceptedMetricRevision, accepted)
            XCTAssertEqual(band.summary, saved.summary)
            XCTAssertEqual(band.days, saved.days)
            XCTAssertEqual(try BandMetricsStorage.load(support: directory)?.summary, saved.summary)
            XCTAssertEqual(try BandMetricsStorage.load(support: directory)?.days, saved.days)
            XCTAssertEqual(stamp(defaults), savedStamp)
            XCTAssertEqual(band.lastPublishedHistorySyncAt, receipt)
            XCTAssertTrue(band.archiveHydrationPendingForTesting)
            XCTAssertTrue(pending(band).contains(.memoryPressureRelief))
            XCTAssertFalse(pending(band).contains(.canonicalWorker))
            try assertArchive(fixture, directory: directory)

            // No new raw rows, foreground admission or settings mutation:
            // this is the exact already scheduled relief item.
            XCTAssertTrue(band.deliverScheduledHistoryMemoryReliefForTesting())
            XCTAssertFalse(band.deliverScheduledHistoryMemoryReliefForTesting())
            try waitFor("Pressure relief must use the intended steady hydration, not a second upgrade window") {
                band.acceptedMetricRevision > accepted && band.retainedHistoryCountForTesting == steadyCount
            }
            try assertSettled(band, directory: directory, receipt: receipt, tail: fixture.tail, defaults: defaults)
            XCTAssertEqual(band.summary?.sampleCount, steadyCount)
            XCTAssertEqual(stamp(defaults), savedStamp)
            try assertArchive(fixture, directory: directory)
        }
    }

    @MainActor
    func testThirtyDayArchiveUpgradePressureRepeatedRefreshForegroundAndRelaunchSettle() throws {
        try withIsolatedFixture { directory, defaults in
            let fixture = try seedLongArchive(directory)
            let (oldStamp, receipt) = try seedOldSnapshot(defaults, directory: directory, fixture: fixture)
            let extendedCount = (0..<fixture.count).filter {
                fixture.unix(for: $0) >= fixture.tail - SleepUpgradeReconciliation.maxUpgradeHydrationWindowSeconds
            }.count
            let steadyCount = (0..<fixture.count).filter {
                fixture.unix(for: $0) >= fixture.tail - SleepUpgradeReconciliation.steadyHydrationWindowSeconds
            }.count
            var link: BandLink? = newLink(directory)
            defer { stop(&link) }
            let settledRevision: Int
            do {
                let band = try XCTUnwrap(link)
                XCTAssertEqual(band.lastHistorySyncAt, receipt)
                XCTAssertNil(band.lastPublishedHistorySyncAt)
                XCTAssertTrue(band.isCanonicalMetricsPending)
                XCTAssertEqual(stamp(defaults), oldStamp)
                var injected = false
                band.canonicalWorkerEnqueuedForLifecycleTesting = { [weak band] _ in
                    guard let band else { return }
                    injected = true
                    XCTAssertTrue(self.pending(band).contains(.canonicalWorker))
                    XCTAssertEqual(band.retainedHistoryCountForTesting, extendedCount)
                    // Invoke the identical production memory-warning handler
                    // through its existing per-link test seam. A process-wide
                    // UIKit broadcast would also perturb the test host's link.
                    // Then exercise real lock/foreground/background entry points,
                    // before any enqueued main-queue result can be accepted.
                    band.simulateHistoryMemoryPressureForTesting()
                    XCTAssertTrue(self.pending(band).contains(.memoryPressureRelief))
                    XCTAssertEqual(band.retainedHistoryCountForTesting, 0)
                    for _ in 0..<16 { band.recalculateRetainedMetrics() }
                    band.historySceneDidBecomeInactive()
                    band.historyForegroundDidBecomeActive()
                    band.handleApplicationDidEnterBackground()
                    XCTAssertTrue(self.pending(band).contains(.canonicalWorker),
                        "Cancellation does not release the worker's captured input")
                }
                band.historyForegroundDidBecomeActive()
                band.configure(sex: .unspecified, maxHR: nil, needHours: 8)
                try waitFor("Expected actual extended worker and injected warning") { injected }
                try waitFor("Cancelled worker must release its lease, not remain active") {
                    !self.pending(band).contains(.canonicalWorker) && !self.pending(band).contains(.canonicalSnapshot)
                }
                XCTAssertEqual(stamp(defaults), oldStamp)
                XCTAssertNil(band.lastPublishedHistorySyncAt)
                XCTAssertTrue(band.isCanonicalMetricsPending)
                XCTAssertNotEqual(band.historySyncPresentation, .complete)
                XCTAssertEqual(band.retainedHistoryCountForTesting, 0)
                try assertArchive(fixture, directory: directory)

                // Reopen the same process and deliver the actual scheduled relief
                // callback early through the DEBUG timing seam. No direct data /
                // dirty flag writes or fabricated settlement.
                band.historyForegroundDidBecomeActive()
                XCTAssertTrue(band.deliverScheduledHistoryMemoryReliefForTesting())
                XCTAssertFalse(band.deliverScheduledHistoryMemoryReliefForTesting())
                try assertSettled(band, directory: directory, receipt: receipt, tail: fixture.tail, defaults: defaults)
                XCTAssertLessThan(band.acceptedMetricRevision, 16,
                                  "Coalesced refreshes must not become one accepted full pass per request")
                try assertArchive(fixture, directory: directory)

                // After actual upgrade settlement, an ordinary reactivation must
                // return to the existing 72-hour hydration budget.
                band.historySceneDidBecomeInactive()
                band.historyForegroundDidBecomeActive()
                band.recalculateRetainedMetrics()
                try waitFor("Steady hydration must load only the existing 72-hour window") {
                    band.retainedHistoryCountForTesting == steadyCount
                }
                try assertSettled(band, directory: directory, receipt: receipt, tail: fixture.tail, defaults: defaults)
                let revision = band.acceptedMetricRevision
                for _ in 0..<16 { band.configure(sex: .unspecified, maxHR: nil, needHours: 8) }
                XCTAssertEqual(band.acceptedMetricRevision, revision,
                               "Identical UI configuration must not synchronously accept another publication")
                XCTAssertFalse(pending(band).contains(.canonicalWorker))
                try assertArchive(fixture, directory: directory)

                // A new coordinator loads the actual saved SQLite snapshot and
                // durable metadata. This is not a second in-memory reference.
                settledRevision = revision
                band.handleApplicationDidEnterBackground()
            }
            link = nil
            let cold = newLink(directory)
            link = cold
            XCTAssertEqual(cold.lastHistorySyncAt, receipt)
            XCTAssertEqual(cold.lastPublishedHistorySyncAt, receipt)
            XCTAssertEqual(cold.acceptedMetricRevision, settledRevision)
            XCTAssertEqual(cold.summary?.lastUnix, fixture.tail)
            XCTAssertEqual(stamp(defaults), SleepUpgradeReconciliation.BuildStamp.current())
            XCTAssertFalse(pending(cold).contains(.upgradeReconciliation))
            try assertArchive(fixture, directory: directory)
        }
    }

    private func frame(index: UInt32, unix: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = BandPacket.historicalData
        bytes[1] = 18
        bytes[2] = 0x80
        bytes[14] = 85
        for offset in 0..<4 {
            bytes[3 + offset] = UInt8(truncatingIfNeeded: index >> (offset * 8))
            bytes[7 + offset] = UInt8(truncatingIfNeeded: UInt32(unix) >> (offset * 8))
        }
        return bytes
    }

    private func end(expected: UInt32, unix: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 21)
        bytes[0] = BandPacket.metadata
        bytes[1] = 1
        bytes[2] = BandPacket.historyEnd
        for offset in 0..<4 {
            bytes[3 + offset] = UInt8(truncatingIfNeeded: UInt32(unix) >> (offset * 8))
            bytes[9 + offset] = UInt8(truncatingIfNeeded: expected >> (offset * 8))
        }
        for offset in 0..<8 { bytes[13 + offset] = 0x71 + UInt8(offset) }
        return bytes
    }

    private func inbound(_ inner: [UInt8]) -> Data {
        var bytes = Gen5Frame.build(inner)
        bytes.replaceSubrange(4..<6, with: [UInt8(1), UInt8(0)])
        let crc = BandChecksums.crc16Modbus(bytes.prefix(6))
        bytes[6] = UInt8(truncatingIfNeeded: crc)
        bytes[7] = UInt8(truncatingIfNeeded: crc >> 8)
        return Data(bytes)
    }

    @MainActor
    private func trimBodies(_ band: BandLink) -> [[UInt8]] {
        band.commandEmissionLogForTesting.filter { $0.opcode == BandCommand.historicalDataResult.rawValue }.map(\.body)
    }

    @MainActor
    func testThirtyDayArchiveInterruptedUnconfirmedBurstReconnectAndNewDurableReceipt() throws {
        try withIsolatedFixture { directory, defaults in
            let fixture = try seedLongArchive(directory)
            let (_, priorReceipt) = try seedOldSnapshot(defaults, directory: directory, fixture: fixture)
            let rowUnix = fixture.tail + 1
            let incoming = frame(index: 1, unix: rowUnix)
            let decoded = try XCTUnwrap(V18Decoder.decode(incoming))
            let start: [UInt8] = [BandPacket.metadata, 0, BandPacket.historyStart, 0]
            let terminal = end(expected: 1, unix: rowUnix)
            let completion: [UInt8] = [BandPacket.metadata, 2, 3]
            var link: BandLink? = newLink(directory)
            defer { stop(&link) }
            do {
                let first = try XCTUnwrap(link)
                first.setPreferredBandIDForTesting(syntheticPeer)
                first.beginAuthenticatedHistoricalDrainForTesting()
                first.feedHistoricalDataChunkForTesting(inbound(start))
                first.feedHistoricalDataChunkForTesting(inbound(incoming))
                first.feedHistoricalDataChunkForTesting(inbound(terminal))
                for _ in 0..<16 { first.requestUrgentSync(reason: .pullToRefresh) }
                try waitFor("The valid burst must persist before destructive trim is enqueued") {
                    self.trimBodies(first).count == 1
                }
                XCTAssertEqual(trimBodies(first), [[0x01] + Array(terminal[13..<21])])
                try assertArchive(fixture, directory: directory, extraRows: [decoded])
                // Completion alone is not a confirmed command callback.
                first.feedHistoricalDataChunkForTesting(inbound(completion))
                try waitFor("The actual decoder must deliver completion while trim remains unconfirmed") {
                    first.historyCompletionReceivedForTesting
                }
                XCTAssertTrue(first.isDrainActiveForContract)
                XCTAssertTrue(first.isValidatingHistoryBurstForContract)
                XCTAssertEqual(first.lastHistorySyncAt, priorReceipt)
                first.handleApplicationDidEnterBackground()
                first.disconnect()
                try waitFor("Old tail writes must exit before reopening the database") {
                    !first.isDrainActiveForContract && !first.isSavingHistory && first.archiveWriterSlotsForTesting == 0
                }
                XCTAssertEqual(first.lastHistorySyncAt, priorReceipt)
                XCTAssertNil(first.lastPublishedHistorySyncAt)
                try assertArchive(fixture, directory: directory, extraRows: [decoded])
            }
            link = nil

            let retry = newLink(directory)
            link = retry
            retry.setPreferredBandIDForTesting(syntheticPeer)
            retry.beginAuthenticatedHistoricalDrainForTesting()
            // A terminal marker from the interrupted connection alone cannot
            // authorize a new trim. Full retransmission is required.
            retry.feedHistoricalDataChunkForTesting(inbound(terminal))
            try waitFor("Actual marker-only END is incomplete and its persist-only callback has returned") {
                retry.missingPacketCount == 1 && !retry.isValidatingHistoryBurstForContract
            }
            XCTAssertTrue(retry.hasIncompleteHistoryForContract)
            XCTAssertTrue(trimBodies(retry).isEmpty)
            retry.feedHistoricalDataChunkForTesting(inbound(start))
            retry.feedHistoricalDataChunkForTesting(inbound(incoming))
            retry.feedHistoricalDataChunkForTesting(inbound(terminal))
            try waitFor("Complete retransmission must produce exactly one current-link trim") {
                self.trimBodies(retry).count == 1
            }
            XCTAssertEqual(trimBodies(retry), [[0x01] + Array(terminal[13..<21])])
            try assertArchive(fixture, directory: directory, extraRows: [decoded])
            retry.feedHistoricalDataChunkForTesting(inbound(completion))
            try waitFor("Retry completion must be observed before its queued trim callback") {
                retry.historyCompletionReceivedForTesting
            }
            XCTAssertTrue(retry.isDrainActiveForContract)
            XCTAssertTrue(retry.isValidatingHistoryBurstForContract)
            XCTAssertEqual(retry.lastHistorySyncAt, priorReceipt)
            // Existing fixture seam invokes the queued command's completion;
            // it does not represent a physical ATT or firmware response.
            retry.completeQueuedCommandsForTesting()
            try waitFor("Actual completion plus durable tail must publish a fresh transfer receipt") {
                retry.lastHistorySyncAt != priorReceipt && retry.lastHistorySyncAt != nil &&
                    !retry.isDrainActiveForContract && !retry.isSavingHistory
            }
            let newReceipt = try XCTUnwrap(retry.lastHistorySyncAt)
            XCTAssertEqual(defaults.object(forKey: completionKey) as? Date, newReceipt)
            XCTAssertGreaterThan(newReceipt, priorReceipt)
            XCTAssertFalse(retry.hasIncompleteHistoryForContract)
            try assertArchive(fixture, directory: directory, extraRows: [decoded])
            // Pending until a real canonical snapshot, never merely because a
            // completed transfer or prior archive was already durable.
            XCTAssertNotEqual(retry.lastPublishedHistorySyncAt, newReceipt)
            XCTAssertTrue(retry.isCanonicalMetricsPending)
            XCTAssertNotEqual(retry.historySyncPresentation, .complete)

            // The actual new durable receipt can now settle through the same
            // foreground coordinator and SQLite canonical publication.
            retry.historyForegroundDidBecomeActive()
            try assertSettled(retry, directory: directory, receipt: newReceipt,
                              tail: rowUnix, defaults: defaults)
            try assertArchive(fixture, directory: directory, extraRows: [decoded])
            XCTAssertEqual(trimBodies(retry), [[0x01] + Array(terminal[13..<21])])
        }
    }
}
#endif
