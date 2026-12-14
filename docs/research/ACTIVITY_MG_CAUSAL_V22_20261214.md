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
