# V17 consolidated activity intelligence: causal fusion and independent development repetition replay

Implementation: dbfd392f9dba515001403636f2347cb82e88d769 (fusion); 04dd827ec3875975fab9a94f3b26e299671d428a (development annotation manifest); 3f7f073f2438961c0c53c4a00c95ccb8f98f9417 (frozen rep counter comparison). Research-only. No production BLE, Sleep, Recovery, Strain, HRV, native activity thresholds or persistence changes in the V17 batch.

## Whole-session activity replay

Exact pinned V14 CNN and V15 hierarchy sources plus V17 fusion, set decoder, development selector and manifest: all six source Git blob hashes independently verified before each of three connector JavaScript runs. Original ten sessions (1,234,394 samples, 4,932 windows) use the established train IDs 3/4/5/8/9/10, calibration IDs 2/7 and original test IDs 1/6. Ten development-only sessions IDs 11–20, 991,310 samples, 3,960 windows, 155 annotated sets. Twenty distinct whole-session input hashes verified (40 including repeated original inputs). Final IDs 21–35 never read for fitting, calibration or evaluation. V17 policy selection uses only the original calibration labels, not original test or development labels.

Selected from 240 candidate set policies (20 eligible under no calibration match loss/no false-set increase): work score 75% V14 + 25% V15, enter/exit .8/.8, on 2, off 3. Selected naming mode: two adjacent causal V15 windows with matching predictions, separate per-class calibration gates, abstention for unsupported names; reset on discontinuity. Calibration set F1 .82353 -> .92063, false sets 9 -> 3; naming correct 84 -> 85, wrong 24 -> 5. Policy reproduced exactly in all three development batches.

| Development metric | V14 | V15 | V17 |
|---|---:|---:|---:|
| Annotated sets | 155 | 155 | 155 |
| Predicted completed sets | 153 | 178 | 161 |
| Matches | 122 | 141 | 138 |
| False sets | 31 | 37 | 23 |
| Misses | 33 | 14 | 17 |
| Set F1 | .79221 | .84685 | .87342 |
| Set precision | .79739 | .79213 | .85714 |
| Set recall | .78710 | .90968 | .89032 |
| Rest windows above entry | 651 | 322 | 349 |
| Start absolute error, receipt ms mean | 6402.74 | 2629.99 | 4305.30 |
| Early confirmations | 35 | 16 | 36 |
| Censored predictions | 1 | 0 | 1 |

Exercise naming counts use **named exercise predictions only**, including false names on rest and mixed windows in the denominator. No prediction of rest counts as a correct exercise name. Pure exercise windows: 1,053. V15 named 580, correct 361, wrong 219 (rest 91, mixed 80). V17 named 430, correct 345, wrong 85 (rest 15, mixed 34). Precision .62241 -> .80233; correct-name recall .34283 -> .32764. Squat and push press remain 0 correct names on this development cohort. Military press 2 correct -> 1. The improved precision is not general recognition accuracy; coverage falls. Original test set F1 V14 .80597, V15 .78947, V17 .81690 (35 truth, 36 predictions, 29 matches, 7 false, 6 missed); original test naming precision .69620 -> .91262 but correct accepted names 110 -> 94. Development batch IDs 15–17 set F1 regressed from .87755 to .81633; no universal improvement claim. Timing is receipt-clock timing, not validated native acquisition latency. Keep draft.

## Annotated repetition development replay

Pin the first matching CSV/.info segment for each target exercise in the same development subjects' first pinned sessions: 30 segments, 60 unique source blobs independently hash-verified, 61,014 samples. No raw or demographic data committed. Original V16 fixed and relative policies remain frozen, with an experimental per-exercise raw selector based only on the prior two-set calibration MAE: relative for squat, fixed for push press and military press. Independently report dual-counter abstention. No retuning on the following results.

| Exercise (10 sets each) | Fixed MAE | Relative MAE | Selected hybrid MAE | Hybrid exact | Hybrid within one | Qualified coverage |
|---|---:|---:|---:|---:|---:|---:|
| Squat | 3.1 | .4 | .4 | 7/10 | 9/10 | 2/10 |
| Push press | 2.6 | 1.7 | 2.6 | 2/10 | 7/10 | 3/10 |
| Military press | .5 | .6 | .5 | 6/10 | 9/10 | 8/10 |
| Combined | 2.06667 | .9 | 1.16667 | 15/30 | 25/30 | 13/30 |

Qualified-only absolute error 4/13=.30769, exact 9/13, within one 13/13; this is conditional on coverage (43.33%), not all-set accuracy. Fixed all-set absolute error 62; relative 27; hybrid 35. Relative push press performs better than fixed on this development sample, but the selector is not changed after viewing these results. Neither relative nor hybrid has qualified deployment. Squat raw improvement is real on this pinned cohort, but counter disagreement rejects 8/10. Results use oracle exercise labels and boundaries, not automatic end-to-end counting. No physical MG transfer claim.

## Reproduction and CI

Connector JS assertion harness executed 18 fusion and 11 frozen-repetition assertions; exact source reloaded and checked in the real replays. The V16 self-test previously executed 13 assertions. The new Node test wrapper and Node 22 CI job make these checks part of the repository tests workflow; GitHub execution remains unverified until a run registers and finishes. Current PR reports non-mergeable; no force update or merge. STRAP-PC bridge connection failed: tunnel client not seen for 300 seconds, so actual MG V21 data validation and native integration remain pending. Final fifteen subjects remain reserved; no claim of final held-out validation. No new native pause/resume engine implemented in V17: existing causal set decoder retains start/end/confirmation and discontinuity logic. Next: improve correct-name recall and unsupported classes, push press counter and native MG-domain independent replay before freezing a final candidate.

Commands:
- node --test tests/activity_gym*.test.cjs
- node tools/benchmark_activity_gym_v17.cjs DATA_ROOT 11 20
- node tools/benchmark_activity_gym_reps_v17.cjs DATA_ROOT
