# Independent automatic activity-family baseline — 2026-12-14

## Scope and evidence boundary

WHOOP public documentation dated May 4 and May 20 2026 describes separation of workout detection from classification, 45 automatically recognized types, uncertainty handling and generic fallback. See https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection and https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/. These are product descriptions, not evidence of where the current model runs or its weights. Earlier repository WHOOP 5.80.2 forensic reports identify activity recommendation symbols and local exercise/rep models; they do not establish a complete sports classifier. The independent Sixteen audit describes a separate nine-class activity model, not a STRAP or WHOOP model. Neither vendor model was imported or executed.

## Actual public-data benchmark

UEA BasicMotions, Jack Clements, https://timeseriesclassification.com/description.php?Dataset=BasicMotions ; archive DOI https://doi.org/10.5281/zenodo.11206179. Files independently retrieved from public aeon-toolkit/aeon repository, aeon/datasets/data/BasicMotions/BasicMotions_{TRAIN,TEST}.ts. Git blob identifiers TRAIN 49452c6e6309742dc0609896136aa3e727428533, TEST f44be88c557bb914c3d30098ac809795a269c41d. 40 training recordings and 40 test recordings, 100 observations per channel at 10 Hz, six channels. Archive order is accelerometer x/y/z then gyro x/y/z; absolute units/mounting domain not established here. No participant identifiers in split files; cannot claim subject-independent performance.

Independent JavaScript numerical replay on the original splits, no threshold tuning on the test set: two vector magnitudes, each with log1p mean, population SD, adjacent-difference RMS (also log1p), peak/RMS, and centered autocorrelation at lags 3,5,10,20. 16 features. Fit global feature center and population scale on TRAIN ONLY (floor 1e-6); learn a standardized centroid per label. Rank mean squared distance to centroids. No probabilities or rejection threshold. The public-data replay correctly classified 39/40; macro-F1 0.974937343358396; top-three 40/40. Rows true, columns predicted, ordered Badminton, Running, Standing, Walking:

    10 0 0 0
     0 10 0 0
     1 0 9 0
     0 0 0 10

This is a small controlled dataset benchmark, not MG field accuracy, a neural-network reconstruction, or a 45-sport result. No public raw data or fitted public dataset weights are included. Container DNS blocked direct data downloads; actual source-file replay ran in JavaScript via the GitHub connector. The Python CLI reproduces the specified method with local files; the full real-data Python/Swift benchmark has not been executed. Distinct domains prohibit passing the public benchmark model directly into STRAP R21 inference. Domain string is a compatibility check, not proof of a model's training provenance.

## Implementation

Python training and ranking, Swift Codable model and ranking, 16-feature extraction, and strict ten-second R21 input qualification. Caller supplies already CRC-qualified frames. Require ten ordered distinct seconds with matching subseconds and stable nominal full six-axis metadata (100 positions each, known accel prefix, same gyro config excluding per-block bias), no rail words. Gaps, duplicates, missing gyro and configuration changes are rejected. Allow interleaved record-index advances, do not fabricate samples. Boxcar averaging ten positions gives a research 10Hz transform; this is not a validated anti-alias filter or calibrated physical timing/scale. Existing decoder scales unchanged. No production caller, auto-save decisions or artifact installed. Four Python synthetic regression tests executed; actual Swift reference compiled and assertions executed with minimal compatible IMU stub. Two native XCTest methods typechecked against that stub, not executed in full iOS app. Native CI required.

## Next validation

PAMAP2 (18 activities, 9 participants, 100Hz wrist IMU and HR; https://archive.ics.uci.edu/dataset/231/pamap2%2Bphysical%2Bactivity%2Bmonitoring ; DOI 10.24432/C5NW2H, UCI lists CC BY 4.0) is a potential larger benchmark. Obtain its actual files and verify usage terms, units and channel schema, separate subjects across train/validation/test. Collect labeled, non-overlapping physical MG windows covering walking, running, cycling, resistance training, quiet sitting, chores and transitions. Compare sensor-rate and configuration-specific quality, evaluate held-out per-class error, rejection, session onset/end and false workouts, then calibrate abstention. Add HR and personal history only with held-out evidence. Preserve algorithm-freeze, manually edited activities, history, sleep boundaries and security gates.
