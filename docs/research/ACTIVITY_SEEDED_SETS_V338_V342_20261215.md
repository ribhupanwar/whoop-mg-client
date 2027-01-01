# V338–V342: set-level decoding against verified V336

[Actual V336 replay](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49556301055): 51 previously unused people (30/11/10), 52 visits, 5,385,414 paired samples, 60,263 training windows, 29 classes. Combined model selected in calibration: 12/152 correct, 45 wrong/unmatched; test 11/130 correct, 37 wrong/unmatched, zero qualified rep counts. Raw arm 10/130 correct, 61 wrong/unmatched. No production suitability. V337 boundary-proposal script added concurrently and preserved.

- V338: fixed V336 combined RF; contiguous same-label weak evidence must contain stronger seed. Never crosses competing label or missing-run barrier.
- V339: fixed 24-policy grid; require ≥3 correct complete sets from ≥2 calibration people, zero wrong scored names, no added unknown predictions and gain over class baseline.
- V340: full-session calibration veto for joint F1, false names, unscored predictions and count regression.
- V341: count calibration on inferred intervals, complete annotated sensor coverage required.
- V342: assert exact V336 baseline reproduction, report paired boundary error and naming/count denominators. Freeze on calibration; V336 test now reused development, not independent fresh evidence.

The new candidate CI is pending at authoring. No production weights or inference, raw data redistribution, native MG accuracy or individual rep timing claim.
