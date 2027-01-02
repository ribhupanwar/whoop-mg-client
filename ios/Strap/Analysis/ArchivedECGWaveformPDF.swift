import Foundation
import UIKit

/// One archived MG frame only. Coordinates describe native sample order and
/// observed native-code extrema, never voltage, time, or clinical rhythm.
enum ArchivedECGWaveformPDF {
    static let maximumSamples = 500 // verified R16/R17 archive decoder limits
    static let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
    static let plotBounds = CGRect(x: 44, y: 387, width: 524, height: 247)

    enum ExportError: Error {
        case invalidSamples
        case invalidLayout
        case invalidPDF
    }

    struct Plot {
        let sampleMinimum: Int32
        let sampleMaximum: Int32
        let points: [CGPoint]
    }

    /// The trace is strictly inset so its stroke (or single-sample dot) cannot
    /// clip at the extrema. Int32 endpoints are converted before subtraction.
    static func plot(for samples: [Int32]) throws -> Plot {
        guard (1...maximumSamples).contains(samples.count),
              let minimum = samples.min(), let maximum = samples.max() else {
            throw ExportError.invalidSamples
        }
        let interior = plotBounds.insetBy(dx: 5, dy: 5)
        let lower = Double(minimum), upper = Double(maximum)
        let range = upper - lower
        let points = samples.enumerated().map { index, sample in
            let xFraction = samples.count == 1 ? 0.5 : Double(index) / Double(samples.count - 1)
            let yFraction = range == 0 ? 0.5 : (upper - Double(sample)) / range
            return CGPoint(x: interior.minX + CGFloat(xFraction) * interior.width,
                           y: interior.minY + CGFloat(yFraction) * interior.height)
        }
        return Plot(sampleMinimum: minimum, sampleMaximum: maximum, points: points)
    }

    /// Raw protocol and archive-status labels only. Missing status stays
    /// unavailable; neither a clear issue flag nor a set contact bit proves
    /// clinical signal quality. Keep absent quality independent of status.
    static func statusLabels(qualityCode: UInt8?, status: NativeECGStatus?) -> [String] {
        let quality = qualityCode.map { String($0) } ?? "unavailable"
        guard let status else {
            return [
                "Raw quality code: \(quality) | raw lead-contact bit: unavailable",
                "Raw progress byte: unavailable | raw unreadable flag byte: unavailable",
                "Archive invalid/aborted: unavailable | terminal: unavailable",
                "Decoded unreadable issue flags: unavailable"
            ]
        }
        let contact = status.presence ? "1 (set)" : "0 (clear)"
        let invalid = status.isInvalid ? "yes" : "no"
        let terminal = status.isTerminal ? "yes" : "no"
        let rawFlags = String(format: "0x%02X", Int(status.flagsRaw))
        let issues = status.unreadableReasons.isEmpty
            ? "none reported" : "observed (\(status.unreadableReasons.count))"
        return [
            "Raw quality code: \(quality) | raw lead-contact bit: \(contact)",
            "Raw progress byte: \(status.progressRaw) | raw unreadable flag byte: \(rawFlags)",
            "Archive invalid/aborted: \(invalid) | terminal: \(terminal)",
            "Decoded unreadable issue flags: \(issues)"
        ]
    }

    /// Memory-only drawing from an already selected, validated archive frame.
    /// No new database, HealthKit, network, temporary-file or metadata lookup.
    @MainActor
    static func data(for segment: ArchivedECGSegment) throws -> Data {
        let plot = try plot(for: segment.samples)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let clock = segment.id.seconds == 0
            ? "Band frame UTC display: unavailable (raw seconds = 0)"
            : "Band frame UTC display: \(formatter.string(from: segment.date))"
        // The raw source identifier may be identifying. Do not put it, the
        // archived inner frame or other hidden personal metadata in the PDF.
        let hasAttribution = segment.source.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let attribution = hasAttribution ? "Device attribution: recorded (identifier omitted)" : "Device attribution: unavailable"
        let upperLabel = "Native code maximum: \(plot.sampleMaximum)"
        let lowerLabel = "Native code minimum: \(plot.sampleMinimum)"
        let indexLabel = "Sample index (zero-based): 0...\(segment.samples.count - 1)"
        let shapeLabel = "Wire signal shape: \(segment.wireSignalShape.rawValue) (code pattern only)"
        let status = statusLabels(qualityCode: segment.qualityCode, status: segment.status)
        let lines: [(String, CGFloat, CGFloat, UIFont)] = [
            ("STRAP saved ECG waveform", 44, 36, .boldSystemFont(ofSize: 22)),
            ("WHOOP MG passive archive | \(segment.label) | \(segment.captureLabel)", 44, 76, .systemFont(ofSize: 12)),
            (attribution, 44, 97, .systemFont(ofSize: 12)),
            (clock, 44, 118, .systemFont(ofSize: 12)),
            ("Raw band Unix seconds: \(segment.id.seconds) | raw subseconds: \(segment.id.subseconds)", 44, 139, .systemFont(ofSize: 12)),
            ("Subseconds not converted; band clock not independently verified.", 44, 160, .systemFont(ofSize: 11)),
            ("Frame sequence: \(segment.id.sequence) | samples: \(segment.samples.count)", 44, 181, .systemFont(ofSize: 12)),
            (shapeLabel, 44, 202, .systemFont(ofSize: 12)),
            (status[0], 44, 223, .systemFont(ofSize: 11)),
            (status[1], 44, 241, .systemFont(ofSize: 11)),
            (status[2], 44, 259, .systemFont(ofSize: 11)),
            (status[3], 44, 277, .systemFont(ofSize: 11)),
            ("Flags do not establish clinical signal quality. See JSON for decoded flags.", 44, 295, .systemFont(ofSize: 11)),
            ("Waveform units: uncalibrated native codes", 44, 322, .boldSystemFont(ofSize: 13)),
            ("Per-frame vertical scale; no voltage calibration.", 44, 344, .systemFont(ofSize: 11)),
            (upperLabel, 44, 365, .systemFont(ofSize: 10)),
            (lowerLabel, 44, 640, .systemFont(ofSize: 10)),
            (indexLabel, 44, 664, .systemFont(ofSize: 12)),
            ("Sample order only; no time scale or sample frequency inferred.", 44, 686, .systemFont(ofSize: 11)),
            ("One archived frame; no cross-frame or session continuity claimed.", 44, 710, .systemFont(ofSize: 11)),
            ("Not a clinical ECG interpretation. Use JSON for exact archive data.", 44, 734, .boldSystemFont(ofSize: 11))
        ]
        // No truncation or clipped provenance. Every bounded, known-label line
        // must fit on the single page before any PDF is drawn.
        let measured = lines.map { line -> (String, CGPoint, [NSAttributedString.Key: Any], CGSize) in
            let (value, x, y, font) = line
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: UIColor.black
            ]
            return (value, CGPoint(x: x, y: y), attributes,
                    (value as NSString).size(withAttributes: attributes))
        }
        guard measured.enumerated().allSatisfy({ pair in
            let index = pair.offset
            let line = pair.element
            guard line.1.x.isFinite, line.1.y.isFinite, line.3.width.isFinite, line.3.height.isFinite,
                  line.3.width > 0, line.3.height > 0 else { return false }
            let rect = CGRect(origin: line.1, size: line.3).integral
            guard rect.minX >= 44, rect.minY >= 0,
                  rect.maxX <= pageBounds.width - 44,
                  rect.maxY <= pageBounds.height - 24,
                  !rect.intersects(plotBounds) else { return false }
            if index + 1 < measured.count {
                guard rect.maxY <= measured[index + 1].1.y else { return false }
            }
            return true
        }) else {
            throw ExportError.invalidLayout
        }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "STRAP saved ECG waveform",
            kCGPDFContextCreator as String: "STRAP"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageBounds, format: format)
        let data = renderer.pdfData { context in
            context.beginPage()
            let cg = context.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(pageBounds)
            for line in measured {
                (line.0 as NSString).draw(at: line.1, withAttributes: line.2)
            }
            cg.setStrokeColor(UIColor.darkGray.cgColor)
            cg.setLineWidth(0.75)
            cg.stroke(plotBounds)
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setFillColor(UIColor.black.cgColor)
            cg.setLineWidth(1)
            if plot.points.count == 1, let point = plot.points.first {
                cg.fillEllipse(in: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4))
            } else {
                cg.beginPath()
                cg.addLines(between: plot.points)
                cg.strokePath()
            }
        }
        guard data.starts(with: [UInt8](arrayLiteral: 0x25, 0x50, 0x44, 0x46, 0x2D)),
              data.count <= 2 * 1024 * 1024 else {
            throw ExportError.invalidPDF
        }
        return data
    }
}
