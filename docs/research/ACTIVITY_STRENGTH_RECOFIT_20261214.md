# Activity Intelligence V8 — annotated strength set replay and native grouping

Research-only; no production model, persistence, BLE, workout thresholds, physiology, or model weights changed.

## Source and protocol

Microsoft RecoFit: Morris, D., Saponas, T.S., Guillory, A., Kelner, I. (2014), RecoFit: Using a Wearable Sensor to Find, Recognize, and Count Repetitive Exercises, CHI, DOI 10.1145/2556288.2557116. Original: https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors. Public three-exercise CSV conversion: https://github.com/erenalpckroglu/imu-repcognition/tree/main/data (data license CDLA-Permissive-2.0 per source). Source blob SHA recordings.csv bc7179fcec292eb46aadf4d3988e07eaaa6667f8; samples.csv 68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7. Converted subset only; no original MATLAB equality claim, no raw data copied into STRAP.

99 recorded sets, 43 subjects, 232046 sample rows. Exclude five recordings marked incomplete or with fewer than five annotated reps. For retained recordings require exactly reported sample count, consecutive indices, matching labels, finite values, nominal 50 Hz increments within 15–25 ms, at least 250 samples. Zero additional integrity exclusions. Right arm only. Whole presegmented sets, not free-living detection. Subject row index modulo 5: remainder 0 test (16 sets/8 subjects), 1 calibration (20/8), others train (58/27). No subject overlap.

Mean each five samples to 10 Hz, discard trailing incomplete bins. Six axes each with mean, standard deviation and normalized autocorrelations at lags 5,10,20,30 (36 features). Train-only standardization and nearest exemplar per class. Separate correct-only classwise 90th percentile distance and 10th percentile margin gates with at least three correct calibration sets. Offline rep count: per-set 10th/90th percentile range, 25%/75% hysteresis, complete low-high-low cycles of 6–100 ticks. Select axis and sign by lowest training MAE per exercise, deterministic ties. Predicted label, not test truth, selects forced rep policy. Full-set quantiles and features are noncausal; neither this baseline nor its rep counter is a live inference model.

## Actual independent JavaScript replay (original public CSV blobs)

| Exercise | Test sets | Forced correct | Accepted | Correct accepted | Forced rep absolute error sum |
| --- | ---: | ---: | ---: | ---: | ---: |
| Chest Press (rack) | 2 | 2 | 2 | 2 | 0 |
| Lateral Raise | 8 | 8 | 6 | 6 | 2 |
| Squat Rack Shoulder Press | 6 | 2 | 5 | 2 | 19 |
| Total | 16 | 12 | 13 | 10 | 21 |

Forced accuracy 75%; accepted accuracy 10/13 = 76.92%; coverage 13/16 = 81.25%; correct accepted 10/16 = 62.5%. Forced rep MAE 21/16 = 1.3125, exact 8/16, within one 11/16. Accepted rep MAE 19/13 = 1.4615. Oracle-label rep MAE 30/16 = 1.875; chance label errors can change count error, not evidence of superiority. Actual total reps 228; forced predicted total 235 (aggregate bias not per-set accuracy). Training-selected axes/signs: chest accel X+, lateral accel X+, shoulder accel Y+. Shoulder classification and counting remain poor; chest test sample is tiny. No independent unknown exercise, rest, free-living or MG validation. Do not deploy.

## Implementation

Local reproducible Python CLI: python -m tools.benchmark_activity_recofit /path/to/data. Three isolated Python unit tests passed; full Python replay of CSVs pending because raw network access is DNS-blocked; numerical results above independently calculated through connector JavaScript. V7 trained neural network real-data benchmark remains pending; this is a separate descriptor baseline, not a TCN accuracy claim.

Add native Swift StrengthSetReference accepting qualified nonoverlapping exercise/rep, explicit rest, unknown and invalid evidence windows. Defaults two windows and two repetitions to confirm; config for research only. Separate estimated boundaries from observation time. Explicit rest and competing accepted labels close a confirmed set; gaps, unknown, invalid and EOF interrupt instead of fabricating completion. Rest must be explicitly observed; no rest fabricated from missing data. Three isolated Linux Swift XCTest cases passed against the actual new source, not an iOS application build. No live caller, rep extraction, auto-save, Core ML deployment, trained weights or classification of additional lifts yet.

Next: improve shoulder discrimination; acquire full RecoFit/RecGym/uLift under applicable terms and DSADS, train temporal model on independent subjects, annotate physical MG continuous sessions, validate boundaries and false-positive rate, and add shadow-only integration after native CI.
