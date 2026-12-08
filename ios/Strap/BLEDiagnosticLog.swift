import Foundation

final class BLEDiagnosticLog {
    static let shared = BLEDiagnosticLog()
    private let queue = DispatchQueue(label: "ble.diag", qos: .utility)
    private let maxBytes = 1_000_000
    private let url: URL
    private init() {
        // Fall back to the caches directory if the documents directory is
        // unavailable (e.g. during early startup or in a restricted sandbox).
        // A force unwrap here would crash the app before any UI appears.
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        url = base.appendingPathComponent("ble-diagnostics.log")
    }
    func log(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async {
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: self.url.path) {
                    if let handle = try? FileHandle(forWritingTo: self.url) {
                        handle.seekToEndOfFile()
                        handle.write(data)
                        handle.closeFile()
                    }
                } else {
                    try? data.write(to: self.url)
                }
                self.trimIfNeeded()
            }
        }
    }
    private func trimIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber, size.intValue > maxBytes else { return }
        if let data = try? Data(contentsOf: url) {
            let tail = data.suffix(maxBytes / 2)
            try? tail.write(to: url)
        }
    }
    func exportURL() -> URL { url }
    func redact(_ value: String) -> String {
        value.count <= 4 ? "****" : String(value.prefix(2)) + "..." + String(value.suffix(2))
    }
}
