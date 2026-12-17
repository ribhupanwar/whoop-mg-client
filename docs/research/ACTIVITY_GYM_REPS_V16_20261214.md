# V16 causal relative repetition counter: calibration screen

Implementation: e32aee2929c8790ca9a9532b19a1ac3fe0b1e3fa. Exact checked-in V16 source blob 984be8ee1bbae23065f1897360f44aaabbc5e557 and V15 baseline blob d8f19471056adc8d62a5b95b7d3026278b0d50b3 independently verified before all three replays. 13 synthetic assertions executed against the implementation in connector JavaScript runtime (assertion harness equivalent for these checks; Node runner not independently executed).

The new counter uses causal rolling local excursion thresholds, an exercise-specific train-only axis/polarity/amplitude floor, completed return cycles, discontinuity resets, and count disagreement/cadence dispersion abstention. Cadence durations are sample-order block units, not validated physical acquisition seconds. Qualification is a provisional post-set research output, not a native live counter. No averaging of disagreeing counts.

## Pinned uLift calibration replay

Six training participants (3,4,5,8,9,10) and two calibration participants (2,7), one annotated segment per target exercise per participant. No holdout IDs 1/6, development IDs 11–20, or final IDs 21–35 read during this replay. Each source CSV and annotation Git blob SHA-1 independently recomputed against the existing manifest. 48 verified blobs, 24 segments, 54,426 samples. No raw or demographic data retained in this commit.

| Exercise | Samples | True calibration counts | V15 fixed | V16 relative | Qualified V16 | Fixed MAE | Relative MAE | Coverage | Screen |
|---|---:|---|---|---|---|---:|---:|---:|---|
| Squat | 19,245 | 11,10 | 10,1 | 10,11 | 10, abstain | 5.0 | 1.0 | 50% | fail |
| Push press | 17,244 | 10,10 | 9,10 | 9,8 | 9, abstain | 0.5 | 1.5 | 50% | fail |
| Military press | 17,937 | 10,10 | 10,10 | 9,10 | 9,10 | 0.0 | 0.5 | 100% | fail |

Combined calibration raw MAE: fixed 11/6=1.8333, relative 6/6=1.0. Provisional qualified coverage 4/6; qualified-only MAE 3/4=0.75 (not comparable to full-coverage MAE). Qualification accepted four sets within one rep and abstained on two. None of the three exercise-specific screens passes (full coverage, all accepted within one and relative MAE no worse than fixed). Do not interpret this as generalized accuracy or select a production policy based on two calibration sets per exercise. Train-only search: 288 fixed candidates and 96 relative candidates per exercise; fixed/relative training absolute errors squat 4/5, push press 5/2, military press 1/2. The squat relative candidate improves calibration counts, but disagreement prevents promotion. The previously reported V15 holdout is not the cohort in this table.

Run:
- node tools/benchmark_activity_gym_reps_v16.cjs --self-test
- node tools/benchmark_activity_gym_reps_v16.cjs DATA_ROOT

Next gates: larger development-only exercise-specific replication; resolve false-set/naming regressions separately; freeze candidates before untouched final cohort; native MG V21 shadow validation with acquisition timestamps and continuity; full native CI. V16 modifies no production BLE, sleep, recovery, strain, HRV, workout thresholds or native code. Keep draft; do not merge solely on synthetic tests. 
