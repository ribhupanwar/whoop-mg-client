import Foundation

// Build with the app's CaptureWriter, CaptureRecord, Gen5Frame and BandChecksums
// sources. Define LEGACY_WRITER to benchmark the original CaptureWriter.swift.
@main
enum BenchmarkCaptureWriter {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4, let total = Int(args[2]), (1...Int(UInt32.max) - 1_700_000_000).contains(total) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let directory = URL(fileURLWithPath: args[1], isDirectory: true)
        let compact = args[3] == "compact"
        #if LEGACY_WRITER
        precondition(!compact)
        let writer = CaptureWriter(directory: directory)
        #else
        let writer = CaptureWriter(directory: directory, format: compact ? .compact : .jsonl)
        #endif
        let run = Run(writer: try unwrap(writer), total: total, compact: compact)
        run.next()
        dispatchMain()
    }

    static func unwrap(_ writer: CaptureWriter?) throws -> CaptureWriter {
        guard let writer else { throw CocoaError(.fileWriteUnknown) }
        return writer
    }

    final class Run {
        private let writer: CaptureWriter
        private let total: Int
        private let compact: Bool
        private let start = ProcessInfo.processInfo.systemUptime
        private let channel = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        private var sent = 0
        private var latencies: [Double] = []

        init(writer: CaptureWriter, total: Int, compact: Bool) {
            self.writer = writer
            self.total = total
            self.compact = compact
        }

        func next() {
            guard sent < total else {
                let seconds = ProcessInfo.processInfo.systemUptime - start
                let times = latencies.sorted()
                let attributes = try? FileManager.default.attributesOfItem(atPath: writer.url.path)
                var result: [String: Any] = [
                    "file": writer.url.path, "records": total, "capture_bytes": attributes?[.size] as? Int ?? 0,
                    "seconds": seconds, "records_per_second": Double(total) / seconds,
                    "fsync_p50_ms": times[times.count / 2], "fsync_p95_ms": times[min(times.count - 1, times.count * 95 / 100)]
                ]
                #if !LEGACY_WRITER
                result["peak_queued_bytes"] = writer.pressure.peakBytes
                #endif
                if let data = try? JSONSerialization.data(withJSONObject: result) {
                    print(String(decoding: data, as: UTF8.self))
                }
                exit(0)
            }

            let end = min(total, sent + 60)
            for record in sent..<end {
                var body = [UInt8](repeating: 0, count: 112)
                body[0] = 0x2f
                body[1] = 18
                body[2] = 128
                let value = UInt32(1_700_000_000 + record)
                for offset in 0..<4 {
                    let byte = UInt8(truncatingIfNeeded: value >> (offset * 8))
                    body[3 + offset] = byte
                    body[7 + offset] = byte
                }
                body[14] = 65
                let time = writer.chunk(Data(Gen5Frame.build(body)), uuid: channel)
                if !compact { writer.frame(body, uuid: channel, notificationTime: time) }
            }
            sent = end
            let fence = ProcessInfo.processInfo.systemUptime
            writer.flushToDisk { [self] saved in
                guard saved else { exit(1) }
                latencies.append((ProcessInfo.processInfo.systemUptime - fence) * 1000)
                next()
            }
        }
    }
}
