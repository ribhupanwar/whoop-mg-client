# R18 optical log-code producer — static comparison, 2026-12-13

Reference: Maverick 50.41.1.0 expanded SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All addresses below are firmware file offsets in the pinned base-zero
analysis, not proven runtime addresses. This does not establish
manufacturer authenticity, record firmware provenance or calibration.

## Producer trace

- 0x696ac: six groups, two slots, 25 input samples per slot. The mean
  helper at 0x5f3ec sums and divides by count. The producer multiplies
  the mean by an internal factor, and stores it at table offsets
  0x58/0x5c. The helper at 0x5f470 computes mean squared residuals after
  subtracting a linear trend inferred from two segment means. A
  ten-entry ring averages these results and applies the squared factor
  before storing at 0x60/0x64.
- 0x697d0 calculates a coefficient-dependent quadratic model from a
  selected group and mean input. 0x69830 returns the square root of
  the ratio of the stored residual value to the model value;
  0xacec0 contains the hardware sqrt instruction.
- 0x5f9d0 applies 20 * log10(abs(x) + epsilon). Literal at 0x5f9ec is
  float32 1.000000013351432e-10. The logarithm implementation at 0xac574
  uses inverse-ln(10) and split log10(2) constants: 0.4342944920063019,
  0.3010292053222656 and 7.903415166765626e-7.
- 0x5a0da..0x5a112 invokes that calculation for slot selectors 0 and
  1 and passes the outputs to the signed quantizer (exponent zero).
  The writer copies them to inner 101 and 100 respectively.
  0x5fb88..0x5fbce clamps then converts toward zero. The upper bound
  literal at 0x5fbd0 is +127; the exact low bound literal remains
  unresolved. Explicit paired 0x80 stores at 0x5a3c8..0x5a3ce are
  independent of the normal calculation.
- The paired mean lookups at 0x5a11e/0x5a12c multiply by 0.03125
  (literal at 0x5a37c), then unsigned quantizer exponent 8 multiplies
  by 256. Inner 99 and 98 thus carry the already integrated x8
  quantized slot 0 and slot 1 means. Endpoints are censored.

## Implementation and limitations

Expose conservative signed log-code bounds in the existing R18 native
writer diagnostics and per-offset counts in the existing Python archive
census. Raw 0x80, -127 and +127 have no inverse interval; interior codes
-126...126 retain mathematically correct signed truncation intervals.
This is comparison to the pinned code domain, not an inverse estimate
of physical SNR, optical magnitude, saturation, wavelength or SpO2.
No raw data, decoder acceptance, sample freshness, scoring algorithms,
production gates or firmware installation behavior changes.

Standalone helper tests: 2 Swift XCTest, 2 Python unittest; archive
consumer tests: 2 Python unittest. All passed locally with all 256
signed codes covered. Exact locally tested helper and Python consumer
blob hashes verified before publication. Full native integration,
retained capture replay and physical calibration remain pending.
Stacked on #631 to avoid resetting its queued CI.
