# Paired motion descriptor benchmark — 2026-12-14

Independent research only. No vendor classifier reconstruction, trained production model, activity persistence, thresholds, firmware changes or physiological algorithm changes. Concatenate the existing 16 magnitude and 16 directional features for a distinct R21 research schema; both existing acquisition gates remain required, including caller-established CRC. No new live caller. Weighted class-conditional nearest-neighbor distance is the weighted mean of two standardized squared distances to the SAME training exemplar, not independently minimized views. Fit normalization on training only.

## Public replay
Nine source blobs and dataset attribution as in MHEALTH_ACTIVITY_CALIBRATION_20261214.md (UCI DOI 10.24432/C5TW22, CC BY 4.0). Independent JavaScript replay of original source logs with same right-lower-arm channels and subject splits as ACTIVITY_DIRECTIONAL_BENCHMARK_20261214.md: 261 known training windows (2–5), 124 known calibration windows (6–7), 188 known test and six withheld jumping windows (8–10). Identical correct-only calibration quantiles and tie rejection. Fixed 50:50 comparator versus training-only selection across directional weights 0, .25, .5, .75, 1. Training leave-one-subject-out macro recall: 81.01%, 89.375%, 87.604%, 87.5%, 90.104%, respectively. Training-only selection therefore remains pure directional (weight 1); the fixed hybrid is an exploratory comparator, not a deployment selection.

| Metric | Magnitude | Directional / selected | Fixed hybrid |
| --- | ---: | ---: | ---: |
| Forced known correct | 160/188 | 159/188 | 165/188 |
| Accepted known | 139/188 | 132/188 | 149/188 |
| Correct accepted | 127/188 | 132/188 | 147/188 |
| Conditional accepted accuracy | 91.37% | 100% | 98.66% |
| Coverage | 73.94% | 70.21% | 79.26% |
| Withheld jumping rejected | 6/6 | 6/6 | 6/6 |

Fixed hybrid correct accepted by class: rest 52/54, walking 13/18, stairs 16/18, waist bend 0/13, arm raise 16/16, crouch 4/15, cycling 14/18, running 32/36. Two waist-bend windows were accepted incorrectly. Reused test subjects, not an independent deployment gate; null rows excluded, no free-living false-positive estimate. No claims about physical MG accuracy or broader unknown-class rejection. The benchmark includes DSADS reader reuse; archive download still blocked by DNS, no elliptical/rowing result. No neural-network or resistance-exercise classifier claimed.

## Reproduce
- python -m tools.benchmark_activity_hybrid mhealth /path/to/MHEALTHDATASET
- python -m tools.benchmark_activity_hybrid dsads /path/to/data

## Validation
Five isolated Python unit tests passed and both new Python sources syntax-compiled. Two isolated Swift XCTest cases passed using stubbed dependencies (schema and invalid-view handling, not positive physical R21 qualification). Full native CI and complete Python CLI replay on real datasets pending; actual public-data numbers above were independently computed in JavaScript. No raw sensor logs, trained weights or new production inference caller committed. Next: independent dataset and labeled MG sessions, strength/elliptical/rowing recognition, temporal-model comparison and real causal detection metrics before enabling any feature.
