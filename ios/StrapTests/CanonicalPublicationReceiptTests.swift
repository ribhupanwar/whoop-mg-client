import XCTest
@testable import Strap

/// A durable history completion is not proof that canonical metrics were
/// published before a process restart. Use a fresh BandLink and private archive.
final class CanonicalPublicationReceiptTests: XCTestCase {
    func testPublicationElapsedRejectsUnrepresentableDatesWithoutRejectingClockRollback() {
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertEqual(HistoryArchiveMergePolicy.publicationElapsedMilliseconds(
            since: now.addingTimeInterval(-1.25), now: now), 1250)
        XCTAssertEqual(HistoryArchiveMergePolicy.publicationElapsedMilliseconds(
            since: now.addingTimeInterval(1.25), now: now), -1250)
        XCTAssertEqual(HistoryArchiveMergePolicy.publicationElapsedMilliseconds(
            since: now, now: now), 0)
        for seconds in [1e25, -1e25, Double.infinity, -Double.infinity, Double.nan] {
            XCTAssertNil(HistoryArchiveMergePolicy.publicationElapsedMilliseconds(
                since: Date(timeIntervalSinceReferenceDate: seconds), now: now))
        }
    }

    func testInterruptedCanonicalPublicationRearmsHydrationWithoutChangingReceipts() throws {
        try withRestoredReceipt(completed: Date(timeIntervalSince1970: 1_800_000_000),
                                published: Date(timeIntervalSince1970: 1_799_999_999)) { band in
            XCTAssertTrue(band.isCanonicalMetricsPending)
            XCTAssertTrue(band.archiveHydrationPendingForTesting,
                "The cold RAM archive window must be hydrated, not merely queued as metrics pending")
            band.configure(sex: .unspecified, maxHR: nil, needHours: 8)
            XCTAssertTrue(band.archiveHydrationPendingForTesting)
            XCTAssertEqual(band.retainedHistoryCountForTesting, 0)
            XCTAssertNotEqual(band.historySyncPresentation, .complete)
        }
    }

    func testEqualAndMissingReceiptsDoNotRearmHydration() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try withRestoredReceipt(completed: date, published: date) { band in
            XCTAssertFalse(band.archiveHydrationPendingForTesting)
            XCTAssertNotEqual(band.historySyncPresentation, .awaitingSleepEvidence,
                "Restored publication preferences cannot fabricate an in-runtime saved snapshot receipt")
            band.configure(sex: .unspecified, maxHR: nil, needHours: 8)
            XCTAssertFalse(band.archiveHydrationPendingForTesting)
        }
        try withRestoredReceipt(completed: nil, published: date) { band in
            XCTAssertFalse(band.archiveHydrationPendingForTesting)
        }
    }

    func testMalformedRestoredReceiptRemainsPendingButDoesNotAuthorizeHydration() throws {
        let invalid = Date(timeIntervalSinceReferenceDate: 1e25)
        // Finite but too large for an elapsed millisecond Int. Even an
        // equal legacy publication receipt cannot certify this timestamp.
        try withRestoredReceipt(completed: invalid, published: invalid) { band in
            XCTAssertTrue(band.isCanonicalMetricsPending)
            XCTAssertFalse(band.archiveHydrationPendingForTesting)
            XCTAssertNotEqual(band.historySyncPresentation, .complete)
        }
        try withRestoredReceipt(completed: invalid, published: nil) { band in
            XCTAssertTrue(band.isCanonicalMetricsPending)
            XCTAssertFalse(band.archiveHydrationPendingForTesting)
        }
    }

    private func withRestoredReceipt(
        completed: Date?, published: Date?, check: (BandLink) throws -> Void
    ) throws {
        let keys = [
            "strap.history.lastComplete.v1",
            "strap.history.lastPublishedCanonical.v1",
            "strap.history.publishedRevision.v1",
            "strap.band.reconciled_build_stamp.v1",
            "strap.history.incomplete.v1"
        ]
        let defaults = UserDefaults.standard
        let prior = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, prior) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.set(completed, forKey: keys[0])
        defaults.set(published, forKey: keys[1])
        defaults.set(19, forKey: keys[2])
        defaults.set(try JSONEncoder().encode(SleepUpgradeReconciliation.BuildStamp.current()), forKey: keys[3])
        defaults.removeObject(forKey: keys[4])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let captures = directory.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let archive = directory.appendingPathComponent("history.sqlite")
        // An existing coherent saved snapshot must not arm algorithm upgrade
        // or derive hydration need from legacy preference fallback.
        let summary = CaptureSummary.empty
        try BandMetricsStorage.save(SavedBandMetrics(days: [], summary: summary,
            sleepAnalysis: nil, estimatedSleepPerformance: nil), support: directory, removeLegacy: false)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archive)
        XCTAssertEqual(band.lastHistorySyncAt, completed)
        XCTAssertEqual(band.lastPublishedHistorySyncAt, published)
        XCTAssertEqual(band.acceptedMetricRevision, 19)
        try check(band)
        XCTAssertEqual(defaults.object(forKey: keys[0]) as? Date, completed)
        XCTAssertEqual(defaults.object(forKey: keys[1]) as? Date, published)
        XCTAssertEqual(defaults.integer(forKey: keys[2]), 19)
    }
}
