import Foundation

/// Diagnostic-only summary of the GET_DATA_RANGE cursor state.
///
/// Used by the history startup and recovery logs so that a silent offload
/// (SEND_HISTORICAL_DATA accepted, zero data frames) can be classified from
/// the device log alone: whether the read cursor sits at the write cursor,
/// how far the trim cursor lags, and whether the band reported a current
/// read time. This type never changes what is requested from the band.
enum HistoryCursorDiagnostics {
    static func describe(_ range: DataRangeResponse?) -> String {
        guard let range else { return "range=none" }
        let readEqualsWrite = range.readPage == range.writePage
        let currentRead = range.currentReadUnix.map(String.init) ?? "nil"
        return "readPage=\(range.readPage) writePage=\(range.writePage) "
            + "trimPage=\(range.trimPage) pagesBehind=\(range.pagesBehind) "
            + "readEqualsWrite=\(readEqualsWrite) currentReadUnix=\(currentRead)"
    }

    /// Frames that reached the data characteristic during one drain attempt.
    /// Zero bytes after an accepted SEND_HISTORICAL_DATA is the silent-offload
    /// signature that must not be reported as an empty archive.
    static func offloadOutcome(acceptedRequest: Bool, dataBytes: Int) -> String {
        if dataBytes > 0 { return "delivered" }
        return acceptedRequest ? "silent_no_data" : "not_requested"
    }
}
