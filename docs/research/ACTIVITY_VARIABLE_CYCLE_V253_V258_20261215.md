# Variable repetition cycles, missing raw axes and stitched segmentation (V253–V258)

15 December 2026 • Research only • Baseline: [V252 at 97c4789b](https://github.com/ribhupanwar/whoop-mg-client/blob/97c4789bf40813a5d9fed4e77bc7af3a9549cf78/docs/research/ACTIVITY_REP_FALLBACK_V247_V252_20261215.md).

## Scope
- V253: alternating local excursions from separately projected accelerometer and gyroscope, without a duration/global-period count.
- V254: two smoothing scales and complete/rounded excursion candidates; both sensors must agree within one.
- V255: choose per exercise and selected-estimate availability on training participants only; separate calibration on V252 abstentions. Preserve every V252 count. Report original fixed naming, and new count agreement between the two frozen rankers separately.
- V256: six raw-axis ablations with mask-specific training/calibration and no imputation. Full-signal exercise names are held fixed for diagnosis; the full-signal count is not used in this arm. These are not independent cohorts or BLE packet-dropout tests.
- V257: label-blind one-second motion windows and hard invalid-window boundaries; fixed engineering thresholds, not production classification.
- V258: stitch real annotated development sets by participant with artificial six-second rests, match predicted boundaries one-to-one at IoU >= 0.5, report missed/false segments, boundary error, rest intrusion, and joint naming/count accuracy. This is not a naturally continuous workout dataset.

## Verification
The CLI revalidates the two pinned dataset Git blob hashes, the 58/20/16 set split and the V252 strict development and training-fold baseline metrics. No held-out final cohort, production feature activation, physiology change or physical MG accuracy claim. The motion diagnostic thresholds and four candidate variants are engineering hypotheses; coverage can decrease under masks. The local direct synthetic function checks passed (11), but Node dependency tests and real-data replay are **pending CI** at authoring. Do not interpret a new candidate as an improvement until the aggregate report is available. The existing V252 result remains the reference.

```sh
node --test tests/activity_variable_cycle_v258.test.cjs
node tools/research_activity_variable_cycle_v258.cjs "$RECOFIT_ROOT" rep-fallback-v252.json > variable-cycle-v258.json
```
