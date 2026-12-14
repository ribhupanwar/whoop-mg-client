# V19 development-only naming and repetition adjudication

Research-only candidate; no production BLE, activity persistence, or physiology changes. Preserve V17's explicit rest decisions, accepted names and qualified counts. A class-specific naming fallback is fitted only on development IDs 11–15, with agreement or adjacent-window consensus, a joint work gate, at least three supporting subjects, and no fitting precision regression. IDs 16–20 are previously seen development comparisons, not a new independent cohort. IDs 21–35 remain reserved. An end-of-set autocorrelation estimator on physical acceleration axes can corroborate one of two disagreeing counters; it never invents a third count, and is not a causal live counter. Its robustness to partial repetitions, harmonics, irregular cadence and native sample timing requires validation. No policy is promoted on synthetic results.

Connector JavaScript synthetic assertions: 18/18 passed before commit. Node CI and whole-session naming replay are not yet verified. Physical bridge connected but BLE capture permission disabled at inspection. Existing PR conflict not resolved by this isolated research commit.

Reproduce:

- `node --test tests/activity_gym*.test.cjs`
- `node tools/benchmark_activity_gym_v19.cjs DATA_ROOT naming`
- `node tools/benchmark_activity_gym_v19.cjs DATA_ROOT reps`

## Actual development repetition replay

Exact implementation commit: `d442d9c6b33e1bb36f84a9c0bfe16b7c888192ad`. Five source blobs independently hash-verified in each of five separate connector JavaScript batches. All 60 pinned CSV/annotation blob hashes verified (30 distinct annotated segments, 10 development participants, 61,014 raw samples); no errors. No thresholds changed after evaluation. Final subjects 21–35 untouched.

| Exercise | V17 qualified | V19 qualified | V19 exact | V19 within one | V19 absolute error |
|---|---:|---:|---:|---:|---:|
| Squat | 2/10 | 5/10 | 5 | 5 | 0 |
| Push press | 3/10 | 3/10 | 1 | 3 | 2 |
| Military press | 8/10 | 8/10 | 6 | 8 | 2 |
| Total | 13/30 | 16/30 | 12 | 16 | 4 |

Coverage 43.33% to 53.33%; qualified-only MAE 4/13 to 4/16, with 9 to 12 exact counts. Three rescued squat sets (development IDs 13, 14, 16) each had annotation 10 and candidate 10, via relative-counter corroboration. The other fourteen sets remain abstentions. Neither push press nor military press coverage improved. Conditional error excludes abstentions and does not establish all-set accuracy. This is a previously observed development cohort with oracle labels and boundaries, not independent held-out or end-to-end validation. The new naming policy is implemented with synthetic tests, but actual naming replay has not executed. Do not promote this proposal to production.
