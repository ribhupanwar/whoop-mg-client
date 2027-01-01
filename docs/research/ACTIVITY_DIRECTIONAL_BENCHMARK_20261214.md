# Native-rate directional motion benchmark — 2026-12-14

## Scope
Independent research, not a WHOOP classifier reconstruction or production workout gate. Six native-rate acceleration/gyro channels are processed in ten-second windows. The 16 features comprise per-triad log RMS, centered log RMS, sample-rate-scaled difference log RMS, centered/total RMS ratio, and centered vector inner products at lags 0.25, 0.5, 1 and 2 seconds. These preserve directional changes under a fixed rotation of the coordinate frame even when vector magnitude is constant. They are not repetition counts or calibrated sport probabilities. The previous descriptor and decoder scales are unchanged. R21 qualification is reused before extracting 100 Hz features; frame CRC must already be established by caller. Research schemas are identified separately and are not interchangeable. No new inference caller, model artifact, or workout persistence is present.

## Real MHEALTH exploratory replay
Dataset citation and nine exact mirror blob IDs: MHEALTH_ACTIVITY_CALIBRATION_20261214.md; UCI DOI 10.24432/C5TW22 (CC BY 4.0). The original nine mirror source blobs were accessed again and matched. Native 50 Hz acceleration/gyro right-lower-arm channels, acceleration divided by 9.80665, documented gyro units unchanged. Same raw-label-aligned 500-row windows, known labels and subject split as the previous benchmark. Training 261 known windows (subjects 2–5), calibration 124 (6–7), test 188 known and 6 withheld jump windows (8–10). Fixed k=1 class-conditional nearest neighbor, normalization fitted only on training, and the same correct-calibration nearest-rank distance/margin quantiles. Independent JavaScript replay of both feature schemas on source logs; no native full public dataset replay claimed.

| Metric | Magnitude (previous) | Directional |
| --- | ---: | ---: |
| Forced known correct | 160/188 | 159/188 |
| Accepted known | 139/188 | 132/188 |
| Correct accepted | 127/188 | 132/188 |
| Conditional accepted accuracy | 91.37% | 100% |
| Coverage | 73.94% | 70.21% |
| Withheld jumping rejected | 6/6 | 6/6 |

Correct accepted by family (old / new / total): rest 45/51/54; walking 13/13/18; stairs 16/12/18; waist bend 4/0/13; arm raise 0/16/16; crouch 1/0/15; cycling 16/15/18; running 32/25/36. Directional features improve arm-raise recognition and accepted correctness in this reused exploratory test, but regress multiple classes and decrease coverage. No production selection, field accuracy claim or general unknown-class guarantee. The test subjects have already been reused; a new independent evaluation is required.

## New DSADS reproduction reader
Barshan, B. and Altun, K. (2010), Daily and Sports Activities, UCI Machine Learning Repository, DOI https://doi.org/10.24432/C5C59F , CC BY 4.0. Official layout: https://archive.ics.uci.edu/dataset/256/daily+and+sports+activities . Eight participants, 19 activities, 60 five-second segments per participant/activity at 25 Hz. Use right arm columns 9–14 (zero-based) only, acceleration and gyro, retain dataset units; no claim of MG equivalence. Join adjacent numbered five-second segments only within the same original subject/activity recording. Training subjects 1–4, calibration 5–6, test 7–8. Preserve elliptical, two cycling postures, rowing and stepper separately; jumping and basketball withheld. Other label mapping is explicit in source. Label-aligned windows cannot establish real-world automatic onset/end accuracy. Actual DSADS data archive not available to local runtime; no DSADS metric claimed.

Run from repository root:
- python -m tools.benchmark_activity_directional mhealth /path/to/MHEALTHDATASET
- python -m tools.benchmark_activity_directional dsads /path/to/data

## Validation
Seven Python synthetic tests and three isolated Swift XCTest cases passed locally; the existing Python qualification/feature functions were copied into the isolated test environment and Swift used a compatible decoded IMU stub plus copied qualification. All six new source/test blobs match their locally tested contents exactly. Full iOS and full Python public-data CLI replay pending. No raw data, weights, BLE, production activity thresholds, physiological algorithms, or manual activity writes changed. Next: independent labelled resistance/elliptical/cycling MG captures and dual-feature model comparison with training-only selection, never using reused test data as a deployment gate.
