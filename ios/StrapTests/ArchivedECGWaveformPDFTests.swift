import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import Strap

final class ArchivedECGWaveformPDFTests: XCTestCase {
    private func filteredFrame(seconds: UInt32 = 1_700_000_000,
                               samples: [Int16] = [-2, 0, 3]) -> [UInt8] {
        precondition(samples.count <= 100)
        var frame = [UInt8](repeating: 0, count: 228)
        frame[0] = 0x2F
        frame[1] = 17
        frame[3] = 10
        frame[7] = UInt8(seconds & 0xFF)
        frame[8] = UInt8((seconds >> 8) & 0xFF)
        frame[9] = UInt8((seconds >> 16) & 0xFF)
        frame[10] = UInt8((seconds >> 24) & 0xFF)
        frame[11] = 0x34
        frame[12] = 0x12
        frame[14] = 0x08
        frame[24] = UInt8(samples.count)
        for (index, sample) in samples.enumerated() {
            let word = UInt16(bitPattern: sample)
            frame[26 + 2 * index] = UInt8(word & 0xFF)
            frame[27 + 2 * index] = UInt8(word >> 8)
        }
        return frame
    }

    private func maximumRawFrame() -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 1572)
        frame[0] = 0x2B
        frame[1] = 16
        frame.replaceSubrange(3..<7, with: [0xFF, 0xFF, 0xFF, 0xFF])
        frame.replaceSubrange(7..<11, with: [0xFF, 0xFF, 0xFF, 0xFF])
        frame[11] = 0xFF
        frame[12] = 0xFF
        frame[13] = 0xFF
        frame[14] = 0
        frame[17] = 0xFF
        frame[18] = 0xFF
        frame[24] = 0xF4
        frame[25] = 0x01
        for index in 0..<500 {
            frame.replaceSubrange((26 + 3 * index)..<(29 + 3 * index),
                                  with: index.isMultiple(of: 2) ? [0x02, 0, 0] : [0x01, 0xFF, 0xFF])
        }
        return frame
    }

    func testExtremeCodeCoordinatesStayInsidePlotAndPreserveOrdering() throws {
        let codes: [Int32] = [.min, 0, .max]
        let plot = try ArchivedECGWaveformPDF.plot(for: codes)
        XCTAssertEqual(plot.sampleMinimum, Int32.min)
        XCTAssertEqual(plot.sampleMaximum, Int32.max)
        XCTAssertEqual(plot.points.count, codes.count)
        let bounds = ArchivedECGWaveformPDF.plotBounds
        for point in plot.points {
            XCTAssertTrue(point.x.isFinite && point.y.isFinite)
            XCTAssertTrue(bounds.insetBy(dx: 4, dy: 4).contains(point))
        }
        XCTAssertLessThan(plot.points[0].x, plot.points[1].x)
        XCTAssertLessThan(plot.points[1].x, plot.points[2].x)
        XCTAssertGreaterThan(plot.points[0].y, plot.points[1].y)
        XCTAssertGreaterThan(plot.points[1].y, plot.points[2].y)
    }

    func testOneSampleAndFlatlineUseCenterWithoutInventingVariation() throws {
        let single = try ArchivedECGWaveformPDF.plot(for: [5])
        let flat = try ArchivedECGWaveformPDF.plot(for: [5, 5, 5])
        let bounds = ArchivedECGWaveformPDF.plotBounds
        XCTAssertEqual(single.sampleMinimum, 5)
        XCTAssertEqual(single.sampleMaximum, 5)
        let point = try XCTUnwrap(single.points.first)
        XCTAssertEqual(point.x, bounds.midX, accuracy: 0.0001)
        XCTAssertEqual(point.y, bounds.midY, accuracy: 0.0001)
        XCTAssertEqual(flat.points.count, 3)
        XCTAssertTrue(flat.points.allSatisfy { $0.y == bounds.midY })
        XCTAssertLessThan(flat.points[0].x, flat.points[1].x)
    }

    func testEmptyAndOversizedPlotRejected() {
        XCTAssertThrowsError(try ArchivedECGWaveformPDF.plot(for: []))
        XCTAssertThrowsError(try ArchivedECGWaveformPDF.plot(
            for: [Int32](repeating: 0, count: ArchivedECGWaveformPDF.maximumSamples + 1)))
        XCTAssertNil(ArchivedECGSegment(inner: filteredFrame(samples: [])))
    }

    func testMissingRawQualityAndStatusLabelsStayUnavailable() {
        let labels = ArchivedECGWaveformPDF.statusLabels(qualityCode: nil, status: nil)
        XCTAssertEqual(labels, [
            "Raw quality code: unavailable | raw lead-contact bit: unavailable",
            "Raw progress byte: unavailable | raw unreadable flag byte: unavailable",
            "Archive invalid/aborted: unavailable | terminal: unavailable",
            "Decoded unreadable issue flags: unavailable"
        ])
    }

    @MainActor
    private func pageText(for segment: ArchivedECGSegment) throws -> String {
        let data = try ArchivedECGWaveformPDF.data(for: segment)
        XCTAssertTrue(data.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D]))
        XCTAssertLessThanOrEqual(data.count, 2 * 1024 * 1024)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pdf.pageCount, 1)
        let page = try XCTUnwrap(pdf.page(at: 0))
        let bounds = page.bounds(for: .mediaBox)
        XCTAssertEqual(bounds.width, ArchivedECGWaveformPDF.pageBounds.width, accuracy: 0.1)
        XCTAssertEqual(bounds.height, ArchivedECGWaveformPDF.pageBounds.height, accuracy: 0.1)
        let text = try XCTUnwrap(page.string)
        return text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    @MainActor
    func testPDFUsesRawFrameProvenanceNotDeviceIdentifierAndJSONStaysExact() throws {
        let frame = filteredFrame()
        let device = "synthetic-private-band-identifier"
        let segment = try XCTUnwrap(ArchivedECGSegment(inner: frame, source: device))
        let jsonBefore = try segment.exportData()
        let text = try pageText(for: segment)
        XCTAssertTrue(text.contains("WHOOP MG passive archive"))
        XCTAssertTrue(text.contains("R17 filtered"))
        XCTAssertTrue(text.contains("Band history"))
        XCTAssertTrue(text.contains("Device attribution: recorded (identifier omitted)"))
        XCTAssertFalse(text.contains(device))
        XCTAssertTrue(text.contains("2023-11-14T22:13:20Z"))
        XCTAssertTrue(text.contains("Raw band Unix seconds: 1700000000"))
        XCTAssertTrue(text.contains("raw subseconds: 4660"))
        XCTAssertTrue(text.contains("Frame sequence: 10"))
        XCTAssertTrue(text.contains("Raw quality code: 0"))
        XCTAssertTrue(text.contains("raw lead-contact bit: 1 (set)"))
        XCTAssertTrue(text.contains("Raw progress byte: 0"))
        XCTAssertTrue(text.contains("raw unreadable flag byte: 0x00"))
        XCTAssertTrue(text.contains("Archive invalid/aborted: no"))
        XCTAssertTrue(text.contains("Decoded unreadable issue flags: none reported"))
        XCTAssertTrue(text.contains("Flags do not establish clinical signal quality"))
        XCTAssertTrue(text.contains("uncalibrated native codes"))
        XCTAssertTrue(text.contains("Native code maximum: 3"))
        XCTAssertTrue(text.contains("Native code minimum: -2"))
        XCTAssertTrue(text.contains("Sample index (zero-based): 0...2"))
        XCTAssertTrue(text.contains("no time scale or sample frequency inferred"))
        XCTAssertTrue(text.contains("Not a clinical ECG interpretation"))
        XCTAssertFalse(text.contains("mV"))
        XCTAssertEqual(try segment.exportData(), jsonBefore)
        XCTAssertEqual(segment.samples, [-2, 0, 3])
        XCTAssertEqual(segment.inner, frame)
    }

    @MainActor
    func testInvalidContactLossAndUnreadableFlagsStayVisibleInPDF() throws {
        var frame = filteredFrame()
        frame[13] = 42
        frame[14] = 0x00
        frame[17] = 0xFF
        frame[18] = 0x83
        let segment = try XCTUnwrap(ArchivedECGSegment(inner: frame))
        let jsonBefore = try segment.exportData()
        XCTAssertTrue(segment.hasAbortedStatus)
        XCTAssertEqual(segment.status?.presence, false)
        XCTAssertFalse(segment.unreadableReasons.isEmpty)
        let text = try pageText(for: segment)
        XCTAssertTrue(text.contains("Raw quality code: 42"))
        XCTAssertTrue(text.contains("raw lead-contact bit: 0 (clear)"))
        XCTAssertTrue(text.contains("Raw progress byte: 255"))
        XCTAssertTrue(text.contains("raw unreadable flag byte: 0x83"))
        XCTAssertTrue(text.contains("Archive invalid/aborted: yes"))
        XCTAssertTrue(text.contains("terminal: \(segment.hasTerminalStatus ? "yes" : "no")"))
        XCTAssertTrue(text.contains("Decoded unreadable issue flags: observed (\(segment.unreadableReasons.count))"))
        XCTAssertTrue(text.contains("See JSON for decoded flags"))
        XCTAssertTrue(text.contains("Not a clinical ECG interpretation"))
        XCTAssertEqual(try segment.exportData(), jsonBefore)
    }

    @MainActor
    func testMissingClockDeviceAttributionAndStatusRemainUnavailable() throws {
        var segment = try XCTUnwrap(ArchivedECGSegment(
            inner: filteredFrame(seconds: 0, samples: [7]), source: " "))
        // Exercise absent decoded status independently of the retained raw
        // quality code which the archive stores at construction.
        segment.status = nil
        let text = try pageText(for: segment)
        XCTAssertTrue(text.contains("Device attribution: unavailable"))
        XCTAssertTrue(text.contains("Band frame UTC display: unavailable"))
        XCTAssertFalse(text.contains("1970-01-01T00:00:00Z"))
        XCTAssertTrue(text.contains("Raw band Unix seconds: 0"))
        XCTAssertTrue(text.contains("Sample index (zero-based): 0...0"))
        XCTAssertTrue(text.contains("Wire signal shape: flatline"))
        XCTAssertTrue(text.contains("Raw quality code: 0"))
        XCTAssertTrue(text.contains("raw lead-contact bit: unavailable"))
        XCTAssertTrue(text.contains("Raw progress byte: unavailable"))
        XCTAssertTrue(text.contains("raw unreadable flag byte: unavailable"))
        XCTAssertTrue(text.contains("Archive invalid/aborted: unavailable"))
        XCTAssertTrue(text.contains("Decoded unreadable issue flags: unavailable"))
    }

    @MainActor
    func testMaximumRawFrameAndProvenanceFitSinglePage() throws {
        let segment = try XCTUnwrap(ArchivedECGSegment(
            inner: maximumRawFrame(),
            source: String(repeating: "sensitive-identifier", count: 1000)))
        XCTAssertEqual(segment.samples.count, 500)
        let plot = try ArchivedECGWaveformPDF.plot(for: segment.samples)
        XCTAssertEqual(plot.sampleMinimum, -131_072)
        XCTAssertEqual(plot.sampleMaximum, 131_071)
        XCTAssertEqual(plot.points.count, 500)
        let text = try pageText(for: segment)
        XCTAssertTrue(text.contains("R16 raw"))
        XCTAssertTrue(text.contains("Band live capture"))
        XCTAssertTrue(text.contains("Raw band Unix seconds: 4294967295"))
        XCTAssertTrue(text.contains("raw subseconds: 65535"))
        XCTAssertTrue(text.contains("Frame sequence: 4294967295"))
        XCTAssertTrue(text.contains("Raw quality code: 255"))
        XCTAssertTrue(text.contains("raw unreadable flag byte: 0xFF"))
        XCTAssertTrue(text.contains("Sample index (zero-based): 0...499"))
        XCTAssertTrue(text.contains("Native code maximum: 131071"))
        XCTAssertTrue(text.contains("Native code minimum: -131072"))
        XCTAssertFalse(text.contains("sensitive-identifier"))
    }

    func testExportPresentationKeepsPDFKindAndBytesUntilMatchingTerminal() throws {
        let pdf = Data([0x25, 0x50, 0x44, 0x46])
        let json = Data([0x7B, 0x7D])
        var presentation = ECGArchiveExportPresentation<Data>()
        XCTAssertFalse(presentation.isInFlight)
        XCTAssertFalse(presentation.retire(nil))
        let first = try XCTUnwrap(presentation.begin(.waveformPDF, document: pdf))
        XCTAssertEqual(presentation.kind, .waveformPDF)
        XCTAssertEqual(presentation.kind?.contentType, UTType.pdf)
        XCTAssertEqual(presentation.kind?.defaultFilename, "STRAP-ECG-Waveform")
        XCTAssertEqual(presentation.document, pdf)
        XCTAssertTrue(presentation.isPresented(first))
        presentation.setPresented(false, token: first)
        XCTAssertFalse(presentation.isPresented(first))
        XCTAssertTrue(presentation.isInFlight)
        XCTAssertNil(presentation.begin(.sessionJSON, document: json))
        XCTAssertNil(presentation.begin(.segmentJSON, document: json))
        XCTAssertEqual(presentation.document, pdf)
        XCTAssertEqual(presentation.kind, .waveformPDF)
        XCTAssertFalse(presentation.retire(UUID()))
        presentation.setPresented(true, token: first)
        XCTAssertFalse(presentation.isPresented(first))
        XCTAssertTrue(presentation.retire(first))
        XCTAssertNil(presentation.kind)
        XCTAssertNil(presentation.document)
        XCTAssertFalse(presentation.isInFlight)
        XCTAssertFalse(presentation.retire(first))
    }

    func testExportPresentationKeepsNewJSONAndPDFIndependentOfStaleCallbacks() throws {
        let session = Data([1])
        let segment = Data([2])
        let waveform = Data([3])
        var presentation = ECGArchiveExportPresentation<Data>()
        let first = try XCTUnwrap(presentation.begin(.sessionJSON, document: session))
        XCTAssertEqual(presentation.kind, .sessionJSON)
        XCTAssertEqual(presentation.kind?.contentType, UTType.json)
        XCTAssertEqual(presentation.kind?.defaultFilename, "STRAP-ECG")
        XCTAssertEqual(presentation.document, session)
        presentation.setPresented(false, token: first)
        XCTAssertTrue(presentation.retire(first))
        let second = try XCTUnwrap(presentation.begin(.segmentJSON, document: segment))
        XCTAssertNotEqual(first, second)
        presentation.setPresented(false, token: first)
        XCTAssertTrue(presentation.isPresented(second))
        XCTAssertFalse(presentation.retire(first))
        XCTAssertEqual(presentation.kind, .segmentJSON)
        XCTAssertEqual(presentation.kind?.contentType, UTType.json)
        XCTAssertEqual(presentation.kind?.defaultFilename, "STRAP-ECG")
        XCTAssertEqual(presentation.document, segment)
        XCTAssertTrue(presentation.retire(second))
        let third = try XCTUnwrap(presentation.begin(.waveformPDF, document: waveform))
        XCTAssertNotEqual(second, third)
        presentation.setPresented(false, token: second)
        XCTAssertTrue(presentation.isPresented(third))
        XCTAssertFalse(presentation.retire(first))
        XCTAssertFalse(presentation.retire(second))
        XCTAssertEqual(presentation.kind?.contentType, UTType.pdf)
        XCTAssertEqual(presentation.document, waveform)
        XCTAssertTrue(presentation.retire(third))
        XCTAssertFalse(presentation.isInFlight)
        XCTAssertNil(presentation.document)
    }

}
