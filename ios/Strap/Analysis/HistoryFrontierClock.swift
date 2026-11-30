import Foundation

/// Round 2 (Sixteen audit P1) integration seam between the pure `ClockDrift`
/// gate and the BLE history frontier / stuck-strap path.
///
/// A band that reports a future-dated clock (GET_DATA_RANGE `newestUnix` ahead
/// of the phone's now) must have that range ignored rather than trusted. If the
/// raw strap newest were forwarded to `StuckStrapDetector`, `strapNewest - frontier`
/// would always exceed the behind-gap and the detector would report a false
/// "stuck strap" once the frontier pauses, driving repeated historical-drain
/// re-initiation (BandLink "band reported records but offload was stuck").
///
/// This type is pure and value-typed so the production call site and tests share
/// one decision. It does not mutate stored samples or frozen algorithms.
enum HistoryFrontierClock {
    /// The strap-reported newest record to trust, or nil when the band clock is
    /// implausible or future-dated and its range must be ignored. Callers should
    /// fall back to their own durable frontier when this is nil.
    static func acceptedStrapNewest(reported: Int?, reference: TimeInterval) -> Int? {
        guard let reported else { return nil }
        return isAcceptable(strapClock: Double(reported), reference: reference) ? reported : nil
    }

    /// Forward a strap newest to the stuck detector only when the clock is
    /// acceptable; otherwise report "not stuck" for this pass so a future-dated
    /// band cannot manufacture a stuck state. Returns the (possibly gated) value
    /// the caller should persist as the observed strap newest.
    static func gatedStrapNewest(reported: Int?, reference: TimeInterval) -> Int? {
        acceptedStrapNewest(reported: reported, reference: reference)
    }

    private static func isAcceptable(strapClock: Double, reference: TimeInterval) -> Bool {
        ClockDrift.isAcceptable(strapClock: strapClock, reference: reference)
    }
}