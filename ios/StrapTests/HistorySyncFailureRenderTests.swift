import SwiftUI
import UIKit
import XCTest
@testable import Strap

/// Renders the same failure content used by Home without constructing an
/// AppStore, reading a retained incident, changing defaults or issuing a retry.
final class HistorySyncFailureRenderTests: XCTestCase {
    private enum FixtureError: Error { case invalidRenderBounds, oversizedPNG }

    private func syntheticIncident() -> HistoryOffloadIncident {
        var traffic = HistoryOffloadDataEvidence()
        traffic.observe(type: BandPacket.metadata)
        traffic.observe(type: BandPacket.consoleLog)
        traffic.observe(type: BandPacket.hardwareEvent)
        return HistoryOffloadIncident(
            peerID: "synthetic-fixture-peer", observedAt: Date(timeIntervalSince1970: 1000),
            firmware: nil, stage: .backlogWithoutRecords, requestWritten: true,
            requestAccepted: true, reportedPages: 4, dataBytesDuringPass: 960,
            dataBytesAfterAcceptance: 960, rejectedDataCallbacks: 0, historicalFrames: 0,
            dataRouteEvidence: traffic, unverifiedSequenceGaps: nil, confirmedScopedFrameCount: 3)
    }

    @MainActor
    private func render(_ warning: HistorySyncWarningPresentation.FailureCard,
                        incident: HistoryOffloadIncident, expanded: Bool = false,
                        attachmentName: String? = nil) throws -> UIImage {
        // The fixture is only this production view, not a snapshot of the app.
        let content = BandDevicePanel {
            HistorySyncFailureContent(warning: warning, incident: incident,
                                      detailsExpanded: .constant(expanded))
        }
        .frame(width: 360)
        .background(Color.appBG)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, .medium)
        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
        .environment(\.layoutDirection, .leftToRight)

        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: 360, height: nil)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.uiImage, "Render the actual shared production failure content")
        XCTAssertEqual(image.size.width, 360, accuracy: 1)
        XCTAssertTrue(image.size.height.isFinite)
        XCTAssertGreaterThan(image.size.height, 0)
        XCTAssertLessThanOrEqual(image.size.height, 1024)
        guard image.size.width.isFinite, image.size.width >= 359, image.size.width <= 361,
              image.size.height.isFinite, image.size.height > 0, image.size.height <= 1024 else {
            throw FixtureError.invalidRenderBounds
        }
        let png = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(png.count, 0)
        XCTAssertLessThanOrEqual(png.count, 2 * 1024 * 1024)
        guard !png.isEmpty, png.count <= 2 * 1024 * 1024 else { throw FixtureError.oversizedPNG }
        if let attachmentName {
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = attachmentName
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        return image
    }

    @MainActor
    func testQualifiedWaitRendersClockAndCollapsedExactDiagnostics() throws {
        let incident = syntheticIncident()
        let error = OffBodyBacklogRetryLease.failureMessage
        let warning = HistorySyncWarningPresentation.failureCard(
            incident: incident, incomplete: true, currentError: error,
            qualifiedRetryWaiting: true, competingFailureEvidence: false)
        XCTAssertEqual(warning.kind, .qualifiedRetryWait)
        XCTAssertEqual(warning.title, "Waiting to retry band history")
        XCTAssertEqual(warning.headerSymbol, "clock")
        XCTAssertFalse(warning.usesWarningTone)
        XCTAssertTrue(warning.diagnosticsInitiallyCollapsed)
        XCTAssertFalse(warning.primaryDetail.contains(error))
        XCTAssertTrue(warning.primaryDetail.contains("Sensor history is still unverified"))
        XCTAssertTrue(warning.primaryDetail.contains("reported off wrist during the last transfer"))
        XCTAssertNil(warning.inlineGuidance)
        XCTAssertEqual(warning.detail, error, "The exact error remains available in the details")
        let collapsed = try render(warning, incident: incident,
                                   attachmentName: "synthetic-qualified-retry-wait")
        let expanded = try render(warning, incident: incident, expanded: true)
        XCTAssertGreaterThan(expanded.size.height, collapsed.size.height,
                             "The production disclosure must actually render its expanded diagnostic content")
    }

    @MainActor
    func testAuxiliaryWithoutLeaseRendersUnverifiedWarning() throws {
        let incident = syntheticIncident()
        let error = OffBodyBacklogRetryLease.failureMessage
        let warning = HistorySyncWarningPresentation.failureCard(
            incident: incident, incomplete: true, currentError: error,
            qualifiedRetryWaiting: false, competingFailureEvidence: false)
        XCTAssertEqual(warning.kind, .auxiliaryUnverified)
        XCTAssertEqual(warning.title, "Sensor history still unverified")
        XCTAssertEqual(warning.headerSymbol, "exclamationmark.circle")
        XCTAssertTrue(warning.usesWarningTone)
        XCTAssertFalse(warning.diagnosticsInitiallyCollapsed)
        XCTAssertEqual(warning.primaryDetail, error)
        let guidance = try XCTUnwrap(warning.inlineGuidance)
        XCTAssertTrue(guidance.contains("retained incident"))
        XCTAssertTrue(guidance.contains("If the band is off wrist"))
        XCTAssertFalse(guidance.contains("will retry"))
        _ = try render(warning, incident: incident,
                       attachmentName: "synthetic-unverified-without-retry-lease")
    }

    @MainActor
    func testCompetingFailureRendersActualWarningEvenWithOldAuxiliaryIncident() throws {
        let incident = syntheticIncident()
        let error = "History save failed; synthetic fixture."
        let warning = HistorySyncWarningPresentation.failureCard(
            incident: incident, incomplete: true, currentError: error,
            qualifiedRetryWaiting: true, competingFailureEvidence: true)
        XCTAssertEqual(warning.kind, .attention)
        XCTAssertEqual(warning.title, "History sync needs attention")
        XCTAssertEqual(warning.headerSymbol, "exclamationmark.circle")
        XCTAssertTrue(warning.usesWarningTone)
        XCTAssertFalse(warning.diagnosticsInitiallyCollapsed)
        XCTAssertEqual(warning.primaryDetail, error)
        XCTAssertNil(warning.inlineGuidance)
        _ = try render(warning, incident: incident,
                       attachmentName: "synthetic-competing-failure-warning")
    }
}
