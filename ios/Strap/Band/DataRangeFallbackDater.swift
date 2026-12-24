import Foundation

/// Clean-room implementation of Data Range span fallback dating.
///
/// Reverse engineered from Sixteen 2.0.11:
///   "Strap RTC INVALID after %d retries — enabling Data Range fallback dating:
///    records will be dated from the strap's banked span instead of being dropped. Raw: %s"
///   "DATING records from the Data Range span"
///
/// When a wearable strap loses RTC sync (battery depletion, cold boot before NTP),
/// records may be banked with relative or zero unix timestamps. When the host
/// client cannot synchronize the RTC after 3 retries, fallback dating enables
/// interpolating timestamps across the verified Data Range span rather than
/// permanently dropping vital telemetry.
public final class DataRangeFallbackDater {
    public static let defaultMaxRetries: Int = 3
    public static let maxPlausibleSpanSeconds: Int = 30 * 86400  // 30 days

    public let maxRetries: Int
    public private(set) var rtcSyncFailures: Int = 0
    public private(set) var isFallbackDatingEnabled: Bool = false
    public private(set) var activeDataRange: DataRangeResponse?
    public private(set) var recordsDatedCount: Int = 0

    public init(maxRetries: Int = defaultMaxRetries) {
        self.maxRetries = maxRetries
    }

    /// Records an RTC synchronization failure. Returns whether fallback dating was engaged.
    @discardableResult
    public func noteRtcFailure() -> Bool {
        rtcSyncFailures += 1
        if rtcSyncFailures >= maxRetries && isDataRangeValid(activeDataRange) {
            isFallbackDatingEnabled = true
        }
        return isFallbackDatingEnabled
    }

    /// Records successful RTC synchronization. Resets failures and disables fallback dating.
    public func noteRtcSynchronized() {
        rtcSyncFailures = 0
        isFallbackDatingEnabled = false
    }

    /// Updates the active verified data range response.
    public func setDataRange(_ dataRange: DataRangeResponse?) {
        activeDataRange = dataRange
        if rtcSyncFailures >= maxRetries && isDataRangeValid(dataRange) {
            isFallbackDatingEnabled = true
        } else if !isDataRangeValid(dataRange) {
            isFallbackDatingEnabled = false
        }
    }

    private func isDataRangeValid(_ dataRange: DataRangeResponse?) -> Bool {
        guard let dataRange,
              dataRange.hasValidRingGeometry,
              dataRange.hasBacklog,
              let oldest = dataRange.oldestUnix,
              let newest = dataRange.newestUnix,
              oldest >= DataRangeResponse.minPlausibleUnix,
              newest <= DataRangeResponse.maxPlausibleUnix,
              newest >= oldest else {
            return false
        }
        let span = newest - oldest
        return span <= Self.maxPlausibleSpanSeconds
    }

    /// Dates a record. If sampleUnix is plausible (>= 600M), returns sampleUnix verbatim.
    ///
    /// If sampleUnix is unanchored (<= 0), and fallback dating is enabled with a valid
    /// range span, interpolates timestamp across the range. Otherwise returns nil.
    public func dateRecord(
        sampleUnix: Int,
        recordIndex: Int,
        firstIndexInBatch: Int = 0,
        totalRecordsInBatch: Int = 1
    ) -> Int? {
        if sampleUnix >= DataRangeResponse.minPlausibleUnix {
            return sampleUnix
        }

        guard isFallbackDatingEnabled, isDataRangeValid(activeDataRange),
              let oldest = activeDataRange?.oldestUnix,
              let newest = activeDataRange?.newestUnix else {
            return nil
        }

        let span = newest - oldest
        let ratio: Double
        if totalRecordsInBatch <= 1 {
            ratio = 1.0
        } else {
            let offset = max(0, recordIndex - firstIndexInBatch)
            ratio = min(1.0, max(0.0, Double(offset) / Double(totalRecordsInBatch - 1)))
        }

        let interpolated = oldest + Int((ratio * Double(span)).rounded())
        let clamped = max(oldest, min(newest, interpolated))
        recordsDatedCount += 1
        return clamped
    }
}
