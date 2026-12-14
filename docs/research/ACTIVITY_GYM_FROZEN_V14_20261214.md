# V14 frozen uLift generalization benchmark

Pinned public Git tree fd2ba9eedadae5566a1c657309fe4216dc022ee2: 158 whole-session CSVs, 35 participants, 441742679 bytes. Original V12/V13 ten participants remain exactly as before. External cohort is the first whole session of the next ten lexicographically sorted unseen participants; --all-unseen selects all 125 sessions of all 25 unseen participants. No raw samples or demographic data committed.

The original CNN, train-only normalization, calibration and V13 policy are replayed; the selected 0.94/0.94, 3/2 policy and original baseline threshold must reproduce exactly before external inference. External subjects never enter fitting or selection. Reports both fixed policies, exercise-class counts, abstention, event timing and rest errors; receipt time is not acquisition time. No production or physiological changes.

Run: `node tools/benchmark_activity_gym_fresh.cjs DATA_ROOT` (ten new participants), or add `--all-unseen`. Every source file's Git blob hash must match. Three synthetic checks executed against source in the connector JS runtime. Real-data results for the predetermined ten-participant cohort are below; full 158-session analysis is not yet executed. Keep draft.

## Executed external replay — 2026-12-14

Executed exact pilot and decoder sources from `56a12db64c369f9feb147046b8413205c7d33f79` in two fixed five-participant batches because the connector has a per-call request limit. Original ten pinned files were reloaded for each batch; 20 distinct source Git blob hashes independently matched (30 total verifications, including the repeated original ten). Both runs reproduced exactly the original V13 policy, 10,240 deterministic training steps, and original 27/35 held-out set matches. No external windows or labels entered fitting or policy selection. Both predetermined external batches completed without exclusions or substitutions. Combined counts are micro-aggregated from disjoint external participants, not averages of percentages.

Fresh cohort: 10 participants, 10 whole sessions, 991,310 sensor rows, 317,023 repeated receipt timestamps, zero receipt-clock breaks, 310 markers, 1,310 discarded incomplete-window samples, zero zero-span windows, 3,960 windows and 155 annotated sets. Original ten participants are not included in external metrics.

| Fresh external metric | V12 baseline | Frozen V13 |
|---|---:|---:|
| Ground-truth sets | 155 | 155 |
| Completed predicted sets | 205 | 153 |
| Matched sets | 121 | 122 |
| False completed sets | 84 | 31 |
| Missed annotated sets | 34 | 33 |
| Precision | 59.02% | 79.74% |
| Recall | 78.06% | 78.71% |
| F1 | 67.22% | 79.22% |
| Pure-rest windows above entry threshold (2,597 total) | 974 | 651 |
| Censored predicted events | 3 | 1 |
| Mean absolute start error, receipt seconds | 8.97 | 6.40 |
| Mean absolute end error, receipt seconds | 5.26 | 3.39 |
| Early confirmations | 71 | 35 |
| Mean early lead, receipt seconds | 7.70 | 6.19 |
| Mean nonnegative confirmation delay, receipt seconds | 4.51 (50 matches) | 5.81 (87 matches) |
| Mean absolute adjacent matched rest error, receipt seconds | 13.05 (67 pairs) | 8.82 (80 pairs) |

Set precision and F1 generalize to this cohort; recall is essentially unchanged. False completed sets decrease by 63.10%. False-positive rest windows decrease by 33.16%. Positive confirmation delay increases; matched populations differ. These are receipt-clock timing results, not physical acquisition timestamps.

### Exercise name recognition remains a blocker

This is the same frozen classifier, not a new classification training result. On 1053 pure exercise windows (excluding rest and mixed transitions), forced correct labels 656 (62.30%); accepted 707, correct accepted 487 (68.88% among accepted, 46.25% of all pure exercise windows). Including pure rest: 1490/3650 forced correct. Mixed transitions rejected 118/310. Set detection is not exercise recognition.

| True label | Windows | Forced correct | Accepted | Correct accepted |
|---|---:|---:|---:|---:|
| Squat | 73 | 32 | 31 | 1 |
| Push-up | 45 | 38 | 43 | 38 |
| Lunge | 95 | 33 | 60 | 30 |
| Jumping jack | 29 | 25 | 29 | 25 |
| Bench press | 68 | 51 | 38 | 38 |
| Good morning | 85 | 77 | 51 | 49 |
| Deadlift | 87 | 73 | 78 | 72 |
| Push press | 73 | 16 | 45 | 14 |
| Back squat | 76 | 45 | 61 | 45 |
| Arm curl | 68 | 63 | 43 | 42 |
| Military press | 72 | 6 | 43 | 0 |
| Bent-over row | 64 | 33 | 56 | 30 |
| Burpee | 108 | 88 | 73 | 59 |
| Leg-raised crunch | 47 | 31 | 8 | 0 |
| Lateral raise | 63 | 45 | 48 | 44 |
| Rest | 2597 | 834 | 1878 | 707 |

Squat, push press and military press remain weak; military press has zero correct accepted windows. Leg-raised crunch also has zero correct accepted windows. Do not ship these gates for native exercise labels. Next: train separate exercise-versus-rest and exercise-family classifiers on the development cohort only, reserve the remaining 15 unseen participants for final evaluation, add recurrence-aware repetition counts from annotation files, and validate physical MG V21 continuity and native shadow inference. Full 125 unseen sessions are indexed and runnable but not all executed; full 158-session dataset, RecGym, native and physical testing remain pending. No production changes.
