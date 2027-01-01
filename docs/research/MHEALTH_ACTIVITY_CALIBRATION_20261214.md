# Wrist-only MHEALTH subject-disjoint classification and abstention — 2026-12-14

Dataset attribution: Banos, O., Garcia, R., & Saez, A. (2014). MHEALTH [Dataset]. UCI Machine Learning Repository. https://doi.org/10.24432/C5TW22. CC BY 4.0. Original dataset: https://archive.ics.uci.edu/dataset/319/mhealth%2Bdataset. Actual logs accessed via public mirror https://github.com/kaayratova/mhealth-dataset. No raw data, fitted weights or subject-level sensor rows committed. The mirror has subjects 2–10; subject 1 unavailable there. No official source-byte equality claim.

Source log git blob hashes, in order subject 2 through 10:
- 07db6a2fb015a0acf759c371b431a456634d27d9
- 27d566cbc2f184f9f23488957b01fa85f327d82d
- 4f74459f6545995e023de04137a7cc39576b7a55
- 082adea0e577201ec68131cb87384083bf48521f
- 943555f4f79be2250d2004c4fb6ef113d0410a39
- a6483aca689470cce13526c4c5e8b9e2f26d6387
- 26fd92ed14c473a4b6e1fc3987e861bf4d20bb7c
- e79d57d00c6036fd63e29b874afd035836b8b665
- 6ce8da94ef3c979f08808317c11eb9f210fa0087

## Protocol

Independent 16-feature nearest-centroid baseline, same feature schema as BasicMotions. Nine complete mirror logs read; only six right-lower-arm channels (zero-based columns 14–19) and raw activity labels (column 23) consumed. Divide acceleration by 9.80665; retain documented gyro units, without claiming independent physical calibration. Average each five consecutive positions from nominal 50 Hz to 10 Hz; form nonoverlapping 500-row windows without crossing raw-label boundaries or null rows. Drop incomplete tails. No chest, ankle, ECG, magnetic, HR or personalization features. Merge labels 1–3 into rest, labels 10–11 into running; retain walking, stairs, waist bend, arm raise, crouch, cycling. Label 12 (jumping) excluded from fit/calibration and used as one held-out activity. Null labels excluded, so no free-living false-workout test. Eight modeled classes. Explicitly separate this domain from BasicMotions and STRAP R21.

Fixed subjects: training 2–5 (261 known windows); calibration 6–7 (124 known windows); test 8–10 (188 known + 6 withheld jumping windows). No overlap by subject. Fit center, scale and centroids on training only. On calibration, collect correct top-rank distances and relative margins (second-best minus best distance divided by max(second-best, 1e-12)). For each class with at least 3 correct calibration windows, use nearest-rank 90th percentile distance and 10th percentile margin; otherwise abstain on that class. These are provisional empirical gates, not confidence probabilities or coverage guarantees. Calibration had 86 correct known windows. Waist bend had just 2 and is not enabled by the gate.

## Actual numerical result

Independent JavaScript replay executed on fetched public source logs, before the Python/Swift implementation. Test: forced known-class top-1 160/188 (85.11%). Gate: accepted 105/188 known windows (55.85% coverage), 93/105 correct (88.57% conditional accuracy), 83/188 abstained, 12/105 accepted wrong. Correct accepted fraction over all known windows is 93/188 (49.47%). All six withheld jump windows abstained. This is a small unknown-class stress test, not proof of general out-of-distribution detection. The acceptance rule has a fail-closed exact-tie guard in the implementation; full public replay of the new Python and Swift code is not yet executed. Subject-level results (known, forced correct, accepted, accepted correct, unknown, unknown rejected): 8=(63,53,32,26,2,2); 9=(63,57,40,38,2,2); 10=(62,50,33,29,2,2).

Gated confusion matrix, rows true / columns predicted, column order arm_raise, crouch, cycling, rest, running, stairs, waist_bend, walking, abstain; final row is withheld jump:

    11 3 0 0 0 0 0 0 2
     4 0 0 0 0 0 0 0 11
     0 0 9 0 0 0 0 0 9
     0 0 0 30 0 0 0 0 24
     0 0 0 0 26 0 0 0 10
     1 0 0 0 0 6 0 0 11
     4 0 0 0 0 0 0 0 9
     0 0 0 0 0 0 0 11 7
     0 0 0 0 0 0 0 0 6

Poor crouch and waist-bend recognition, partial cycling coverage and substantial abstention remain important limitations. No comparison to actual WHOOP classifier or MG field accuracy.

## STRAP changes

Add distinct MHEALTH domain, reusable Python calibration and Swift Codable decision reference, local MHEALTH benchmark CLI, regression tests. Four new Python cases plus four existing family tests passed (8/8 total). Swift reference compiled against compatible IMU stub, runtime JSON round-trip/rejection assertions passed; native XCTest source typechecked with stub, not run on iOS. Pinned tested source hashes checked before publishing. No trained model installed, automatic workout persistence, score changes, BLE state changes, or firmware deployment. The public-data replay used the connector because direct dataset download was unavailable. CLI full replay and native CI remain to be run. Next: acquire qualifying, labeled physical MG windows, independent validation by day and activity, rest/chores/null intervals and session boundaries, better models and calibration. Preserve manual edits and algorithm freeze.
