import Foundation
import XCTest
@testable import Strap

final class HybridAIReviewTests: XCTestCase {
    func testLocalCannotRequest() {
        XCTAssertThrowsError(try HybridAIReview.makeRequest(provider: .local, model: "", custom: "", key: "",
            purpose: .connectionTest, summary: nil))
    }

    func testRejectUnsafeEndpointsAndInvalidModels() {
        for endpoint in ["http://pc/v1/chat/completions", "https://user:pw@pc/v1/chat/completions",
                         "https://pc/v1/chat/completions?key=abc", "https://pc/v1/chat/completions#fragment",
                         "https://pc/other"] {
            XCTAssertThrowsError(try HybridAIReview.endpoint(for: .ollama, model: "test", custom: endpoint))
        }
        XCTAssertThrowsError(try HybridAIReview.endpoint(for: .gemini, model: "../other", custom: ""))
    }

    func testCredentialsScopedAndNeverInBody() throws {
        let a = try HybridAIReview.endpoint(for: .custom, model: "test", custom: "https://a.example/v1/chat/completions")
        let b = try HybridAIReview.endpoint(for: .custom, model: "test", custom: "https://b.example/v1/chat/completions")
        XCTAssertNotEqual(HybridAIProvider.custom.keyService(endpoint: a), HybridAIProvider.custom.keyService(endpoint: b))
        let request = try HybridAIReview.makeRequest(provider: .openAI, model: "test", custom: "", key: "secret-123",
            purpose: .connectionTest, summary: nil)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-123")
        XCTAssertFalse(String(decoding: request.httpBody!, as: UTF8.self).contains("secret-123"))
    }

    func testConnectionTestNeverSharesSummary() throws {
        var snapshot = PersonalAICore.Snapshot()
        snapshot.accepted = 98765
        snapshot.scope = "PRIVATE_SCOPE"
        let summary = HybridAIReview.Summary(snapshot)
        let test = try HybridAIReview.makeRequest(provider: .gemini, model: "gemini-test", custom: "", key: "key",
            purpose: .connectionTest, summary: summary)
        XCTAssertFalse(String(decoding: test.httpBody!, as: UTF8.self).contains("98765"))
        let review = try HybridAIReview.makeRequest(provider: .gemini, model: "gemini-test", custom: "", key: "key",
            purpose: .advisoryReview, summary: summary)
        let body = String(decoding: review.httpBody!, as: UTF8.self)
        XCTAssertTrue(body.contains("98765"))
        XCTAssertFalse(body.contains("PRIVATE_SCOPE"))
        XCTAssertEqual(review.value(forHTTPHeaderField: "x-goog-api-key"), "key")
    }

    func testProviderResponseFormats() throws {
        XCTAssertEqual(try HybridAIReview.parse(Data(#"{"choices":[{"message":{"content":"OK"}}]}"#.utf8), provider: .ollama), "OK")
        XCTAssertEqual(try HybridAIReview.parse(Data(#"{"content":[{"type":"text","text":"OK"}]}"#.utf8), provider: .anthropic), "OK")
        XCTAssertEqual(try HybridAIReview.parse(Data(#"{"candidates":[{"content":{"parts":[{"text":"hidden","thought":true},{"text":"OK"}]}}]}"#.utf8), provider: .gemini), "OK")
    }

    func testMissingKeyAndOptionalOllamaToken() throws {
        XCTAssertThrowsError(try HybridAIReview.makeRequest(provider: .anthropic, model: "test", custom: "", key: "",
            purpose: .connectionTest, summary: nil))
        let request = try HybridAIReview.makeRequest(provider: .ollama, model: "qwen2.5:7b",
            custom: "https://pc.example/v1/chat/completions", key: "", purpose: .connectionTest, summary: nil)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }
}
