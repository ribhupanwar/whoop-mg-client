import Foundation
import Vision
import ImageIO
import UniformTypeIdentifiers
import CoreTransferable
import SwiftUI
import UIKit
import AVFoundation

struct FoodScanResult: Sendable {
    let label: FoodLabelResult
    let lines: [String]
    let barcodes: [String]
    let possibleImageNames: [String]
}

enum FoodScanError: Error, LocalizedError {
    case unsuitablePhoto, denied
    var errorDescription: String? {
        switch self {
        case .unsuitablePhoto: return "This image could not be scanned safely. Try a closer, smaller photo or manual entry."
        case .denied: return "Camera access is unavailable. Use an existing photo or manual entry."
        }
    }
}

/// Apple Vision only. Pixels and recognized text are kept in memory for this
/// scan, never written by STRAP or sent to barcode/coach services.
enum FoodPhotoScanner {
    private static let sizeLimit = 2048
    private static let maximumEncodedBytes = 32 * 1024 * 1024

    static func analyzeFile(_ url: URL) throws -> FoodScanResult {
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let bytes, bytes > 0, bytes <= maximumEncodedBytes,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw FoodScanError.unsuitablePhoto
        }
        return try analyze(source)
    }

    static func analyzeData(_ data: Data) throws -> FoodScanResult {
        guard data.count <= maximumEncodedBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw FoodScanError.unsuitablePhoto
        }
        return try analyze(source)
    }

    private static func analyze(_ source: CGImageSource) throws -> FoodScanResult {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Double,
              let height = props[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0, width * height <= 100_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: sizeLimit,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw FoodScanError.unsuitablePhoto }
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = false // do not rewrite printed numeric units.
        let barcode = VNDetectBarcodesRequest()
        // UPC-A commonly appears as leading-zero EAN-13. Never mistake UPC-E
        // for EAN-8; users may type the expanded UPC-A instead.
        barcode.symbologies = [.ean8, .ean13, .itf14]
        try handler.perform([text, barcode])
        let observations = text.results ?? []
        let recognized = observations.sorted {
            $0.boundingBox.midY == $1.boundingBox.midY
                ? $0.boundingBox.minX < $1.boundingBox.minX
                : $0.boundingBox.midY > $1.boundingBox.midY
        }.prefix(FoodLabelParser.maximumLines).compactMap { $0.topCandidates(1).first?.string }
        // Record clipping before bounding the preview. A discarded observation
        // or line suffix may identify a different nutrition basis.
        let labelInput = FoodLabelParser.boundedInput(recognized,
            sourceWasTruncated: observations.count > FoodLabelParser.maximumLines)
        // A label with separately detected cells may be ambiguous; retain its
        // ephemeral text for review rather than assigning values by proximity.
        let codes = Array(Set((barcode.results ?? []).compactMap {
            $0.payloadStringValue.flatMap(FoodBarcode.valid)
        })).sorted()
        let parsed = FoodLabelParser.parse(labelInput)
        var suggestions: [String] = []
        if parsed.nutrients.values.isEmpty, codes.isEmpty {
            // General-purpose image labels, not a calibrated food or portion
            // estimator. Failure does not prevent manual diary entry.
            let classify = VNClassifyImageRequest()
            if (try? handler.perform([classify])) != nil {
                suggestions = Array((classify.results ?? []).prefix(3).map {
                    String($0.identifier.replacingOccurrences(of: "_", with: " ").prefix(80))
                })
            }
        }
        return FoodScanResult(label: parsed, lines: labelInput.lines, barcodes: Array(codes.prefix(10)),
                              possibleImageNames: suggestions)
    }

    /// Normalize camera orientation while capping the decoded output size.
    @MainActor static func cameraData(_ image: UIImage) -> Data? {
        let width = image.size.width, height = image.size.height
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let scale = min(1, CGFloat(sizeLimit) / max(width, height))
        let target = CGSize(width: max(1, width * scale), height: max(1, height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: 0.9) { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

/// Import a temporary Photos picker file and analyze within its lifetime,
/// without loading the whole original image into STRAP's prompt or diary.
struct ImportedFoodPhoto: Transferable, Sendable {
    let result: FoodScanResult
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            Self(result: try FoodPhotoScanner.analyzeFile(received.file))
        }
    }
}

struct FoodCameraPicker: UIViewControllerRepresentable {
    let onCapture: (Data?) -> Void
    @Environment(\.dismiss) private var dismiss
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    @MainActor final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        var parent: FoodCameraPicker
        init(_ parent: FoodCameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController,
                     didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let data = (info[.originalImage] as? UIImage).flatMap { FoodPhotoScanner.cameraData($0) }
            parent.dismiss()
            parent.onCapture(data)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// Prevent third-party redirections; read the explicitly requested OFF host only.
private final class FoodNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// No background lookup, automatic query on scan, account, persistent cookies,
/// arbitrary URL or image upload. UI invokes this only after per-lookup consent.
actor FoodBarcodeService {
    static let shared = FoodBarcodeService()
    private var inFlight = false
    private var lastRequest: ContinuousClock.Instant?

    func lookup(barcode: String) async throws -> FoodBarcodeProduct {
        let url = try FoodBarcodeLookup.url(barcode: barcode)
        guard !inFlight else { throw FoodLookupError.rateLimited }
        let now = ContinuousClock.now
        if let lastRequest, lastRequest.duration(to: now) < .seconds(5) { throw FoodLookupError.rateLimited }
        lastRequest = now
        inFlight = true
        defer { inFlight = false }

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 18
        let session = URLSession(configuration: config, delegate: FoodNoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("STRAP/0.1 (https://github.com/ribhupanwar/whoop-mg-client)", forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.url?.scheme == "https", http.url?.host == "world.openfoodfacts.org" else {
                throw FoodLookupError.invalidResponse
            }
            if http.statusCode == 404 { throw FoodLookupError.notFound }
            if http.statusCode == 429 || http.statusCode == 503 { throw FoodLookupError.rateLimited }
            guard http.statusCode == 200 else { throw FoodLookupError.unavailable }
            guard http.expectedContentLength <= Int64(FoodBarcodeLookup.maxResponseBytes) else {
                throw FoodLookupError.invalidResponse
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= FoodBarcodeLookup.maxResponseBytes else { throw FoodLookupError.invalidResponse }
                if data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            }
            try Task.checkCancellation()
            return try FoodBarcodeLookup.decode(data, requestedBarcode: barcode)
        } catch is CancellationError { throw CancellationError() }
        catch let error as FoodLookupError { throw error }
        catch { throw FoodLookupError.unavailable }
    }
}
