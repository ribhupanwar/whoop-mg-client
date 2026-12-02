# R17 Decoder Parity and HRV-Window Benchmark (Research-Only)

Issue #417 follow-up. No production HRV/RHR/Recovery/sleep changes.

## Status
- Existing R17 decoder: `whoop/research_r17_ecg.py` (verified offsets, synthetic tests pass: 16/16).
- Upstream NOOP v12+ Labrador decoder: NOT present in workspace; pinned upstream commit unavailable locally.
- Real paired WHOOP nights: NOT available in workspace.

## Benchmark plan (blocked on data)
Metrics to compute once paired captures exist:
1. all-night RMSSD
2. last-SWS 5-min RMSSD
3. SWS/late-night weighted RMSSD
4. final clean 5-min SWS RMSSD
5. existing STRAP output

Report MAE, bias, coverage, sample size, held-out performance. No fabrication.

## Hardware blockers
- Need two separate bands, captures, firmware versions, wrist side, official WHOOP exports.
- R17 variability_raw unit unresolved (see module docstring).
- heartKeyHRV byte offset unverified.

## Next steps
- Obtain upstream NOOP commit and diff field layouts.
- Collect paired captures and rerun benchmark script (to be added when data exists).
