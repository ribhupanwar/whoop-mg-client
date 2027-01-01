import XCTest
import ZIPFoundation
@testable import Strap

final class FoodDiaryPrivacyTests: XCTestCase {
    func testPrivateDiaryIsAbsentFromDiagnosticAndFullBackupArchives() throws {
        let suite = "strap.tests.food.privacy.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = root.appendingPathComponent("support")
        let documents = root.appendingPathComponent("documents")
        let foodDirectory = support.appendingPathComponent("StrapNutrition")
        try FileManager.default.createDirectory(at: foodDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let privateMarker = "SYNTHETIC_PRIVATE_MEAL_ONLY"
        let row = FoodDiaryEntry(id: UUID(), eatenAt: Date(), name: privateMarker,
                               basis: .per100g, amount: 50, nutrients: .init(values: ["energy": 100]),
                               source: .manual, sourceReference: nil)
        let file = foodDirectory.appendingPathComponent("diary-v1.json")
        let privateBytes = try FoodDiaryArchive(entries: [row]).encoded()
        try privateBytes.write(to: file)
        for full in [false, true] {
            let zip = try PersistenceDiagnostics.write(support: support, documents: documents,
                preferences: ["strap.nutrition.diary.v1": privateBytes], destinationDirectory: root, fullBackup: full,
                defaults: defaults)
            let archive = try Archive(url: zip, accessMode: .read)
            XCTAssertFalse(archive.contains { $0.path.contains("StrapNutrition") || $0.path.contains("diary-v1") })
            for member in archive where member.path == "manifest.json" || member.path == "persisted-records.plist" {
                var extracted = Data()
                _ = try archive.extract(member) { extracted.append($0) }
                XCTAssertNil(extracted.range(of: Data(privateMarker.utf8)))
                XCTAssertNil(extracted.range(of: Data("strap.nutrition.diary.v1".utf8)))
            }
            XCTAssertEqual(try Data(contentsOf: file), privateBytes)
            try FileManager.default.removeItem(at: zip)
        }
    }
}
