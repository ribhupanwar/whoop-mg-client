# Activity Intelligence V37–V40 — variable tempo and hybrid cycle evidence

Research only, PR #640. V1–V36 source artifacts retained. No native/production caller, BLE, sleep, recovery, strain, HRV, calories, set boundaries or repetition-counter thresholds modified.

## Implementation

- V37: hysteretic directional-axis crossings, observed variable cycle duration (5–100 mean-10 uLift positions, adjacent duration ratio 0.5–2), bounded contiguous runs and phase-normalized shape consistency. 147 finite features. Cycles are evidence for naming, not validated repetition counts.
- V38: cross-cycle shape coherence and meaningful within-cycle energy on physical axes. Require two supporting directional axes when multiple axes are active; single-axis evidence requires a stronger anchor and more complete coverage. Magnitude is a feature, not an independent vote. Reject gaps, malformed data, insufficient evidence. Harmonic ambiguity remains possible.
- V39: use a fixed 293-dimensional masked concatenation of V33 fixed-period (144) and V37 variable-tempo (147) evidence, with two availability indicators. Never replace accepted V24/V31 names. Reproduce frozen V31 and require V33 rejected gate to remain empty before fitting. Same V29 per-label minimum of three distinct training participants, three correct calibration rescues across at least two participants, zero extra wrong names; unmatched sets remain negatives.
- V40: development-only integrated runner derived from V36 with explicit no-final mode, source revision/input hashes, prior-name/count and set/rest invariants. Reuses V24 existing countSet only after accepted name. In addition to existing development qualification, require at least one newly qualified linked repetition annotation. No model lock or promotion.

## Verified training census

Executed exact V33 and V37 descriptor and pinned uLift parser source in isolated JS; verified three source Git blob hashes and six original training input Git blob hashes. No calibration or final subjects included in this census. 767,058 samples, 3,065 windows, 18 target oracle training sets.

| Exercise | V33 | V37 | Hybrid availability (union) |
|---|---:|---:|---:|
| Squat | 3/6 | 3/6 | 4/6 |
| Push press | 1/6 | 3/6 | 3/6 |
| Military press | 3/6 | 2/6 | 3/6 |
| Total | 7/18 | 8/18 | 10/18 |

Per-subject qualified sets (IDs are fixed research participant indexes, not personal identifiers):

| ID | V33 labels | V37 labels |
|---|---|---|
| 3 | 7 | 0,7 |
| 4 | 10 | 10 |
| 5 | 0 | 0 |
| 8 | 0,10 | 0,7 |
| 9 | 0,10 | 7,10 |
| 10 | none | none |

V37-only has lower military-press support. Hybrid preserves all V33-supported sets and adds three, so all three target classes meet the minimum distinct participant support. This is descriptor availability, not name classification or true-repetition accuracy. All ten V37 rejected target sets failed coherent-coverage qualification.

## Test evidence and outstanding validation

10 synthetic alignment assertions executed in isolated JS (7 aligned cycles, 85.29% coverage, 2 supporting axes, 147 finite features), plus hybrid missingness/shape assertions executed against the updated module with unused dependency imports stubbed. Actual Node CI and end-to-end module tests pending. No new calibration accuracy result: attempted full 15-recording replay hit connector maximum tool calls before completion. The V40 development replay, linked rep accuracy, independent final cohort and physical paired MG validation remain pending. Container network DNS to GitHub was unavailable, so full native Node run could not be reproduced there. Keep draft and all production gates unchanged.

Commits: af963f7b221cf89646ee8d62556ca05f6f6962bd, 4274a2a28aff27ab2b8ef3230df4d2c4899724b8, 7f14f80c304dace0eb9a84f2044501622806aca3, fb8c0a601ae05cc1efc7ef5bdc7db8c78e72b861, 1cc33e6cc0f5fcfb0777095bc1928e41aeb8bf56.

## Reproduction

On clean checkout, pinned uLift inputs only:

```sh
node --test tests/activity_gym_variable_cycle_v37.test.cjs
node tools/benchmark_activity_gym_variable_cycle_v40.cjs DATA_ROOT --develop
```

Next: complete expanded calibration and development with linked repetition annotations. If no hybrid gate qualifies, retain V31 and inspect training-only rejection reasons, harmonic consistency, cross-axis phase robustness and incomplete edge cycles. Do not read final IDs 21–35 until a separate predeclared model-lock protocol qualifies. No production activation or claim of MG accuracy.
