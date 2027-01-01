# V31 — general sport recognition evidence and session aggregation reference

## Published WHOOP design, separate from the Strength Trainer exercise models

WHOOP-assigned Activity Recognition patent US10912495B2 (2021-02-09), and its European family EP3614917B1 (2026-01-07), describe a staged architecture: detect the exercise interval from heart rate and motion, determine device placement, classify qualified chunks with a placement-appropriate model, aggregate the probability evidence for the session, and abstain when confidence is inadequate. Examples include a convolutional network, log-domain signal transformations and personal activity history. The disclosed design allows local and/or remote processing. These are published embodiments, not proof of the implementation or parameter values in WHOOP MG firmware 50.44.1.0 or iOS 5.83.0.

Official WHOOP support (2026-05-04) reports 45 automatically recognized activity types, up to 20 minutes for post-workout processing after HR returns to baseline, and top-three suggestions when the system is uncertain. The official 2026-05-20 article describes combined HR/motion evidence, approximately 15 minutes of sustained elevation, personalized classification and generic Activity on low confidence. Support's FAQ mentions sessions shorter than 12 minutes and strain below 0.1 as possible reasons for missed detection. These are user-facing guidance, not interchangeable hard-coded classifier thresholds. Do not adopt old forensic heuristic thresholds or these public durations as exact executable constants. Keep detection boundaries, decision time, sport name and strength exercise/rep recognition separate.

References:
- https://patents.google.com/patent/US10912495B2/en
- https://patents.google.com/patent/EP3614917B1/en
- https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection
- https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/

## Original IPA result-side evidence

Re-read the complete 127,706-byte retained ipa-sport-results.log through STRAP-PC bounded diagnostic windows. It identifies the same pinned WHOOP 5.83.0 main executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e and UUID 7d27f95d22943589ad243d802639e394. This is a retained metadata report, not a new binary scan. The report examined 31,519 Swift type records and 126,018 field records.

| Type | Descriptor | Relevant fields |
|---|---|---|
| Whoop.NewWorkoutDTO | 0x10a92205c | sportId, autoDetected, source, during, createdAt, updatedAt |
| Whoop.Workout | 0x10a91cea4 | during, sportId, source, workoutResult |
| WhoopHome.ActivityDetectedModel | 0x10aa578b0 | during, sportId, source |
| WhoopActivities.CoreDetailsActivityBody | 0x10aa13ae8 | sportId, startTime, endTime |
| WhoopActivities.PostActivityData | 0x10aa13b20 | during, sportId, source |
| WhoopActivityDetectionSettings.ActivityDetectionPreferences | 0x10aa42144 | auto_detect_workout, auto_classify_workout |

The metadata distinguishes result representation, activity intervals and separate settings, but does not prove which processor assigns sport IDs or timestamps. Neither the report nor the public patent establishes the current runtime placement of the general classifier. Targeted Ghidra reads for six accessor candidates (0x1077f6b40, 0x1077f67b4, 0x1077f7240, 0x107f48e10, 0x106487ecc, 0x106488a94) failed with execution/connection errors. No new original executable producer or repetition aggregator verified. No network requests to WHOOP made.

## Independent research-only reference

Added session_classification_reference_v31.py and matching unit tests. Accepts already established acquisition interval and pre-qualified probability chunks from one explicit model domain and placement; checks complete equal-width coverage, order, label-column count, finite normalized probabilities, score/margin policy, and abstains on ties. Mean-score ranking and explicit score/margin policies are independent reference choices, not vendor posterior aggregation or recovered model parameters. Low-confidence valid sessions return up to three suggestions; incomplete or incompatible data do not. A separate helper computes interval IoU, signed onset/end errors and retrospective decision latency for one externally matched session. No model is trained, no automatic endpoint discovery, no automatic saving or production caller.

Eight local synthetic unittest methods passed: confident mean, tie, score and margin, domain and placement, gap/overlap/order/tail, invalid probability rows, invalid policy and boundary/latency separation. Tested source blobs 96a33986b6e203d753d5a6f584c3c2dc1c8a08ce and be9939422c64e261b954bd2e9d34aadc0e902433. Reproduce:

    python -m unittest discover -s tools/research -p test_session_classification_reference_v31.py

No real general sport-model scores or labelled MG episodes were available for this test. No accuracy or current WHOOP runtime parity claim. Need the original producer trace and independent paired ground-truth/session evaluation before integration. Native iOS/full CI pending; production BLE, sleep, recovery, strain, HRV, activity thresholds and persistence untouched. Research draft only.
