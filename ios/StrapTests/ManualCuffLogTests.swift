import Foundation
import XCTest
import ZIPFoundation
@testable import Strap

final class ManualCuffLogTests: XCTestCase {
    private let measured = Date(timeIntervalSince1970: 1_800_000_000)
    private let entered = Date(timeIntervalSince1970: 1_800_000_120)
    private let zone = TimeZone(secondsFromGMT: 19_800)!

    private func reading(id: UUID = UUID(), sys: String = "120", dia: String = "80",
                         source: String = "Synthetic cuff") throws -> ManualCuffReading {
        try ManualCuffReading.manual(systolic: sys, diastolic: dia, source: source,
                                      measuredAt: measured, enteredAt: entered, enteredZone: zone, id: id)
    }

    private func root() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testManualPairPreservesDigitsUnitTimeOffsetSourceAndIdentity() throws {
        let row = try reading(sys: "118.0", dia: "79.25", source: "  Synthetic α, cuff  ")
        XCTAssertEqual(row.systolicMMHg, "118.0")
        XCTAssertEqual(row.diastolicMMHg, "79.25")
        XCTAssertEqual(row.unit, "mmHg")
        XCTAssertEqual(row.sourceKind, .userReportedCuff)
        XCTAssertEqual(row.sourceLabel, "Synthetic α, cuff")
        XCTAssertEqual(row.measuredDate, measured)
        XCTAssertEqual(row.enteredUnixSeconds, 1_800_000_120)
        XCTAssertEqual(row.enteredUTCOffsetSeconds, 19_800)
        XCTAssertEqual(row.enteredOffsetText, "UTC+05:30")
        let bytes = try ManualCuffArchive(entries: [row]).encoded()
        XCTAssertEqual(try ManualCuffArchive.decode(bytes).entries, [row])
        XCTAssertEqual(try ManualCuffArchive.decode(bytes).encoded(), bytes)
    }

    func testNumericSyntaxDoesNotInventValuesOrApplyClinicalRanges() throws {
        for invalid in ["", ".", "0", "0.0", "-1", "+3", "1e2", "NaN", "inf", "12,000",
                        "120.1.2", "12.", ".2", "1 2", "1234567890123", "١٢٠"] {
            XCTAssertFalse(ManualCuffReading.validMMHg(invalid), invalid)
        }
        for valid in ["1", "1.01", "120", "120.00", "250", "120.0000000"] {
            XCTAssertTrue(ManualCuffReading.validMMHg(valid), valid)
        }
        XCTAssertEqual(ManualCuffReading.normalizedMMHg(" 120,0 ", decimalSeparator: ","), "120.0")
        XCTAssertNil(ManualCuffReading.normalizedMMHg("120.5,1", decimalSeparator: ","))
        XCTAssertNoThrow(try reading(sys: "80", dia: "125")) // preserve entered pair, no medical classification
        XCTAssertThrowsError(try reading(sys: "0"))
        XCTAssertThrowsError(try reading(source: ""))
        XCTAssertThrowsError(try reading(source: "cuff\nmodel"))
        XCTAssertThrowsError(try reading(source: String(repeating: "x", count: 121)))
        XCTAssertThrowsError(try ManualCuffReading.manual(systolic: "120", diastolic: "80", source: "Cuff",
            measuredAt: entered.addingTimeInterval(1), enteredAt: entered, enteredZone: zone))
    }

    func testStrictClosedSchemaAndDuplicateKeysRefused() throws {
        let original = try ManualCuffArchive(entries: [reading()]).encoded()
        let text = try XCTUnwrap(String(data: original, encoding: .utf8))
        for corruption in [
            text.replacingOccurrences(of: "\"format\":", with: "\"future\":true,\"format\":"),
            text.replacingOccurrences(of: "\"unit\":\"mmHg\"", with: "\"unit\":\"mmHg\",\"unit\":\"mmHg\""),
            text.replacingOccurrences(of: "\"unit\":\"mmHg\"", with: "\"unit\":\"mmHg\",\"\\u0075nit\":\"kPa\""),
            text.replacingOccurrences(of: "\"unit\":\"mmHg\"", with: "\"unit\":\"kPa\""),
            text.replacingOccurrences(of: "\"sourceKind\":\"userReportedCuff\"", with: "\"sourceKind\":\"estimated\""),
            text.replacingOccurrences(of: "\"diastolicMMHg\":\"80\",", with: ""),
            text.replacingOccurrences(of: "\"systolicMMHg\":\"120\"", with: "\"systolicMMHg\":120"),
            text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2")
        ] {
            XCTAssertNotEqual(corruption, text)
            XCTAssertThrowsError(try ManualCuffArchive.decode(Data(corruption.utf8)))
        }
        XCTAssertThrowsError(try ManualCuffArchive.decode(Data(repeating: 0x20, count: ManualCuffArchive.byteLimit + 1)))
        let row = try reading()
        XCTAssertThrowsError(try ManualCuffArchive(entries: [row, row]).encoded())
        // Source content resembling JSON structure is allowed as escaped text.
        let punctuation = try reading(source: "Cuff { \"key\": [x] } \\\\")
        let data = try ManualCuffArchive(entries: [punctuation]).encoded()
        XCTAssertEqual(try ManualCuffArchive.decode(data).entries, [punctuation])
    }

    func testLimitRefusesInsteadOfDroppingHistory() throws {
        let rows = try (0..<ManualCuffArchive.entryLimit).map { _ in try reading() }
        let full = ManualCuffArchive(entries: rows)
        XCTAssertNoThrow(try full.validate())
        let next = ManualCuffArchive(entries: [try reading()])
        XCTAssertThrowsError(try full.merging(next))
        XCTAssertEqual(full.entries.count, ManualCuffArchive.entryLimit)
        // The raw preflight must bound object count before typed decoding.
        let one = try ManualCuffArchive(entries: [reading()]).encoded()
        let string = try XCTUnwrap(String(data: one, encoding: .utf8))
        let start = try XCTUnwrap(string.firstIndex(of: "["))
        let end = try XCTUnwrap(string.lastIndex(of: "]"))
        let entry = String(string[string.index(after: start)..<end])
        let over = String(string[...start]) + Array(repeating: entry, count: ManualCuffArchive.entryLimit + 1).joined(separator: ",")
            + String(string[end...])
        XCTAssertLessThanOrEqual(over.utf8.count, ManualCuffArchive.byteLimit)
        XCTAssertThrowsError(try ManualCuffArchive.decode(Data(over.utf8))) { error in
            guard let logError = error as? ManualCuffLogError, case .tooLarge = logError else {
                return XCTFail("Unexpected error")
            }
        }
    }

    func testStoreReloadSeparateExportImportExactVerificationAndAtomicConflict() async throws {
        let folder = try root()
        let file = folder.appendingPathComponent("saved.json")
        let store = ManualCuffLogStore(fileURL: file)
        let initially = try await store.entries()
        XCTAssertTrue(initially.isEmpty)

        let first = try reading(), second = try reading() // equal time and values, distinct IDs
        _ = try await store.add(first)
        let early = try await store.exportData()
        _ = try await store.add(second)
        let originalBytes = try Data(contentsOf: file)
        let exported = try await store.exportData()
        let reload = ManualCuffLogStore(fileURL: file)
        let afterReload = try await reload.entries()
        XCTAssertEqual(Set(afterReload.map(\.id)), Set([first.id, second.id]))
        let exact = try await reload.verifyBackup(exported)
        let partial = try await reload.verifyBackup(early)
        XCTAssertTrue(exact.matchesExactly)
        XCTAssertFalse(partial.matchesExactly)
        XCTAssertEqual(partial.selectedCount, 1)
        XCTAssertEqual(partial.currentCount, 2)

        _ = try await reload.mergeBackup(exported)
        XCTAssertEqual(try Data(contentsOf: file), originalBytes)
        let distinct = try reading()
        let conflict = try reading(id: first.id, sys: "121")
        let incoming = try ManualCuffArchive(entries: [distinct, conflict]).encoded()
        do {
            _ = try await reload.mergeBackup(incoming)
            XCTFail("Conflicting identity must refuse whole merge")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: file), originalBytes)

        let exportURL = folder.appendingPathComponent("separate-private-export.json")
        try exported.write(to: exportURL)
        let target = ManualCuffLogStore(fileURL: folder.appendingPathComponent("restored.json"))
        let restored = try await target.mergeBackup(from: exportURL)
        XCTAssertEqual(restored, afterReload)
        let verified = try await target.verifyBackup(from: exportURL)
        XCTAssertTrue(verified.matchesExactly)
        XCTAssertEqual(try Data(contentsOf: exportURL), exported)
    }

    func testMalformedExistingArchiveNeverResetByAppendsOrMerge() async throws {
        let folder = try root()
        let file = folder.appendingPathComponent("saved.json")
        let invalid = Data("{\"format\":\"unknown\"}".utf8)
        try invalid.write(to: file)
        let store = ManualCuffLogStore(fileURL: file)
        let row = try reading()
        do { _ = try await store.entries(); XCTFail("Invalid existing file cannot be treated as empty") } catch { }
        do { _ = try await store.add(row); XCTFail("Invalid existing file must not be overwritten") } catch { }
        do {
            _ = try await store.mergeBackup(ManualCuffArchive(entries: [row]).encoded())
            XCTFail("Invalid existing file must not be overwritten on import")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: file), invalid)
    }

    func testPrivateMarkerExcludedFromDiagnosticFullZIPAndAutomaticChunkRepository() throws {
        let folder = try root()
        let support = folder.appendingPathComponent("support", isDirectory: true)
        let documents = folder.appendingPathComponent("documents", isDirectory: true)
        let privateDir = support.appendingPathComponent(ManualCuffLogStore.directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: privateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let marker = "SYNTHETIC_PRIVATE_CUFF_MARKER"
        let payload = try ManualCuffArchive(entries: [reading(source: marker)]).encoded()
        let file = privateDir.appendingPathComponent(ManualCuffLogStore.fileName)
        try payload.write(to: file)
        let prefs: [String: Any] = ["strap.private.cuff.fixture": payload]
        // Do not inherit app identity, capture registry, or backup settings.
        let suite = "ManualCuffLogPrivacyTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        func absent(_ bytes: Data) {
            XCTAssertNil(bytes.range(of: Data(marker.utf8)))
            XCTAssertNil(bytes.range(of: Data("strap.private.cuff.fixture".utf8)))
        }
        for full in [false, true] {
            let url = try PersistenceDiagnostics.write(support: support, documents: documents,
                preferences: prefs, destinationDirectory: folder, fullBackup: full, defaults: defaults)
            let archive = try Archive(url: url, accessMode: .read)
            XCTAssertFalse(archive.contains { $0.path.contains(ManualCuffLogStore.directoryName) })
            for member in archive where member.path == "manifest.json" || member.path == "persisted-records.plist" {
                var bytes = Data()
                _ = try archive.extract(member) { bytes.append($0) }
                absent(bytes)
            }
            XCTAssertEqual(try Data(contentsOf: file), payload)
        }
        var repository = ChunkedBackupRepository(root: folder.appendingPathComponent("private-test-repository"))
        repository.reserveBytes = 0
        _ = try PersistenceDiagnostics.write(support: support, documents: documents,
            preferencesProvider: { prefs }, destinationDirectory: folder, fullBackup: true, defaults: defaults,
            packager: { staged, manifest in
                try DailyLocalBackup.publishSnapshot(folder: staged, manifest: manifest,
                                                     repository: repository, now: Date())
            })
        let snapshot = try XCTUnwrap(repository.snapshots().first)
        XCTAssertFalse(snapshot.files.contains { $0.path.contains(ManualCuffLogStore.directoryName) })
        let restored = folder.appendingPathComponent("materialized", isDirectory: true)
        try repository.materialize(snapshot.id, to: restored)
        for name in ["manifest.json", "persisted-records.plist"] {
            absent(try Data(contentsOf: restored.appendingPathComponent(name)))
        }
        XCTAssertEqual(try Data(contentsOf: file), payload)
    }
}
