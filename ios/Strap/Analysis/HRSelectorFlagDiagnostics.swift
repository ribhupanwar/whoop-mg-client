import Foundation

/// Non-gating diagnostic decoder for R18 `inner[24]` bit 7 (direct-seed HR fallback).
///
/// Instruction-exact in authorized Maverick `50.41.1.0` firmware (`0x0abbf0` / `f:0x62bf0`,
/// writer `0x0acb3e..0x0acb5a`, tracker `0x0b9b28`):
/// - `inner[24]` bit 7 (`0x80`) fires when the 4-branch HR estimator selector enters
///   `state == 3` (primary locked FFT bin == 0, secondary bin `0x0ab9fc` == 0,
///   3-channel consensus motion-harmonic bin `[r5+0x1c9c]` == 0, seed float HR > 0).
/// - Binary equivalence with `50.44.1.0` is NOT assumed.
/// - Diagnostic-only: never gates or modifies HR, HRV, RR, Sleep, Recovery, or Stress.
struct HRSelectorFlagDiagnostics: Equatable {
    static let bit7DirectSeedHRFallback: UInt8 = 0x80
    static let bit6ReferenceCardiacFlag: UInt8 = 0x40

    let byte24Raw: UInt8
    let directSeedHRFallback: Bool
    let referenceCardiacBit6: Bool

    static func decode(byte24Raw: UInt8?) -> HRSelectorFlagDiagnostics? {
        guard let raw = byte24Raw else { return nil }
        return HRSelectorFlagDiagnostics(
            byte24Raw: raw,
            directSeedHRFallback: (raw & bit7DirectSeedHRFallback) != 0,
            referenceCardiacBit6: (raw & bit6ReferenceCardiacFlag) != 0
        )
    }

    static func decode(auxiliary12: Data?) -> HRSelectorFlagDiagnostics? {
        guard let data = auxiliary12, data.count == 12 else { return nil }
        return decode(byte24Raw: data[data.startIndex])
    }
}
