# Activity Intelligence V24 — whole-session gym composition

Research only, 2026-12-14. Continue V1–V23 without replacing any previously qualified classifier, changing native algorithms, or promoting oracle-boundary rep accuracy as end-to-end accuracy.

The new runner reuses the pinned V14 temporal CNN, V15 hierarchical model, V17 calibration-selected causal set decoder and naming policy, and V19 development-only naming fallback and fixed/relative/cadence rep evidence. Exercise names are accepted at completed-set level only when at least two accepted work windows agree and no accepted work window contradicts them. This conservative new rule is a research candidate, not a calibrated production setting. Count only supported predicted labels (squat, push press, military press), on the predicted sample bounds, with existing V17/V19 agreement and abstention; no oracle exercise name, count or set boundaries enter prediction. Record inter-set rest only across observed same-block coverage; missing data and EOF censor.

The runner compares V17 and V19 naming on the same V17 set policy and counts on the predicted boundaries. V19 naming rules fit IDs 11–15; previously explored IDs 16–20 are comparison only. Reserve IDs 21–35 remain untouched. Source whole sessions and annotation blobs are hash checked. Rep annotations link only on unique exact normalized sample sequence and same reference label; unlinked annotations are reported, not guessed. Report set matching, correct-name coverage including missed sets, wrong names, count abstentions, exact/within-one reps and conditional MAE with eligible-annotation denominator. No scores are claimed for unlinked annotations. The frozen older V19 oracle replay remains a separate benchmark.

Seven fixture groups passed executing the exact new JavaScript and pinned existing module source in a connector JS runtime. This is not a native Node CI run. Full whole-session annotated replay is not executed: requires the pinned local uLift data; no new accuracy or physical MG claim. The new path is offline research only. The prior V22 native causal adapter and V23 classifier selection remain unchanged. HR/motion/spectral fusion remains a separate research workstream; no validated joint model or new fused performance claimed.

Reproduce:
- node --test tests/activity_gym_end_to_end_v24.test.cjs
- node tools/benchmark_activity_gym_end_to_end_v24.cjs DATA_ROOT

No production BLE, raw history, sleep, recovery, strain, HRV, calories, persistence or iOS targets modified. Keep #640 draft until real replay and physical validation.
