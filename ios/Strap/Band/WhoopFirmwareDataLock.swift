import Foundation

/// WHOOP 5.0 / MG firmware 50.43.x can connect, answer commands and accept a
/// history request while sending no records, until a WHOOP-signed membership
/// certificate is on the band. Community evidence: OpenStrap/edge#673 and
/// ryanbr/noop#2890. The certificate is bound to the band and cannot be issued,
/// renewed or forged by STRAP, so this type only changes how the stall is
/// explained. It never changes what is requested from the band.
enum WhoopFirmwareDataLock {
    /// Reason passed to recovery when SEND_HISTORICAL_DATA succeeded and no
    /// data-characteristic bytes followed.
    static let silentOffloadReason = "firmware accepted request but no history records arrived"

    /// True for the firmware line reported to withhold data. The trailing dot
    /// keeps a hypothetical "50.430" from matching.
    static func isLockedFirmware(_ revision: String?) -> Bool {
        guard let revision else { return false }
        return revision.hasPrefix("50.43.")
    }

    static let silentOffloadMessage =
        "The band's firmware is probably holding back its data. It accepted the history request but sent no records. Saved history is safe. Charging or re-pairing will not change this; it clears once the band sends records again."

    /// The user-facing history error for a stalled pass. Locked firmware with a
    /// silent offload gets the firmware explanation; everything else keeps the
    /// generic message.
    static func historyStallMessage(firmware: String?, reason: String, generic: String) -> String {
        guard isLockedFirmware(firmware), reason.hasPrefix(silentOffloadReason) else {
            return generic
        }
        return silentOffloadMessage
    }
}
