# Standalone counting, vector trajectory and continuous segmentation (V259–V264)

15 December 2026 • Research only • [V258 baseline](https://github.com/ribhupanwar/whoop-mg-client/commit/7f2764ffcec83d1fd72e151e4501eecf41da6222) • [Verified V258 CI](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49534988062).

- V259: matched full-axis standalone counter with the same V258 gate as raw-axis experiments, separating replacement results from fallback coverage.
- V260: dual-sensor vector recurrence and return-to-anchor count candidates; choose exercise-specific candidates on training subjects and independently calibrate. The combined candidate may fill V258 abstentions only, never overwrite an accepted count.
- V261: compare fixed fragment, finite-pause bridge, fine-window and dense-motion segmenters. Select on training sets and veto on separate calibration; report all development variants without choosing from development labels.
- V262: half-second motion windows and last active boundary, with hard invalid intervals and no trailing-rest extension.
- V263: use V210 assembly to aggregate accepted set counts without fabricating per-repetition timestamps. Unknown sets and invalid gaps are barriers; aggregate counts remain absent if any component count is unknown.
- V264: replay ten hash-verified independent-source TUG wrist sessions with both V192 unit interpretations and gap bounds. Negative data do not participate in fitting. Natural continuous strength sessions are still absent; stitched RecoFit data are not such sessions. All TUG named strength segments are false positives for this task.

Verification at authoring: 12 direct synthetic JS checks passed. Node tests and actual CI replay pending. CLI verifies 12 Git blobs, identical RecoFit split, both V258 count baselines and V258 original segmentation metrics. No production changes, reserved test data or native MG validation. Fixed hypotheses and repeated development cohort are exploratory.

```sh
node --test tests/activity_continuous_v264.test.cjs
node tools/research_activity_continuous_v264.cjs "$RECOFIT_ROOT" "$TUG_ROOT" variable-cycle-v258.json > continuous-v264.json
```
