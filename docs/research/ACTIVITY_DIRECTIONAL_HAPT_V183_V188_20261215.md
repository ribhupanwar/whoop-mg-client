# V183–V188 — directional trajectory, open-set rejection and external continuous negative exposure

2026-12-15 IST. Research only, PR #640. V1–V182 preserved. Baseline 858161c350c99f20d79e28e9cc74a2debac48ae7. New source commits 6ef84a3283b7a185850464073d5117c11a617823 and 1e0363a4c47405acb9ed01e25eb90947b72e0b24. No model promotion.

## V183–V185: actual directional ablation

Pinned converted RecoFit data (Morris et al., CHI 2014, DOI 10.1145/2556288.2557116) from https://github.com/erenalpckroglu/imu-repcognition/tree/e302cc2dd1907fde18c1999d966865b0a56c69dd/data. LICENSE-DATA.txt states CDLA-Permissive-2.0; no raw data redistributed. Reused exact V158 cycle parsing, participant split and sensor DTW ranker, V176 gate, V182 excluded-training-class protocol. 232046 IMU rows/99 records, 5 metadata exclusions, 0 integrity exclusions, 94 sets. Train 58 sets/27 participants; calibration 20/8; development 16/8. Directional descriptor available on 58,20,15 sets respectively. This is the reused development cohort with oracle set boundaries, not independent final accuracy or continuous detection.

New tools/research_activity_directional_consensus_v185.cjs: from the existing 16-bin average six-channel sensor-frame cycle template, derive ten channels: signed centered-acceleration and gyro projection along the mean-acceleration reference, perpendicular magnitudes, signed accel/gyro dot product, quarter-cycle and adjacent gyro dot products, quarter-cycle centered accel dot product, and oriented cross-product triple products for accel and gyro. Gyro scaled by 180. Reference norm <0.15 g abstains. This reference is not qualified physical gravity; rotation invariance under a fixed proper coordinate rotation is algebraic, not reconstruction of dynamic wrist orientation, joint angles or displacement. Train-only standardization and nearest-three-distinct-participant DTW inherited from V182. Independently fit class-specific calibration gates on identical calibration sets. Consensus accepts only agreement of two accepted predictions. Design chosen as exploratory before the reported replay; not tuned using these dev outcomes. Excluded classes are still represented in calibration, not truly unseen populations.

| Training arm | Model | Cal accepted/20 (wrong=0 throughout) | Dev correct/accepted | Dev coverage | Excluded false accepts |
|---|---|---:|---:|---:|---:|
| All | Sensor | 15 | 9/10 | 10/16 | n/a |
| All | Directional | 12 | 7/7 | 7/16 | n/a |
| All | Consensus | 10 | 4/4 | 4/16 | n/a |
| Exclude chest | Sensor | 6 | 6/6 | 6/16 | 0/2 |
| Exclude chest | Directional | 5 | 6/6 | 6/16 | 0/2 |
| Exclude chest | Consensus | 5 | 5/5 | 5/16 | 0/2 |
| Exclude lateral | Sensor | 6 | 2/3 | 3/16 | 0/8 |
| Exclude lateral | Directional | 8 | 4/4 | 4/16 | 0/8 |
| Exclude lateral | Consensus | 4 | 2/2 | 2/16 | 0/8 |
| Exclude shoulder | Sensor | 12 | 6/10 | 10/16 | 4/6 |
| Exclude shoulder | Directional | 8 | 4/6 | 6/16 | 2/6 |
| Exclude shoulder | Consensus | 8 | 3/5 | 5/16 | 2/6 |

All-class forced correctness 11/16 sensor versus 13/16 directional; correct accepted counts chest/shoulder/lateral 2/1/6 versus 1/2/4. Directional precision 100% on seven accepted, lower coverage (43.75% versus 62.5%) and lower total truth-level correct acceptance (7/16 versus 9/16). Consensus rejected all six known shoulder sets in the full-vocabulary arm. Excluded-shoulder false accepts are all chest press; directional and consensus both retain two. Neither resolves the hard-negative problem or qualifies production. Do not select a final gate based on these development results.

## V186: actual repetition return boundary

Bridge 1.4.1 and Ghidra 12.2 ready; existing read-only job 95754227e5b446b58961e3202f3594c1 for WHOOP 5.83.0 main executable, previously verified SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. No new independent executable hash. Fresh complete 9975-character decompilation 0x106ac1f2c confirms 300x11 normalized signal and supplied class_idx; after prediction, calls 0x106ac24f4 then 0x106ac2ddc and stores their separate results at param_1[0] and param_1[1] (decompiler notation, not a proven source ABI). Direct call sites independently verified at 0x106ac23cc and 0x106ac23d8. No combined final repetition event/count operation in this inspected return path. Imported metadata reference 0x10d30b0d0 points to inference body. Adjacent 0x106ac2aa0 and 0x106ac3660 contain indexed instructions but no indexed function. 0x106ac0ef0 has neither indexed instruction nor function; default witness data 0x10b892ce0 points to it. 0x106ac2b54 has no indexed references. Final downstream event aggregation, thresholds and phase labels still unresolved; no reconstruction attempted.

## V187: general sport-ID producer

Fresh read-only xrefs: 0x107315144 has two direct caller sites 0x10733ee20/0x10733f304 without indexed containing functions and imported DATA reference 0x10d3143d5. 0x10733ebb8 has imported DATA and jump from 0x10733ebb4. 0x107314b78 only imported DATA; 0x1035c3d3c only imported DATA. 0x100035d7c referenced by imported DATA and ObjC method metadata 0x109778a28. 0x102cd6d70 has direct call from 0x102cd7554 and imported DATA. These corroborate known result-side path, not upstream inference. Explicit numeric create adapter 0x106487918 still has one indexed imported DATA reference, no indexed direct caller. Prior V76–V90 evidence distinguishes received auto workout start, cycle prediction items and supplied numeric sport ID from classifier computation. No original general motion-to-sport ID producer recovered; do not infer server-only classification or conflate local strength class index with sport ID. No private API request, vendor execution or BLE write.

## V188: actual external continuous negative exposure

Independent-source HAPT study, UCI dataset 341, DOI 10.24432/C54G7M, https://archive.ics.uci.edu/dataset/341/smartphone+based+recognition+of+human+activities+and+postural+transitions. Mirror https://github.com/anas337/Human-Activity-Recognition-Using-Smartphones.github.io/tree/df9773951f723fa944ac05e92eefb0a03b0c45f1/Data/Original-Data/HAPT-Dataset/Raw-Data. First three selected odd experiments (1/1,3/2,5/3), before observing outcomes. Waist-mounted phone, 50 Hz, acceleration g and angular speed rad/s (converted to degrees/s), not wrist MG. No positive strength labels. New tools/research_activity_hapt_negatives_v188.cjs freezes the RecoFit training/calibration-only rankers, evaluates consecutive nonoverlapping 600-sample/12-second windows across whole recordings, scores only windows strictly inside a single ground-truth interval with a one-sample boundary guard. Remaining windows are unscored, not presumed negative. The inherited V158 periodic descriptor is retrospective within each completed window, not instantaneous real-time onset inference. No tuning on HAPT.

Actual three recordings: 20598,18026,20994 paired IMU rows = 59618 (1192.36 s). 98 complete windows, 818 trailing samples, 18 fully labeled windows (216 s/3.6 min), 80 unscored windows. 57 descriptors across all windows; 7 descriptors across scored windows. Labeled activities: walking 4, downstairs 1, sitting 3, standing 6, lying 4 windows. Sensor 0/18 false accepts; directional 2/18 (11.11%, one standing, one lying, both named Squat Rack Shoulder Press); consensus 0/18. Unscored accepts 9/80,15/80,4/80 respectively, not counted as false or true. Directional false accepted windows per scored hour 33.33 (two separated accepted runs); this is an exposure-normalized fixed-window rate, not a validated workout event rate. Sample small and domain shifted; zero observed accepts not a guarantee. Positive continuous recognition, wrist placement, free-living exposure and paired MG/WHOOP evaluation still missing.

## Reproducibility and safety

V185 18/18 and V188 9/9 synthetic assertions executed from exact serialized modules in isolated JavaScript, 27 total; actual real-data module replays executed, not full Node CLI/native iOS. Five pinned connector blob identities checked in V185, thirteen in V188 (four source, two RecoFit, seven HAPT files); no independent SHA1 recomputation in these isolated runs. Both Node CLIs explicitly verify Git blob SHA1 prior to replay and use SHA256 for training-bank identity; isolated execution used deterministic experimental IDs, not actual SHA256 fingerprints. Source/data pins in CLI; no raw data or trained weights committed. Local container now accessible but DNS for direct GitHub download failed; raw URL fetch exceeded connector size limit, fetch_file succeeded. BLE capture remains disabled, native iOS testing unavailable on PC; no new physical workout capture or independent final cohort.

Reproduce:
- node tools/research_activity_directional_consensus_v185.cjs --selftest
- node tools/research_activity_directional_consensus_v185.cjs RECOFIT_ROOT
- node tools/research_activity_hapt_negatives_v188.cjs --selftest
- node tools/research_activity_hapt_negatives_v188.cjs RECOFIT_ROOT HAPT_RAW_ROOT

Research decisions: conservative descriptor abstention, independent gates and consensus; 12-second fixed windows and one-sample label guard are exploratory, not recovered WHOOP thresholds. Do not use HAPT results for wrist model deployment. Production BLE, Sleep, Recovery, Strain, HRV, calories, thresholds and persistence not touched by these two commits. Keep PR draft. No merge.
