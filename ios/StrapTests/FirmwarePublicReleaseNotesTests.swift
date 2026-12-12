import Foundation
import XCTest
@testable import Strap

final class FirmwarePublicReleaseNotesTests: XCTestCase {
    private let title = "WHOOP 5.0/MG Firmware Release Notes"

    func testExplicitCurrentVersionFromPublicArticleShape() {
        let html = """
        <h1>\(title)</h1>
        <div>Firmware version <strong>50.44.1.0</strong> (Current&nbsp;Version)</div>
        <div>Firmware version 50.43.2.0</div>
        <div>Firmware version 50.43.1.0</div>
        """
        XCTAssertEqual(FirmwarePublicReleaseNotes.parse(html), "50.44.1.0")
    }

    func testNoGuessFromOtherReleaseNumbers() {
        XCTAssertNil(FirmwarePublicReleaseNotes.parse("\(title) Firmware version 50.44.1.0"))
        XCTAssertNil(FirmwarePublicReleaseNotes.parse("WHOOP 4.0 Firmware Release Notes Firmware version 50.44.1.0 (Current Version)"))
        XCTAssertNil(FirmwarePublicReleaseNotes.parse("\(title) Loading Sorry to interrupt CSS Error"))
        XCTAssertNil(FirmwarePublicReleaseNotes.parse("\(title) <script>Firmware version 50.44.1.0 (Current Version)</script>"))
        XCTAssertNil(FirmwarePublicReleaseNotes.parse("\(title) <!-- Firmware version 50.44.1.0 (Current Version) -->"))
        XCTAssertNil(FirmwarePublicReleaseNotes.parse("\(title) Firmware version 50.44.1.0 (Current Version) Firmware version 50.45.1.0 (Current Version)"))
        XCTAssertNil(FirmwarePublicReleaseNotes.parse("\(title) Firmware version 50.44.1.0.2 (Current Version)"))
        XCTAssertNil(FirmwarePublicReleaseNotes.parse(String(repeating: "a", count: FirmwarePublicReleaseNotes.maximumBytes + 1)))
    }

    func testNumericComparisonAndUnknownVersion() {
        XCTAssertEqual(FirmwarePublicReleaseNotes.compare(observed: "50.9.1.0", published: "50.44.1.0"), .newerPublicRelease)
        XCTAssertEqual(FirmwarePublicReleaseNotes.compare(observed: "50.44.1.0", published: "50.44.1.0"), .matchesPublicRelease)
        XCTAssertEqual(FirmwarePublicReleaseNotes.compare(observed: "50.44.10.0", published: "50.44.1.0"), .observedNewer)
        XCTAssertEqual(FirmwarePublicReleaseNotes.compare(observed: nil, published: "50.44.1.0"), .unknown)
        XCTAssertEqual(FirmwarePublicReleaseNotes.compare(observed: "41.44.1.0", published: "50.44.1.0"), .unknown)
        XCTAssertEqual(FirmwarePublicReleaseNotes.compare(observed: "50.44.x.0", published: "50.44.1.0"), .unknown)
        XCTAssertNil(FirmwarePublicReleaseNotes.components("50.44..0"))
        XCTAssertNil(FirmwarePublicReleaseNotes.components("50.44.1.-1"))
        XCTAssertNil(FirmwarePublicReleaseNotes.components("50.4444.1.0"))
    }

    func testOnlyExactPublicHTMLResponseAccepted() throws {
        let source = try XCTUnwrap(FirmwarePublicReleaseNotes.sourceURL)
        func response(_ url: URL, _ status: Int, _ type: String, _ length: Int) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": type, "Content-Length": String(length)]))
        }
        XCTAssertTrue(FirmwarePublicReleaseNotes.acceptsResponse(try response(source, 200, "text/html", 1024)))
        XCTAssertFalse(FirmwarePublicReleaseNotes.acceptsResponse(try response(source, 302, "text/html", 1024)))
        XCTAssertFalse(FirmwarePublicReleaseNotes.acceptsResponse(try response(source, 503, "text/html", 1024)))
        XCTAssertFalse(FirmwarePublicReleaseNotes.acceptsResponse(try response(source, 200, "application/octet-stream", 1024)))
        XCTAssertFalse(FirmwarePublicReleaseNotes.acceptsResponse(try response(source, 200, "text/html", FirmwarePublicReleaseNotes.maximumBytes + 1)))
        let other = try XCTUnwrap(URL(string: "https://example.com/firmware"))
        XCTAssertFalse(FirmwarePublicReleaseNotes.acceptsResponse(try response(other, 200, "text/html", 1024)))
    }
}
