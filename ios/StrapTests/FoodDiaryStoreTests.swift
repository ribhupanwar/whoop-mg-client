import XCTest
@testable import Strap

final class FoodDiaryStoreTests: XCTestCase {
    private func entry(id: UUID = UUID(), name: String = "Synthetic meal",
                       amount: Double = 50) -> FoodDiaryEntry {
        FoodDiaryEntry(id: id, eatenAt: Date(timeIntervalSince1970: 1_800_000_000), name: name,
                       basis: .per100g, amount: amount, nutrients: .init(values: ["energy": 100, "protein": 0]),
                       source: .manual, sourceReference: nil)
    }

    func testConcurrentAddsRelaunchMergeAndCorrection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("diary.json")
        let store = FoodDiaryStore(fileURL: url)
        let empty = try await store.entries()
        XCTAssertTrue(empty.isEmpty)
        let rows = (0..<20).map { entry(name: "Synthetic \($0)") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for row in rows { group.addTask { _ = try await store.add(row) } }
            try await group.waitForAll()
        }
        let restored = FoodDiaryStore(fileURL: url)
        let all = try await restored.entries()
        XCTAssertEqual(Set(all.map(\.id)), Set(rows.map(\.id)))
        let bytes = try await restored.exportData()
        let same = try await restored.mergeImport(bytes)
        XCTAssertEqual(same, all)
        let first = rows[0]
        let revised = entry(id: first.id, name: "Corrected", amount: 75)
        let corrected = try await restored.replace(original: first, revised: revised)
        XCTAssertTrue(corrected.contains(revised))
        do {
            _ = try await restored.replace(original: first, revised: entry(id: first.id, name: "Stale"))
            XCTFail("Stale correction must not overwrite a newer entry")
        } catch {}
        do {
            _ = try await restored.mergeImport(bytes)
            XCTFail("Conflicting restore must not overwrite a corrected entry")
        } catch {}
        let afterConflict = try await restored.entries()
        XCTAssertEqual(afterConflict, corrected)
        do {
            _ = try await restored.delete(original: first)
            XCTFail("Stale deletion must not delete a newer entry")
        } catch {}
        let afterDelete = try await restored.delete(original: revised)
        XCTAssertEqual(afterDelete.count, 19)
    }

    func testCorruptOrInvalidDiaryCannotBeSilentlyOverwritten() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("diary.json")
        let bad = Data("{not-json".utf8)
        try bad.write(to: url)
        let store = FoodDiaryStore(fileURL: url)
        do { _ = try await store.add(entry()); XCTFail("Corrupt diary must fail closed") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), bad)
        XCTAssertThrowsError(try FoodDiaryArchive.decode(Data(repeating: 32, count: FoodDiaryArchive.byteLimit+1)))
        let invalid = entry(amount: -1)
        XCTAssertThrowsError(try FoodDiaryArchive(entries: [invalid]).encoded())
        let repeated = entry()
        XCTAssertThrowsError(try FoodDiaryArchive(entries: [repeated, repeated]).encoded())
    }
}
