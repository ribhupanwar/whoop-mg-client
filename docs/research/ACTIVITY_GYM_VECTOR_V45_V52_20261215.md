# Activity Intelligence V45–V52 — vector recurrence and conservative naming fallback

2026-12-15 IST, draft PR #640. V1–V44 artifacts remain in the branch. No production BLE, physiological algorithms, native persistence, or existing set/repetition thresholds changed.

## Implemented
- V45: rotation-independent three-axis vector autocorrelation over observed uLift samples. A dominant lag is not a true repetition count.
- V46: whole-set and two-half local tempo, harmonic flags and competing-period abstention; explicitly missing recurrence features are masked. No bridging missing windows or fabricated edge cycles.
- V47: 48 finite motion-shape features covering directional and magnitude statistics, local recurrence and tempo change.
- V48: calibrate this descriptor as a fallback only on sets still unnamed by V31/V40. Same target labels (0 squat, 7 push press, 10 military press) and existing V29 class/participant calibration requirements. Retain accepted names, rep counts, set boundaries and rest intervals.
- V49–V50: native R21/R18 acceleration/gyro/HR fusion remains a separate acquisition domain (existing V27/V28); no new fitted MG model or cross-domain transfer. uLift has no validated matching gyro/HR context here. This portion is pending physical validation.
- V51–V52: integrated offline candidate runner compares incremental V48 vs V40 and combined vs V31, reuses exact V24 counting and annotation linkage, original-test safety and independent development gate; all 15 development annotations must link. No model lock or promotion. Dedicated CI now runs this arm after V40.

## Actual calibration descriptor replay
Executed the exact committed parser and vector source in isolated JS, not full Node benchmark. Recomputed Git blob SHA-1 for the exact two source files and all five complete pinned public calibration recordings; 7/7 matched. SHA-1 checked with standard abc vector. Parser blob 826ebd1feac6861f5997b6e4cd52777d67cab79d; descriptor blob f42a82dc7eeef8e147825e987bcf03df1820bb83. Same five previously designated IDs 11–15, no new final or development data. 462,041 samples, 1,846 windows and 75 annotated sets, of which 15 are target oracle sets.

| Exercise | Fixed V33 | Hybrid V40 | V48 motion-shape available | V48 global recurrence |
|---|---:|---:|---:|---:|
| Squat | 4/5 | 4/5 | 5/5 | 4/5 |
| Push press | 1/5 | 3/5 | 5/5 | 4/5 |
| Military press | 2/5 | 3/5 | 5/5 | 5/5 |
| Total | 7/15 | 10/15 | 15/15 | 13/15 |

V48 uses a less restrictive shape descriptor (can qualify without a cycle); 15/15 is availability, not an improvement in validated classification accuracy or cycle count. Whole-set periodic evidence in 13/15 sets; both-half local tempo in 13/15; harmonic flag in 7/15 global windows. ID12 push press has only first-half recurrence, ID15 squat has none. Do not force a period or repetition count. These are annotated boundaries, not actual detected sets.

## Tests and limitations
Seven isolated JavaScript checks passed: feature width/label blindness, rotation recurrence, tempo change, gaps, flat/corrupt data, immutable prior name/count, and abstention. Source and tests pushed in 7a5994d5a70b220e2e44fe71924c2f5ae8cfa441 and 1db564b0716333fb157ea76253d01e4c19624114. Full V52 calibration/development CLI and GitHub Actions outcomes remain unverified. The candidate is not trained/promoted, no actual classification or repetition accuracy claimed, no independent final subjects 21–35 accessed, no physical MG inference. No private or raw public dataset files committed.

Reproduce in network-enabled clean checkout:
    node --test tests/activity_gym_vector_v48.test.cjs
    node tools/prepare_activity_gym_v40_data.cjs DATA_ROOT --fetch
    node tools/benchmark_activity_gym_vector_v52.cjs DATA_ROOT --develop
