# V189–V194 — hard-negative metric, independent wrist negative exposure, IPA trace
2026-12-15 IST. Research-only draft PR #640. Baseline d709b4bea06c882a033f777eaf2871b9af198523. New research commits 9ddb3d53e800b76d58614b69339b488286a7b7f1 and b66ed45a29b9133afb86827e08e94e78e54af5f3. No model promotion.

## V189–V191 actual replay
Same pinned RecoFit conversion, 232046 rows, 99 recordings, 5 metadata excluded, 94 qualified; train/cal/dev 58/20/16 sets, 27/8/8 participants. Same HAPT 3 sessions, 59618 rows, 98 fixed 12-second windows, 18 fully labeled (216 s), 80 unscored. See V183–V188 report for sources, licensing and prior design. V191 introduces a train-only motion-amplitude gate: half the minimum observed positive centered-accel RMS and gyro RMS, allow if either exceeds its bound. Metric weights fitted only on training-class phase-invariant absolute directional channels, bounded [.5,2] in distance-space, using mean and minimum pairwise class-mean separation relative to within-class variance. This is a supervised hard-pair weighting heuristic, not triplet neural training. No calibration or development labels in feature weights. Separate V176 calibration gates; no development-selected promotion.

| Arm | Calibration accepted/20 (zero wrong) | Dev correct/accepted | Dev coverage | Excluded false accepts |
|---|---:|---:|---:|---:|
| Full motion | 12 | 7/7 | 7/16 | n/a |
| Full weighted | 14 | 9/9 | 9/16 | n/a |
| Chest excluded motion | 5 | 6/6 | 6/16 | 0/2 |
| Chest excluded weighted | 5 | 5/5 | 5/16 | 0/2 |
| Lateral excluded motion | 8 | 4/4 | 4/16 | 0/8 |
| Lateral excluded weighted | 9 | 6/6 | 6/16 | 0/8 |
| Shoulder excluded motion | 8 | 4/6 | 6/16 | 2/6 |
| Shoulder excluded weighted | 9 | 5/7 | 7/16 | 2/6 |

Full weighted accepted chest 1/2, shoulder 3/6, lateral 5/8; previous directional 1/2,2/6,4/8. Forced correctness unchanged 13/16. Coverage 43.75% to 56.25%, accepted precision 100% on only nine sets. Reused development cohort; not final accuracy or WHOOP parity. HAPT standing 1/6 previous directional to 0/6 both new; lying 1/4 both new; walking 0/4 motion vs 2/4 weighted. Total 1/18 motion and 3/18 weighted versus prior 2/18 directional. New weighted false positives preclude promotion. Unscored accepted 15/80 motion,16/80 weighted,7/80 consensus; not counted as true or false. HAPT audit keys sensor/directional/consensus correspond to motion/weighted/agreement in V191 only.

## V192 actual independent wrist negative exposure
GeoTecINIT/sp-sw-har-dataset tag v1.0.0, https://github.com/GeoTecINIT/sp-sw-har-dataset/tree/v1.0.0, DOI 10.5281/zenodo.8199666, CC BY 4.0. Matey-Sanz, Casteleyn and Granell (2023), Data in Brief 51, 109809. First execution of first ten subjects selected prior to model outcomes. Raw wrist smartwatch accel/gyro with five non-strength labels, not gym-positive recordings. 11991 original rows, 55 duplicate timestamps averaged, zero reversed timestamps, 114.909 s raw span. Rejected invalid labels and reverse time; 100 Hz timestamp grid via interpolation, no extrapolation; 12 s nonoverlap windows. No annotations supplied to classifier. Author plotting code labels acceleration m/s² and gyro deg/s, but raw Android gyro convention may differ, so both gyro scale 1 and 180/pi tested separately without selecting better result. Acceleration converted to g. Conservative 30 ms maximum interpolation gap: 4/4 complete windows fail, zero scored (not zero false positives). Exploratory 60 ms sensitivity: four qualified windows, 48 s, two periodic descriptors. Degree assumption motion/weighted/consensus false accepts 1/1/1; radian assumption 0/1/0, all denominators 4. 6695 residual grid samples not scored. Independent wrist negative evidence, not physical MG validation, not full continuous workout positives. MM-Fit official 100 Hz wrist data and RecGym 20 Hz normalized wrist data sources identified, direct raw archive acquisition still blocked by DNS. Do not treat these short TUG runs as independent gym recognition accuracy.

## V193 repetition aggregation
Read-only existing WHOOP 5.83.0 Ghidra job 95754227e5b446b58961e3202f3594c1. Predictor 0x106ac1f2c has two direct caller instructions 0x106ac1e90 and 0x106ac1f04, plus imported DATA reference 0x10d30b0d0. Both caller instructions mapped, initialized, executable, but no indexed containing function. Output helper call xrefs at 0x106ac23cc to 0x106ac24f4 and 0x106ac23d8 to 0x106ac2ddc independently confirmed. No downstream final count aggregator recovered; no function reconstruction attempted.

## V194 general sport-ID producer
Fresh complete decompilations: 0x102cd6d70 (4682 chars) uses Swift keyed decoding, lookup/normalization (including lowercase fallback), optional field decode and output copy. 0x102cd7940 (1149 chars) decodes optional string, falls back to nested keyed decode. These are decoded-input result-side evidence, not a motion classifier. 0x107315144 (479 chars) calls 0x10341a344 (834 chars; Swift object allocation/callback), 0x1034199ec (1604 chars; array conversion with 0xa0 source stride), thunk to 0x101e4100c (3259 chars; per-element conversion with 0x28 source and 0x90 output stride). Two direct call sites to 0x107315144 at 0x10733ee20/0x10733f304 remain unindexed. This narrows result adaptation path, not proof of local or cloud inference. Original general motion-to-sport-ID computation remains unresolved. No vendor execution, private endpoint requests or BLE writes.

## Reproduce and safety
V191 8/8 and V192 10/10 synthetic assertions plus actual replays ran in isolated JavaScript from source modules. V191 14 connector identities checked; V192 pins 10 raw wrist files and six source dependencies. Independent SHA1 recomputation attempt exceeded connector call budget and did not complete. Node CLI contains actual Git blob SHA1 verification and model SHA256 identity; isolated run used deterministic IDs, not actual SHA256 model fingerprints. Full Node CLI not executed. First wrist parser rejected duplicated timestamps; revised parser explicitly averages duplicates and reports counts. Physical BLE capture disabled, native iOS test unavailable on bridge. No production algorithms or threshold changes, no raw dataset committed, keep draft pending independently qualified data.

Commands:
- node tools/research_activity_hard_negatives_v191.cjs --selftest
- node tools/research_activity_hard_negatives_v191.cjs RECOFIT_ROOT HAPT_RAW_ROOT
- node tools/research_activity_wrist_tug_v192.cjs --selftest
- node tools/research_activity_wrist_tug_v192.cjs RECOFIT_ROOT GEOTEC_DATA_ROOT
