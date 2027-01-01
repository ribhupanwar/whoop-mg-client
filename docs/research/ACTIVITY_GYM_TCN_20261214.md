# Activity Intelligence V11 — continuous gym ingestion and separate TCN inputs

Research only, no native/production/BLE/physiology changes. Do not promote model
weights or claim field recognition until real subject-disjoint and MG replay.

- RecGym: Bian & Lukowicz, 2025, DOI 10.24432/C5PW4K, CC BY 4.0. Uses normalized
  wrist six-axis data at nominal 20 Hz, excludes capacitance. No fabricated
  sensor timestamps. Assumes source rows are in acquisition order within a
  contiguous subject/session block; verify ordering with the full CSV.
- uLift: Lim, Oh & Choi, IEEE Access 2024, DOI 10.1109/ACCESS.2024.3363437.
  Parses whole-session markers and 3-axis samples; no gyroscope imputation,
  uniform-clock interpolation, demographic fields or raw data committed.
  Equal BLE receipt timestamps retained. Resets partial windows at backward
  time or >1 s receipt gaps; these do not establish physical packet loss.
  250-sample default is not an asserted fixed acquisition duration.
- Fixed non-overlapping sample-count windows independent of annotation changes;
  rest is an explicit class, mixed labels are unknown_transition. Subject-only
  split; train normalization, training class centroids, independent calibration
  and test. Existing 25-Hz six-axis benchmark default remains unchanged.
- Independent connector JavaScript census of nine public uLift segmented CSVs
  from three participants (first three listed subjects; first squat, push-up
  and rest segment each): 42,387 sensor rows, 15,274 same-millisecond receipt
  timestamps, zero malformed/backward rows or receipt gaps >1 s. This is not
  whole-session annotation validation, training or physical MG evidence.

Local execution (dataset files supplied separately):
```sh
python -m tools.benchmark_activity_gym recgym /path/RecGym.csv --ingest-only
python -m tools.benchmark_activity_gym recgym /path/RecGym.csv
python -m tools.benchmark_activity_gym ulift /path/uLift_sensor_dataset --ingest-only
python -m tools.benchmark_activity_gym ulift /path/uLift_sensor_dataset
python -m unittest discover -s tests -p 'test_activity_gym.py'
```

Full dataset ingestion/training, uLift whole-session marker integrity, continuous
set/rest timing, repetition count annotations, fresh held-out cohorts and native
MG V21 shadow inference remain pending. RecGym archive download was unavailable
from the execution environment. Keep draft.
