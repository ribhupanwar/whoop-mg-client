import Foundation
import XCTest
@testable import Strap

final class PersonalAICoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func rows(_ count: Int, offset: Int = 180, first: Int = 0) -> [PersonalAICore.Correction] {
        (first..<(first + count)).map { i in
            let start = 1_700_000_000 + i * 86_400
            return .init(day: String(format: "%04d", i), sourceStart: start,
                sourceEnd: start + 28_800, correctedStart: start + offset, correctedEnd: start + 28_800 + offset)
        }
    }

    func testNeedsIndependentHoldout() {
        let value = PersonalAICore.learn(previous: .init(), scope: "one", corrections: rows(27), now: now)
        XCTAssertNil(value.model)
        XCTAssertEqual(value.accepted, 0)
    }

    func testLearnsAndDoesNotRetrainSameEvidence() {
        let input = rows(28)
        let first = PersonalAICore.learn(previous: .init(), scope: "one", corrections: input, now: now)
        XCTAssertEqual(first.model?.startOffset, 180)
        XCTAssertEqual(first.model?.endOffset, 180)
        XCTAssertEqual(first.candidateMAE, 0)
        XCTAssertEqual(first.accepted, 1)
        let replay = PersonalAICore.learn(previous: first, scope: "one", corrections: input, now: now.addingTimeInterval(86400))
        XCTAssertEqual(replay.model, first.model)
        XCTAssertEqual(replay.accepted, 1)
    }

    func testFutureLabelsDoNotFitTrainingAndBadCandidateRejected() {
        let input = rows(14) + rows(14, offset: -180, first: 14)
        let result = PersonalAICore.learn(previous: .init(), scope: "one", corrections: input, now: now)
        XCTAssertNil(result.model)
        XCTAssertEqual(result.rejected, 1)
    }

    func testScopeResetAndDeletedTrainingRollback() {
        let input = rows(28)
        let first = PersonalAICore.learn(previous: .init(), scope: "one", corrections: input, now: now)
        let changed = PersonalAICore.learn(previous: first, scope: "two", corrections: [], now: now)
        XCTAssertNil(changed.model)
        let removed = PersonalAICore.learn(previous: first, scope: "one", corrections: Array(input.dropFirst()), now: now)
        XCTAssertNil(removed.model)
        XCTAssertEqual(removed.rollbacks, 1)
    }

    func testProspectiveRegressionRollsBack() {
        let first = PersonalAICore.learn(previous: .init(), scope: "one", corrections: rows(28), now: now)
        let later = PersonalAICore.learn(previous: first, scope: "one", corrections: rows(28) + rows(5, offset: 0, first: 28), now: now)
        XCTAssertNil(later.model)
        XCTAssertEqual(later.rollbacks, 1)
    }

    func testDuplicateAndConflictHandling() {
        let input = rows(28)
        XCTAssertEqual(PersonalAICore.normalized(input + [input[0]]).count, 28)
        XCTAssertEqual(PersonalAICore.normalized(input + rows(1, offset: 0)).count, 27)
    }

    func testPersistenceAndReset() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ai.json")
        let store = PersonalAICoreStore(url: url)
        let first = try await store.run(scope: "one", corrections: rows(28), now: now)
        let reopened = try await PersonalAICoreStore(url: url).read()
        XCTAssertEqual(first, reopened)
        try await store.reset()
        let cleared = try await store.read()
        XCTAssertNil(cleared.model)
    }
}
