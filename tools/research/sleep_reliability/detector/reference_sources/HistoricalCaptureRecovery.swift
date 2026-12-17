import Foundation

/// Rebuild the usable archive from raw JSONL already saved before trim ACKs.
/// No missing samples or beats are synthesized. Replays choose one whole record.
enum HistoricalCaptureRecovery {
    static func merged(_ samples: [V18Sample]) -> [Int: V18Sample] {
        var result: [Int: V18Sample] = [:]
        for sample in samples {
            if let old = result[sample.unix],
               !HistoricalRecordSelection.prefers(sample, over: old) { continue }
            result[sample.unix] = sample
        }
        return result
    }

}
