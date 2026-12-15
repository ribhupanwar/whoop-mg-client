import Foundation
import XCTest
@testable import Strap

final class LocalCoachMemoryTests: XCTestCase {
    func testFindsMatchingTopicsAndLeavesOutUnrelatedOrRecentQuestions() {
        var memory = LocalCoachMemory()
        memory.record(question: "How have I slept?", answer: "Sleep reply")
        memory.record(question: "My bedtime keeps changing", answer: "Bedtime reply")
        memory.record(question: "Tell me about running", answer: "Running reply")

        let replies = memory.relevant(to: "Can neend improve?", excluding: ["My bedtime keeps changing"])
        XCTAssertEqual(replies.map(\.answer), ["Sleep reply"])
        XCTAssertTrue(memory.relevant(to: "What's the weather today?", excluding: []).isEmpty)
    }

    func testRetainsOnlyBoundedRecentConversationsAndRanksTiesByRecency() {
        var memory = LocalCoachMemory()
        for offset in 0..<(LocalCoachMemory.capacity + 4) {
            memory.record(question: "Sleep question \(offset)", answer: String(repeating: "x", count: 2_000))
        }
        XCTAssertEqual(memory.exchanges.count, LocalCoachMemory.capacity)
        XCTAssertEqual(memory.exchanges.first?.question, "Sleep question 4")
        XCTAssertEqual(memory.exchanges.last?.answer.utf8.count, 1_800)
        XCTAssertEqual(memory.relevant(to: "Nap", excluding: []).map(\.question),
                       ["Sleep question 63", "Sleep question 62"])
    }

    func testDiskRoundTripAndDeletionAcrossStoreInstances() async throws {
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: location) }
        let writer = LocalCoachMemoryStore(directory: location)
        let reader = LocalCoachMemoryStore(directory: location)
        let initial = try await reader.read()
        XCTAssertTrue(initial.exchanges.isEmpty)
        try await writer.record(question: "How's my sleep?", answer: "Sleep context")
        try await writer.record(question: "What's my strain?", answer: "Strain context")
        let stored = try await reader.read()
        XCTAssertEqual(stored.exchanges.map(\.answer), ["Sleep context", "Strain context"])
        try await reader.delete(try XCTUnwrap(stored.exchanges.first?.id))
        let afterDelete = try await writer.read()
        XCTAssertEqual(afterDelete.exchanges.map(\.answer), ["Strain context"])
        try await writer.reset()
        let afterReset = try await reader.read()
        XCTAssertTrue(afterReset.exchanges.isEmpty)
    }
}
