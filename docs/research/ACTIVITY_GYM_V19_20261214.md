# V19 development-only naming and repetition adjudication

Research-only candidate; no production BLE, activity persistence, or physiology changes. Preserve V17's explicit rest decisions, accepted names and qualified counts. A class-specific naming fallback is fitted only on development IDs 11–15, with agreement or adjacent-window consensus, a joint work gate, at least three supporting subjects, and no fitting precision regression. IDs 16–20 are previously seen development comparisons, not a new independent cohort. IDs 21–35 remain reserved. An end-of-set autocorrelation estimator on physical acceleration axes can corroborate one of two disagreeing counters; it never invents a third count, and is not a causal live counter. Its robustness to partial repetitions, harmonics, irregular cadence and native sample timing requires validation. No policy is promoted on synthetic results.

Connector JavaScript synthetic assertions: 18/18 passed before commit. Node CI and actual dataset replay are not yet verified. Physical bridge connected but BLE capture permission disabled at inspection. Existing PR conflict not resolved by this isolated research commit.

Reproduce:

- `node --test tests/activity_gym*.test.cjs`
- `node tools/benchmark_activity_gym_v19.cjs DATA_ROOT naming`
- `node tools/benchmark_activity_gym_v19.cjs DATA_ROOT reps`
