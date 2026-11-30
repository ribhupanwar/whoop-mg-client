# WHOOP 5.0 wearable5.0 paired SpO2/respiration benchmark

Research-only, isolated from production sleep, HRV, RHR, recovery and oxygen tiles.

Reference: LeonardSEO/wearable5.0 (MIT), README, FINDINGS sections 13, 15 and 18; reported one-wearer comparison across 12 nights: SpO2 byte 82 mean absolute difference 0.53 percentage points; RR-derived respiration mean absolute difference 0.16 breaths/min. These are external research results, **not** STRAP measurements, and WHOOP's API is not clinical ground truth.

## Existing STRAP support
- `V18Decoder` already parses inner[74] (full R18 byte 82) as an **uncalibrated candidate**.
- `OxygenWindowEvidence` already computes candidate medians from qualifying bursts, minimum 5 valid seconds.
- `Respiration.estimate` already includes RR coverage and spectral/time-domain consensus gates.
- No need to copy the reference decoder or change protected production algorithms.

## Run against paired local data

Prepare a CSV outside the repository (one row per **same physiological night**):

```csv
night,strap_spo2_candidate,whoop_spo2,spo2_windows,strap_resp_rpm,whoop_resp_rpm,rr_coverage
2026-11-25,96,97,4,16.8,17.0,0.90
```

Values in the example are synthetic. `spo2_windows` is the number of accepted, nonoverlapping overnight windows from the existing STRAP candidate diagnostics, not raw seconds; `rr_coverage` is a fraction in [0,1] from STRAP's RR evidence. Never substitute invented values. Use exact matched nights, units, firmware metadata and original capture provenance.

```bash
python3 tools/benchmark_wearable5_paired.py /private/path/to/paired.csv
python3 -m unittest discover -s tests -p test_wearable5_paired_benchmark.py
```

Output includes eligible counts, MAE, signed bias, Pearson correlation and exclusion reasons. Fewer than 12 eligible paired nights is exploratory. At least three accepted oxygen windows and >=80% RR coverage are **research selection gates**, not validated physiological thresholds. These choices must be sensitivity-tested before clinical or production use. A small MAE does not establish true sensor calibration or reproduce WHOOP's proprietary scoring.

## Next steps

1. Export real STRAP window candidates and RR coverage with timestamps, firmware and confidence; independently match official WHOOP night summaries.
2. Run paired benchmark and sensitivity analysis over thresholds, missingness and firmware strata.
3. Compare reference code's window construction and respiration algorithm with STRAP's existing implementation without replacing protected production metrics.
4. Require multiple devices, held-out nights, and an independent pulse oximeter/respiration reference before asserting calibrated accuracy.
5. Never enable historical trim-pointer rollback/re-read commands in production based solely on a one-strap report.
