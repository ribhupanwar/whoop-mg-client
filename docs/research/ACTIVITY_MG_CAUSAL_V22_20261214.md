# V22 causal MG workout shadow adapter — 2026-12-14

Research only, following V21 native feature parity. No production caller, BLE command, notification, persistence or physiology modification. The input is already CRC-qualified R21 inner bytes from one ordered device stream; stream identity and CRC remain caller responsibilities.

A bounded ten-second non-overlapping window preserves the existing 32-feature hybrid descriptor and scale. Warm-up/partial/rail blocks, gaps, conflicting duplicate or reordered frames and configuration changes clear incomplete windows and censor confirmed candidates. Exact immediately repeated frames do not advance time. Missing and unknown data do not count as observed rest. EOF censors rather than finishes a workout. No fitted model is bundled. Model domain matching is compatibility only, not validation or training provenance. A same-domain caller must provide externally calibrated rest/workout/unknown decisions; the new adapter does not learn, calibrate or fabricate them. Conflicting or absent exercise names cause a generic episode; distinct exercise sets and rep counts are not implemented here. Two consecutive workout windows confirm in the test policy; two consecutive rest windows end it. These 20-second candidate confirmation and end-decision spans are research settings, not validated app latency or production thresholds. Observed-at timestamps are sensor-clock window boundaries, not phone receipt. An unknown or invalid window censors immediately. No production auto-save may use these events.

## Actual and synthetic replay

Compiled the unchanged isolated Gen5IMUBuffer declaration and the three existing Swift feature sources with the new adapter on Linux, using the same source extraction as V21. New Swift source, standalone check and Python harness Git blob hashes verified against the locally executed versions. Standalone synthetic assertions passed: candidate confirmation, rest-only rejection, pause/resume, conflicting names, no confirmation across unknown, censoring, bad policy, warm-up and tail handling, cross-domain rejection, exact and conflicting duplicates, missing frame, config change, and idempotent EOF. Synthetic workout evidence was supplied explicitly by a mock; no model accuracy measured.

Strict private capture replay through the V20 reassembler, then the compiled Swift adapter:

| Metric | Office | First wrist probe | Successful wrist probe |
|---|---:|---:|---:|
| CRC-valid framed notifications | 71 | 14 | 52 |
| Decoded R21 blocks | 0 | 0 | 31 |
| Startup/invalid blocks | 0 | 0 | 2 |
| Non-overlapping qualified windows | 0 | 0 | 2 |
| Incomplete tail blocks | 0 | 0 | 9 |
| Qualified windows without a model | 0 | 0 | 2 |
| Model invocations | 0 | 0 | 0 |
| Candidate events | 0 | 0 | 0 |

The nine tail blocks are only discarded from the bounded research feature buffer, not deleted from the capture or device. Zero events is a no-model safety result, not verified desk-rest classification, exercise accuracy, false-positive rate or repetition accuracy. No private raw data, features or device identifiers committed.

Reproduce from the repository root with Swift compiler installed:

    python -m tools.benchmark_activity_mg_shadow --self-test PRIVATE_CAPTURE.jsonl

V19 whole-session uLift naming evaluation was attempted but exceeded the connector call limit; direct dataset download was blocked by DNS. No naming improvement is claimed, and the final participants 21–35 were not opened for this run. Next: finish frozen development replay, collect labeled MG rest, workout and transition data, fit and calibrate a same-domain model on separate participants, assess held-out episode and exercise-name accuracy, then validate repetitions and native iOS integration. No production algorithm changes; keep draft until validation.


## Extended retained R21 acquisition-continuity replay (2026-12-14)

The existing separate firmware-imu-research.log (573,199 bytes) was
re-read through STRAP-PC in three ownership ranges [0,192000),
[192000,384000), [384000,573199), with up to 16,000-byte overlaps.
The session marker explicitly identifies model 5.0, firmware 50.44.1.0;
this is not an additional labelled MG participant. Independently
reassembled FD4B0005 raw chunks, checked header CRC16 and payload
CRC32, and assigned each complete frame once by its first-byte
log-row offset. No malformed complete JSONL rows, skipped raw bytes,
checksum errors or incomplete wire tails in the inspected ranges.
The overlap supplied the preceding frame for both ownership boundaries.

| Metric | Result |
| --- | ---: |
| CRC-valid live R21 blocks | 91 (31 + 31 + 29) |
| Declared acceleration / gyroscope positions | 9,099 / 8,999 |
| Full six-axis blocks | 89 |
| Partial or empty gyro blocks | 2 |
| Accelerometer rail vectors | 0 |
| Gyroscope rail vectors | 4, in the 99/99 block |
| Adjacent timestamps exactly 32,768 ticks apart | 90/90 |
| Adjacent record indices incrementing modulo 2^32 | 90/90 |
| Longest uninterrupted full six-axis span | 89 blocks |
| Ten-block overlapping input windows | 80 |
| Ten-block non-overlapping input windows | 8 |
| Remaining full blocks after disjoint windows | 9 |

The first two blocks are 100/0 and 99/99. All following 89 blocks
have 100/100 counts, no observed rails, and unchanged accel/gyro
metadata prefix. Earlier complete replay in
R21_DIRECT_WRITER_AND_FULL_CAPTURE_20261214.md (PR #627) documented
the fixed writer metadata including gyro range/flags and six zero
bias bytes for this same retained capture. The additional continuity
audit independently verifies nominal timestamps and record indices.
The window counts describe input eligibility, not execution of a
trained model, feature-value parity, or measured physical sample
clock. Overlapping windows are not independent observations.

Added whoop/accuracy/r21_continuity.py and connected its aggregate
report to the existing strict-CRC/mirror offline capture benchmark.
It counts reference-profile input eligibility, partial/rail and
metadata failures, adjacent timing/index/config relationships and
strict contiguous ten-block spans. The consecutive index and fixed
metadata checks are extra diagnostic evidence, not new production
acceptance gates. They do not change the existing feature descriptor
or the causal gate. No raw waveform, absolute timestamp or label is
emitted. Five standalone synthetic regression methods passed in a
local Python unittest run, including the 91-block count pattern,
gaps, index discontinuity, wrong metadata, rails, invalid subsecond,
index wrap, duplicates and wrong shape. Both pushed blobs match the
exact locally executed source/test hashes:
0bca6eb417364f802e0534ed222f1f87ece34bc3
0b586f46f3b7cca0b0ca4cd569c61b455a1153fc.
The full updated benchmark and native repository CI have not been
executed in the local isolated harness; the real capture was audited
independently as described above. No model fitted or sport predicted,
no BLE commands or production physiological algorithms changed.
